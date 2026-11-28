import Foundation
#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

/// Tight's JPEG rectangles decoded with ImageIO, drawn into the
/// framebuffer's own layout: `0xFFRRGGBB`, BGRA in memory
/// (`byteOrder32Little | noneSkipFirst`), as `RFBPixelFormat` says.
public enum RFBTightJPEG {
    /// The platform's decoder; nil where there is no ImageIO (Linux), so
    /// the viewer never asks a server for JPEG there.
    public static let system: RFBJPEGDecoder? = {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        return { jpeg, width, height in RFBTightJPEG.decode(jpeg, width: width, height: height) }
        #else
        return nil
        #endif
    }()

    #if canImport(ImageIO) && canImport(CoreGraphics)
    /// `jpeg` as `width` × `height` pixels, scaled to that if the image is
    /// another size; nil when it isn't an image.
    public static func decode(_ jpeg: [UInt8], width: Int, height: Int) -> [UInt32]? {
        guard width > 0, height > 0,
              let source = CGImageSourceCreateWithData(Data(jpeg) as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var pixels = [UInt32](repeating: 0, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
                return false
            }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // The skipped byte is whatever CoreGraphics left there: opaque.
        for index in pixels.indices { pixels[index] |= 0xFF00_0000 }
        return pixels
    }
    #endif
}
