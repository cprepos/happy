import Foundation
import HappyStore
import HappyWire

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
/// workspace of a paired computer decided by answers recorded when the
/// chat or its browser was created, never guessed: the computer the chat
/// belongs to (`owner`), the box the browser was created on
/// (`LiveBrowserBox`, its instance id), or the chat's own computer (the
/// `agentInstanceId` the CLI wrote into the session's metadata). Never by
/// a host name or a display name (prep-air reports its MAC as its host),
/// never one the person is asked for or picked before. Without a paired
/// computer that is one of those, nothing opens; there is no default one.
public enum LegacyLinkRoute: Equatable, Sendable {
    /// Through this agent connection's host workspace.
    case computer(String)
    /// No paired computer is the chat's: the browser's unavailable state,
    /// saying why.
    case unavailable(Unavailable)

    public enum Unavailable: Equatable, Sendable {
        /// No computer is paired at all.
        case noComputers
        /// No paired computer is the chat's; nil when nothing names one,
        /// which is the only way the route says it now (no computer is
        /// matched by name any more, so none is named here).
        case noneNamed(String?)
        /// More than one paired computer is named so. No route says this
        /// any more; it is kept for the words that still read it.
        case severalNamed(String)
    }

    /// The host the session's machine reports (`metadata.host`), else the
    /// host the session recorded. For display only (a viewer's title, a
    /// vault hint's `vnc://` host), never for routing: a host is no
    /// computer's identity (prep-air reports its MAC as its host).
    public static func host(session: SessionRecord?, machine: MachineRecord?) -> String? {
        func nonEmpty(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        return nonEmpty(machine?.metadata?["host"]?.stringValue) ?? nonEmpty(session?.metadata?["host"]?.stringValue)
    }

    /// The name the machine is shown under (`metadata.displayName`). For
    /// display only, never for routing.
    public static func displayName(machine: MachineRecord?) -> String? {
        let name = machine?.metadata?["displayName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    /// The happy-agent instance id of the computer the session runs on, as
    /// the CLI recorded it when it created the session
    /// (`metadata.agentInstanceId`); nil when it recorded none or one that
    /// is not an instance id (`HappyLink.isInstanceID`). A chat created
    /// before the CLI recorded it has none, and is not routed by any other
    /// answer.
    public static func agentInstance(session: SessionRecord?) -> String? {
        session?.metadata?["agentInstanceId"]?.stringValue.flatMap { HappyLink.isInstanceID($0) ? $0 : nil }
    }

    /// The happy-agent instance id of the computer the machine is, as the
    /// CLI recorded it in the machine's metadata (`metadata.agentInstanceId`);
    /// nil when it recorded none or a malformed one.
    public static func agentInstance(machine: MachineRecord?) -> String? {
        machine?.metadata?["agentInstanceId"]?.stringValue.flatMap { HappyLink.isInstanceID($0) ? $0 : nil }
    }

    /// The route for a link from a chat whose browser was created on `box`
    /// (nil before the chat's first browser result) and whose own computer
    /// is the happy-agent instance `chatAgent` (`agentInstance(session:)`).
    /// In order: the paired computer the chat belongs to (`owner`, an
    /// agent's own chat, `LegacyBrowserOwner`), always; else the one
    /// computer whose `instanceId` is the box's; else the one computer
    /// whose `instanceId` is `chatAgent`; else, when `hostWorkspaces` was
    /// asked, the one paired computer that has an active host workspace
    /// (`hostWorkspaceFallback`); else `.noneNamed(nil)`. Two computers
    /// with the same id are no match for that step. No name is ever
    /// compared.
    ///
    /// `hostWorkspaces` is what each connected computer answered to
    /// `GET /v0/workspaces` (`LegacyBrowserHostComputers`): true for an
    /// active host workspace, false for none, absent for no answer. Nil
    /// asks nothing of it. A box or recorded computer that answered false
    /// is passed over (a node whose chats' browsers run on the hive's
    /// bridge); the owner never is.
    public static func resolve(owner: String? = nil, box: LiveBrowserBox?, chatAgent: String?, computers: [LegacyLinkComputer], hostWorkspaces: [String: Bool]? = nil) -> LegacyLinkRoute {
        guard !computers.isEmpty else { return .unavailable(.noComputers) }
        if let owner, let own = computers.first(where: { $0.id == owner }) {
            debugLog("owner", own)
            return .computer(own.id)
        }
        func usable(_ computer: LegacyLinkComputer) -> Bool { hostWorkspaces?[computer.id] != false }
        if let id = box?.instanceId, let one = only(id, among: computers), usable(one) {
            debugLog("instanceId", one)
            return .computer(one.id)
        }
        if let id = chatAgent, let one = only(id, among: computers), usable(one) {
            debugLog("chatAgent", one)
            return .computer(one.id)
        }
        if let one = hostWorkspaceFallback(hostWorkspaces, among: computers) {
            debugLog("host workspace", one)
            return .computer(one.id)
        }
        return .unavailable(.noneNamed(nil))
    }

    /// The one computer among `computers` that answered it has an active
    /// host workspace (`hostWorkspaces[id] == true`); nil when none did,
    /// or several (which one is meant is not known), or nothing was asked.
    public static func hostWorkspaceFallback(_ hostWorkspaces: [String: Bool]?, among computers: [LegacyLinkComputer]) -> LegacyLinkComputer? {
        guard let hostWorkspaces else { return nil }
        let with = computers.filter { hostWorkspaces[$0.id] == true }
        return with.count == 1 ? with[0] : nil
    }

    /// The one computer among `computers` whose `instanceId` is `id`; nil
    /// for none, or for two or more (which one is meant is not known).
    static func only(_ id: String, among computers: [LegacyLinkComputer]) -> LegacyLinkComputer? {
        let same = computers.filter { $0.instanceId == id }
        return same.count == 1 ? same[0] : nil
    }

    /// `name`, unless it is no computer's name but a container's: Docker
    /// names a container by its 12 or 64 hex digit id, and a process in
    /// one reports that as its host. Empty is none. Used when reading a
    /// box's host (`LiveBrowserBox`), never for routing.
    static func hostName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let hex = (lower.count == 12 || lower.count == 64) && lower.allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isLowercase) }
        return hex ? nil : trimmed
    }

    private static func debugLog(_ key: String, _ computer: LegacyLinkComputer) {
        #if DEBUG
        LiveBrowserLog.info("box route: matched by \(key) -> \(computer.id.prefix(8))")
        #endif
    }
}
