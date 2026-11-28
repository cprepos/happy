import Foundation

/// Decodes a JPEG into `width` × `height` framebuffer pixels (`0xFFRRGGBB`,
/// rows top down), or nil when it can't. Injectable so Core's tests run
/// where ImageIO doesn't (`RFBTightJPEG.system` is the real one).
public typealias RFBJPEGDecoder = @Sendable (_ jpeg: [UInt8], _ width: Int, _ height: Int) -> [UInt32]?

/// Tight (encoding 7), as a client that asked for `RFBPixelFormat.bgra`.
///
/// Each rectangle starts with a compression-control byte. Its low four
/// bits reset zlib streams 0 to 3 before anything is read; its high four
/// say what follows:
/// - `1000` fill: one TPIXEL for the whole rectangle;
/// - `1001` JPEG: a compact length, then a JPEG of the rectangle;
/// - `0xyy` basic: zlib stream `yy`, and when `x` is set a filter id byte
///   (0 copy, 1 palette, 2 gradient) and the filter's own header first.
///
/// Basic data under 12 bytes comes as it is; 12 or more comes as a compact
/// length and that many bytes of the stream's zlib, flushed so it inflates
/// whole. For this pixel format a TPIXEL is three bytes, R, G, B (not the
/// wire pixel's B, G, R).
final class RFBTightDecoder {
    private let streams = (0..<4).map { _ in RFBInflater() }
    private let jpeg: RFBJPEGDecoder?

    /// Data shorter than this is sent without zlib.
    static let minimumToCompress = 12
    /// The most a compact length can say: 22 bits.
    static let maximumLength = (1 << 22) - 1

    init(jpeg: RFBJPEGDecoder?) { self.jpeg = jpeg }

    enum Filter: UInt8 { case copy = 0, palette = 1, gradient = 2 }

    func decode(_ rect: VNCRect, from reader: RFBReader, into framebuffer: inout VNCFramebuffer) async throws {
        let control = try await reader.u8()
        for index in 0..<4 where control & (1 << index) != 0 { streams[index].reset() }
        let kind = control >> 4
        switch kind {
        case 0x8:
            let colour = Self.tpixel(try await reader.bytes(3), at: 0)
            if rect.width > 0, rect.height > 0 { framebuffer.fill(rect, colour) }
        case 0x9:
            let length = try await Self.compactLength(reader)
            let data = try await reader.bytes(length)
            guard rect.width > 0, rect.height > 0 else { return }
            guard let jpeg else { throw RFBError.protocolViolation("Tight JPEG") }
            guard let pixels = jpeg(data, rect.width, rect.height), pixels.count == rect.width * rect.height else {
                throw RFBError.protocolViolation("Tight JPEG data")
            }
            framebuffer.put(pixels, in: rect)
        case 0x0...0x7:
            let stream = streams[Int(kind & 0x3)]
            var filter = Filter.copy
            if kind & 0x4 != 0 {
                guard let read = Filter(rawValue: try await reader.u8()) else { throw RFBError.protocolViolation("Tight filter") }
                filter = read
            }
            var palette: [UInt32] = []
            if filter == .palette {
                let count = Int(try await reader.u8()) + 1
                let bytes = try await reader.bytes(count * 3)
                palette = (0..<count).map { Self.tpixel(bytes, at: $0 * 3) }
            }
            let size = Self.dataSize(rect, filter: filter, colours: palette.count)
            guard size > 0 else { return }
            let data: [UInt8]
            if size < Self.minimumToCompress {
                data = try await reader.bytes(size)
            } else {
                let length = try await Self.compactLength(reader)
                let inflated = try stream.decompress(try await reader.bytes(length))
                guard inflated.count >= size else { throw RFBError.protocolViolation("Tight data ended") }
                data = inflated.count == size ? inflated : Array(inflated.prefix(size))
            }
            switch filter {
            case .copy: Self.copy(rect, data, &framebuffer)
            case .palette: try Self.palette(rect, data, palette, &framebuffer)
            case .gradient: Self.gradient(rect, data, &framebuffer)
            }
        default:
            throw RFBError.protocolViolation("Tight compression \(kind)")
        }
    }

    // MARK: Pieces, static so tests can reach them

    /// A TPIXEL (R, G, B) as a framebuffer pixel.
    @inline(__always) static func tpixel(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        RFBPixelFormat.pixel(bytes[offset + 2], bytes[offset + 1], bytes[offset])
    }

    /// How many bytes the filtered data of `rect` takes.
    static func dataSize(_ rect: VNCRect, filter: Filter, colours: Int) -> Int {
        switch filter {
        case .copy, .gradient: rect.width * rect.height * 3
        case .palette: (colours <= 2 ? (rect.width + 7) / 8 : rect.width) * rect.height
        }
    }

    /// Tight's compact length: seven bits a byte, low first, a set top bit
    /// meaning another byte follows; the third byte, if any, is all eight.
    static func compactLength(_ reader: RFBReader) async throws -> Int {
        let first = try await reader.u8()
        var length = Int(first & 0x7F)
        if first & 0x80 != 0 {
            let second = try await reader.u8()
            length |= Int(second & 0x7F) << 7
            if second & 0x80 != 0 {
                length |= Int(try await reader.u8()) << 14
            }
        }
        return length
    }

    /// The bytes that say `length` as a compact length (tests, and servers
    /// written in Swift).
    static func compactLengthBytes(_ length: Int) -> [UInt8] {
        precondition(length >= 0 && length <= maximumLength)
        if length < 0x80 { return [UInt8(length)] }
        if length < 0x4000 { return [UInt8(length & 0x7F) | 0x80, UInt8(length >> 7)] }
        return [UInt8(length & 0x7F) | 0x80, UInt8(length >> 7 & 0x7F) | 0x80, UInt8(length >> 14)]
    }

    static func copy(_ rect: VNCRect, _ data: [UInt8], _ framebuffer: inout VNCFramebuffer) {
        let width = framebuffer.width
        data.withUnsafeBufferPointer { source in
            framebuffer.pixels.withUnsafeMutableBufferPointer { target in
                var at = 0
                for row in 0..<rect.height {
                    let start = (rect.y + row) * width + rect.x
                    for column in 0..<rect.width {
                        target[start + column] = RFBPixelFormat.pixel(source[at + 2], source[at + 1], source[at])
                        at += 3
                    }
                }
            }
        }
    }

    /// Two colours: a bit a pixel, high bit first, each row padded to a
    /// byte. More: a byte a pixel.
    static func palette(_ rect: VNCRect, _ data: [UInt8], _ palette: [UInt32], _ framebuffer: inout VNCFramebuffer) throws {
        let width = framebuffer.width
        if palette.count <= 2 {
            let rowBytes = (rect.width + 7) / 8
            for row in 0..<rect.height {
                let start = (rect.y + row) * width + rect.x
                for column in 0..<rect.width {
                    let bit = Int(data[row * rowBytes + column / 8] >> UInt8(7 - column % 8) & 1)
                    guard bit < palette.count else { throw RFBError.protocolViolation("Tight palette index") }
                    framebuffer.pixels[start + column] = palette[bit]
                }
            }
        } else {
            var at = 0
            for row in 0..<rect.height {
                let start = (rect.y + row) * width + rect.x
                for column in 0..<rect.width {
                    let index = Int(data[at])
                    at += 1
                    guard index < palette.count else { throw RFBError.protocolViolation("Tight palette index") }
                    framebuffer.pixels[start + column] = palette[index]
                }
            }
        }
    }

    /// Each component is the data plus a prediction, modulo 256: left +
    /// above - above-left, kept in 0...255, with zeros outside the
    /// rectangle.
    static func gradient(_ rect: VNCRect, _ data: [UInt8], _ framebuffer: inout VNCFramebuffer) {
        let rowLength = rect.width * 3
        var above = [Int](repeating: 0, count: rowLength)
        var this = [Int](repeating: 0, count: rowLength)
        var at = 0
        for row in 0..<rect.height {
            let start = (rect.y + row) * framebuffer.width + rect.x
            for column in 0..<rect.width {
                for component in 0..<3 {
                    let index = column * 3 + component
                    let left = column > 0 ? this[index - 3] : 0
                    let aboveLeft = column > 0 ? above[index - 3] : 0
                    let prediction = max(0, min(255, left + above[index] - aboveLeft))
                    this[index] = (prediction + Int(data[at])) & 0xFF
                    at += 1
                }
                let index = column * 3
                framebuffer.pixels[start + column] = RFBPixelFormat.pixel(UInt8(this[index + 2]), UInt8(this[index + 1]), UInt8(this[index]))
            }
            swap(&above, &this)
        }
    }
}

extension VNCFramebuffer {
    /// `pixels`, `rect.width` a row, into `rect`.
    mutating func put(_ source: [UInt32], in rect: VNCRect) {
        let width = self.width
        source.withUnsafeBufferPointer { source in
            pixels.withUnsafeMutableBufferPointer { target in
                for row in 0..<rect.height {
                    let from = source.baseAddress! + row * rect.width
                    let to = target.baseAddress! + (rect.y + row) * width + rect.x
                    to.update(from: from, count: rect.width)
                }
            }
        }
    }
}
