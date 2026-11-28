import Foundation
import HappyWire
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A machine's displays as its metadata (`screens`) or the `screen-list`
/// RPC gives them, read leniently: an entry the viewer couldn't open (no
/// host, a bad port, an auth it doesn't know) is skipped, never an error.
public enum MachineScreens {
    /// The displays in a machine's metadata, by index.
    public static func parse(_ metadata: JSONValue?) -> [Screen] {
        parse(list: metadata?["screens"])
    }

    /// The displays in a list, or in an object holding one under `screens`.
    public static func parse(list value: JSONValue?) -> [Screen] {
        guard let items = value?.arrayValue ?? value?["screens"]?.arrayValue else { return [] }
        var seen = Set<String>()
        var screens: [Screen] = []
        for (position, item) in items.enumerated() {
            guard let screen = screen(item, position: position), seen.insert(screen.id).inserted else { continue }
            screens.append(screen)
        }
        return screens.enumerated().sorted { ($0.element.index, $0.offset) < ($1.element.index, $1.offset) }.map(\.element)
    }

    /// The display the viewer opens first: the main one, else the first.
    public static func opening(_ screens: [Screen]) -> Screen? {
        screens.first(where: \.primary) ?? screens.first
    }

    static func screen(_ item: JSONValue, position: Int) -> Screen? {
        guard let host = item["host"]?.stringValue?.trimmingCharacters(in: .whitespaces), !host.isEmpty,
              let port = whole(item["port"]), (1...65535).contains(port),
              let auth = Screen.Auth(rawValue: item["auth"]?.stringValue ?? "") else { return nil }
        let index = whole(item["index"]).flatMap { $0 > 0 ? $0 : nil } ?? position + 1
        let id = item["id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "display-\(index)"
        let name = item["name"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "Display \(index)"
        let width = whole(item["width"]).flatMap { $0 > 0 ? $0 : nil }
        let height = whole(item["height"]).flatMap { $0 > 0 ? $0 : nil }
        return Screen(id: id, name: name, index: index, primary: item["primary"]?.boolValue ?? false,
                      host: host, port: port, auth: auth, width: width, height: height)
    }

    /// A whole number, from a JSON number or a numeric string.
    static func whole(_ value: JSONValue?) -> Int? {
        if let number = value?.numberValue, number.isFinite, number.rounded() == number, abs(number) < 1e9 { return Int(number) }
        if let text = value?.stringValue { return Int(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

/// Where each display sits in a framebuffer that shows several at once, as
/// macOS Screen Sharing does. Only the plain cases are guessed: side by side
/// in index order when the widths add up to the framebuffer's, stacked when
/// the heights do. Anything else is nil, and the viewer only fits the whole.
public enum ScreenLayout {
    public static func regions(_ screens: [Screen], framebuffer: CGSize) -> [String: CGRect]? {
        guard screens.count > 1, framebuffer.width > 0, framebuffer.height > 0 else { return nil }
        let sized = screens.compactMap { screen -> (String, CGFloat, CGFloat)? in
            guard let width = screen.width, let height = screen.height else { return nil }
            return (screen.id, CGFloat(width), CGFloat(height))
        }
        guard sized.count == screens.count else { return nil }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= max(2, b * 0.01) }
        var regions: [String: CGRect] = [:]
        let totalWidth = sized.reduce(CGFloat(0)) { $0 + $1.1 }
        let totalHeight = sized.reduce(CGFloat(0)) { $0 + $1.2 }
        if near(totalWidth, framebuffer.width) {
            var x: CGFloat = 0
            for (id, width, height) in sized {
                regions[id] = CGRect(x: x, y: 0, width: width, height: min(height, framebuffer.height)); x += width
            }
            return regions
        }
        if near(totalHeight, framebuffer.height) {
            var y: CGFloat = 0
            for (id, width, height) in sized {
                regions[id] = CGRect(x: 0, y: y, width: min(width, framebuffer.width), height: height); y += height
            }
            return regions
        }
        return nil
    }

    /// Whether several displays come over one endpoint (one framebuffer).
    public static func sharesEndpoint(_ screens: [Screen]) -> Bool {
        Set(screens.map { "\($0.host.lowercased()):\($0.port)" }).count < screens.count
    }
}
