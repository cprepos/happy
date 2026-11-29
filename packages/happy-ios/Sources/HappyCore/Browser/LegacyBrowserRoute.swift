import Foundation
import HappyStore

/// Where a Happy CLI chat's browser goes: its links, its live view and
/// Take control, all one way. The paired computer is the one recorded
/// answers name (`LegacyLinkRoute`): the chat's owner, the box its browser
/// was created on, else the chat's own computer by the `agentInstanceId`
/// the CLI wrote into the session; on that computer, the host workspace is
/// the one the folder the chat runs in is in (`BrowserHostWorkspaces.pick(path:)`).
public enum LegacyBrowserRoute: Sendable {
    /// Through this agent connection, in the workspace `workspace` finds.
    case computer(String, workspace: LegacyBrowserWorkspace)
    /// No paired computer is the chat's: the browser's unavailable state.
    case unavailable(LegacyLinkRoute.Unavailable)

    /// The route for `session` among `computers`: to `owner`, the computer
    /// the chat belongs to (`LegacyBrowserOwner`), first; else to the box
    /// the chat's browser was created on (`box`, nil when no result names
    /// one yet); else to the chat's own computer, by the instance id the
    /// session recorded (`LegacyLinkRoute.agentInstance(session:)`). Never
    /// by the session's host or the machine's display name: with none of
    /// those, `.noneNamed(nil)`. A session not yet read names no folder:
    /// the first host workspace is used. `hostWorkspaces`, when asked
    /// (`LegacyBrowserHostComputers`), adds the fallback to the one paired
    /// computer with a host workspace (`LegacyLinkRoute.resolve`).
    public static func resolve(session: SessionRecord?, computers: [LegacyLinkComputer], box: LiveBrowserBox?, owner: String? = nil, hostWorkspaces: [String: Bool]? = nil) -> LegacyBrowserRoute {
        let workspace = session.map(LegacyBrowserWorkspace.init(session:)) ?? LegacyBrowserWorkspace(sessionID: "", path: nil)
        switch LegacyLinkRoute.resolve(owner: owner, box: box, chatAgent: LegacyLinkRoute.agentInstance(session: session), computers: computers, hostWorkspaces: hostWorkspaces) {
        case .computer(let id): return .computer(id, workspace: workspace)
        case .unavailable(let why): return .unavailable(why)
        }
    }

    /// The machine the session says it runs on.
    public static func machineId(_ session: SessionRecord) -> String? {
        session.metadata?["machineId"]?.stringValue
    }
}

/// Finds a Happy CLI session's host workspace on a paired computer, by the
/// folder the session runs in (`metadata.path`).
public struct LegacyBrowserWorkspace: Equatable, Sendable {
    public let sessionID: String
    public let path: String?

    public init(sessionID: String, path: String?) {
        self.sessionID = sessionID; self.path = path
    }

    public init(session: SessionRecord) {
        self.init(sessionID: session.id, path: session.metadata?["path"]?.stringValue)
    }

    /// The workspace on `client`'s computer.
    public func find(_ client: AgentClient) async throws -> String {
        try await client.browserWorkspace(path: path, sessionID: sessionID)
    }
}
