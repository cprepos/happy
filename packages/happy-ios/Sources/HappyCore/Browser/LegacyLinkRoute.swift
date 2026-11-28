import Foundation
import HappyStore

/// A paired computer a Happy CLI chat's links can open through: an agent
/// connection's id, the name it is shown under (`config.node.name`), and
/// the health `instanceId` its agent answered when it was paired.
public struct LegacyLinkComputer: Equatable, Sendable {
    public let id: String
    public let name: String
    public let instanceId: String?

    public init(id: String, name: String, instanceId: String? = nil) {
        self.id = id; self.name = name; self.instanceId = instanceId
    }
}

/// Which paired computer a Happy CLI chat's links open through
/// (docs/browser-proxy.addons.md, Routing). A relay session has no
/// workspace on any agent connection, so its pages go through the host
/// workspace of the computer the browser runs on: the one the request
/// itself names (`LiveBrowserBox`), never one the person is asked for or
/// picked before. Without a paired computer that is that box, nothing
/// opens; there is no default one.
public enum LegacyLinkRoute: Equatable, Sendable {
    /// Through this agent connection's host workspace.
    case computer(String)
    /// No paired computer is the box: the browser's unavailable state,
    /// saying why.
    case unavailable(Unavailable)

    public enum Unavailable: Equatable, Sendable {
        /// No computer is paired at all.
        case noComputers
        /// No paired computer is the box named so; nil when nothing names it.
        case noneNamed(String?)
        /// More than one paired computer is named so: which is the box is
        /// not known, so none is used.
        case severalNamed(String)
    }

    /// The host the session's machine reports (`metadata.host`), else the
    /// host the session recorded: the box's own name, never the name it is
    /// shown under.
    public static func host(session: SessionRecord?, machine: MachineRecord?) -> String? {
        func nonEmpty(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        return nonEmpty(machine?.metadata?["host"]?.stringValue) ?? nonEmpty(session?.metadata?["host"]?.stringValue)
    }

    /// The name the machine is shown under (`metadata.displayName`).
    public static func displayName(machine: MachineRecord?) -> String? {
        let name = machine?.metadata?["displayName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    /// The route for a link the request names `box` for (nil from a bridge
    /// before the box, or before any link), from a session on a machine
    /// whose host is `host` and that is shown as `displayName`. In order:
    /// the paired computer the chat belongs to (`owner`, an agent's own chat,
    /// `LegacyBrowserOwner`), always; else the computer whose `instanceId`
    /// is the box's; else the one computer
    /// named like the box's host, else like `host`; else, only when no host
    /// is known at all, the one named like `displayName`. Two named alike
    /// are no match.
    public static func resolve(owner: String? = nil, box: LiveBrowserBox?, host: String?, displayName: String?, computers: [LegacyLinkComputer]) -> LegacyLinkRoute {
        guard !computers.isEmpty else { return .unavailable(.noComputers) }
        if let owner, let own = computers.first(where: { $0.id == owner }) {
            debugLog("owner", own)
            return .computer(own.id)
        }
        if let id = box?.instanceId {
            let same = computers.filter { $0.instanceId == id }
            if same.count == 1 {
                debugLog("instanceId", same[0])
                return .computer(same[0].id)
            }
        }
        // A container's own name is never the box (the Docker host is), so
        // it is never compared: the next name decides, else nothing.
        let boxHost = box?.host.flatMap(hostName), host = host.flatMap(hostName)
        guard let name = boxHost ?? host ?? displayName.flatMap(hostName) else { return .unavailable(.noneNamed(nil)) }
        guard let key = matchKey(name) else { return .unavailable(.noneNamed(nil)) }
        let named = computers.filter { matchKey($0.name) == key }
        switch named.count {
        case 1:
            debugLog(boxHost != nil || host != nil ? "host" : "displayName", named[0])
            return .computer(named[0].id)
        case 0: return .unavailable(.noneNamed(stripDev(name)))
        default: return .unavailable(.severalNamed(stripDev(name)))
        }
    }

    /// A name as the comparison reads it: trimmed, a dev daemon's trailing
    /// `-dev` dropped, and in any case. An agent connection is shown under
    /// `AgentName.friendly` ("prep-pro" becomes "Prep Pro"), so the host is
    /// read the same way: "prep-pro", "prep-pro-dev", "Prep Pro" or
    /// "prep-pro.local" match the computer whose node is "prep-pro".
    static func matchKey(_ name: String) -> String? {
        let trimmed = stripDev(name)
        guard !trimmed.isEmpty else { return nil }
        return AgentName.friendly(trimmed).lowercased()
    }

    /// `name`, unless it is no computer's name but a container's: Docker
    /// names a container by its 12 or 64 hex digit id, and a process in
    /// one reports that as its host. Empty is none.
    static func hostName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let hex = (lower.count == 12 || lower.count == 64) && lower.allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isLowercase) }
        return hex ? nil : trimmed
    }

    static func stripDev(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4, trimmed.lowercased().hasSuffix("-dev") else { return trimmed }
        return String(trimmed.dropLast(4))
    }

    private static func debugLog(_ key: String, _ computer: LegacyLinkComputer) {
        #if DEBUG
        LiveBrowserLog.info("box route: matched by \(key) -> \(computer.id.prefix(8))")
        #endif
    }
}
