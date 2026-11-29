import Foundation
import HappyStore

/// Where a Happy CLI chat's browser goes: its links, its live view and
/// Take control, all one way. The paired computer is the box the request
/// names (`LegacyLinkRoute`); on that computer, the host workspace is the
/// one the folder the chat runs in is in (`BrowserHostWorkspaces.pick(path:)`).
public enum LegacyBrowserRoute: Sendable {
    /// Through this agent connection, in the workspace `workspace` finds.
    case computer(String, workspace: LegacyBrowserWorkspace)
    /// No paired computer is the box: the browser's unavailable state.
    case unavailable(LegacyLinkRoute.Unavailable)

    /// The route for `session` on `machine` (nil when the store has none),
    /// among `computers`, to the box the request names (`box`, nil when it
    /// names none), or to `owner`, the computer the chat belongs to
    /// (`LegacyBrowserOwner`), first. A session not yet read names no
    /// folder: the first host workspace is used. `byName` false (the live
    /// browser) never matches a computer by the session's host or the
    /// machine's display name: only the owner or the box decide, else
    /// `.noneNamed(nil)`, and the chat is asked for on every computer
    /// (`LiveBrowserDock.route`).
    public static func resolve(session: SessionRecord?, machine: MachineRecord?, computers: [LegacyLinkComputer], box: LiveBrowserBox?, owner: String? = nil, byName: Bool = true) -> LegacyBrowserRoute {
        let workspace = session.map(LegacyBrowserWorkspace.init(session:)) ?? LegacyBrowserWorkspace(sessionID: "", path: nil)
        switch LegacyLinkRoute.resolve(
            owner: owner, box: box, host: byName ? LegacyLinkRoute.host(session: session, machine: machine) : nil,
            displayName: byName ? LegacyLinkRoute.displayName(machine: machine) : nil, computers: computers
        ) {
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
