import Foundation
import HappyWire

/// The computer a chat's browser runs on, as the bridge names it in every
/// link answer and every browser tool's result (`box: {instance_id,
/// host}`, and the line `Browser box: instance_id=<id> host=<host>` after
/// the live link): the host agent's health `instanceId`, which the app
/// keeps for each paired computer, and the host's name. A chat's links and
/// live browser open through the paired computer it names
/// (`LegacyLinkRoute`), never one the person is asked for.
public struct LiveBrowserBox: Equatable, Sendable {
    /// The host agent's health `instanceId` (`HappyLink.isInstanceID`).
    public var instanceId: String?
    /// The host's name, as the CLI daemon reports it.
    public var host: String?

    /// Nil unless at least one part is well formed; a malformed part is
    /// left out, never guessed.
    public init?(instanceId: String?, host: String?) {
        let id = instanceId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = host?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.instanceId = id.flatMap { HappyLink.isInstanceID($0) ? $0 : nil }
        // A container's own name is never the box: the bridge names the Docker host.
        self.host = name.flatMap { !$0.isEmpty && $0.count <= 253 && !$0.contains(where: \.isWhitespace) ? LegacyLinkRoute.hostName($0) : nil }
        if self.instanceId == nil, self.host == nil { return nil }
    }

    /// The box a browser tool's result names: its structured `box`, else
    /// the `Browser box:` line in its text. The last one read wins, as the
    /// link does (`LiveBrowserLink.latest(inResult:)`).
    public static func latest(inResult result: JSONValue?) -> LiveBrowserBox? {
        guard let result else { return nil }
        var found: LiveBrowserBox?
        func visit(_ value: JSONValue) {
            switch value {
            case .string(let text):
                if let box = inText(text) { found = box }
            case .array(let items): items.forEach(visit)
            case .object(let object):
                if let box = object["box"], case .object = box,
                   let named = LiveBrowserBox(instanceId: box["instance_id"]?.stringValue, host: box["host"]?.stringValue) {
                    found = named
                }
                for key in object.keys.sorted() where key != "box" { visit(object[key]!) }
            default: break
            }
        }
        visit(result)
        return found
    }

    /// The last `Browser box:` line in `text`, nil without one.
    static func inText(_ text: String) -> LiveBrowserBox? {
        guard text.contains(marker) else { return nil }
        var found: LiveBrowserBox?
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(marker) else { continue }
            var id: String?
            var host: String?
            for part in trimmed.dropFirst(marker.count).split(separator: " ") {
                if part.hasPrefix("instance_id=") { id = String(part.dropFirst("instance_id=".count)) }
                if part.hasPrefix("host=") { host = String(part.dropFirst("host=".count)) }
            }
            if let box = LiveBrowserBox(instanceId: id, host: host) { found = box }
        }
        return found
    }

    private static let marker = "Browser box:"
}
