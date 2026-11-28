import Foundation

/// A desktop display the viewer can open over VNC: one endpoint per display,
/// as a machine publishes it in its metadata (`screens`). Mirrors happy-cli's
/// `src/addons/screens/types.ts` `Screen`.
public struct Screen: Codable, Hashable, Sendable {
    /// RFB security the server offers.
    public enum Auth: String, Codable, Hashable, Sendable {
        /// VNC password (RFB security type 2).
        case vnc
        /// Apple Remote Desktop account login (RFB security type 30).
        case ard
        /// No authentication.
        case unauthenticated = "none"
    }

    /// Stable per machine, e.g. `display-1`.
    public var id: String
    /// What the display switcher shows.
    public var name: String
    /// 1-based display number, in the order the OS reports them.
    public var index: Int
    /// The OS's main display; the viewer opens it first.
    public var primary: Bool
    /// The VNC server, as the happy-agent workspace proxy reaches it.
    public var host: String
    public var port: Int
    public var auth: Auth
    public var width: Int?
    public var height: Int?

    public init(id: String, name: String, index: Int, primary: Bool, host: String, port: Int, auth: Auth, width: Int? = nil, height: Int? = nil) {
        self.id = id
        self.name = name
        self.index = index
        self.primary = primary
        self.host = host
        self.port = port
        self.auth = auth
        self.width = width
        self.height = height
    }
}

/// A machine's display, ready for the VNC viewer: a sibling of
/// `LiveBrowserVNCTarget`. The password is the screen's VNC password, read
/// from the Keychain by the caller; it lives only in memory and never in
/// `description`.
public struct ScreenTarget: Hashable, Sendable {
    public let machineId: String
    public let screen: Screen
    public let password: String

    public init(machineId: String, screen: Screen, password: String) {
        self.machineId = machineId
        self.screen = screen
        self.password = password
    }
}

extension ScreenTarget: CustomStringConvertible, CustomDebugStringConvertible {
    /// Never the password, for logs.
    public var description: String { "ScreenTarget(\(machineId.prefix(6))…, \(screen.id))" }
    public var debugDescription: String { description }
}

extension ScreenTarget: VNCViewerTarget {
    public func connect(_ client: AgentClient, workspaceID: String) async throws -> any BrowserStream {
        // Raw TCP to the VNC server through the workspace's proxy, no websockify.
        guard let authority = screen.authority else { throw BrowserError.forbidden }
        return try await client.screenTunnel(.workspace(workspaceID), target: authority)
    }

    /// A desktop may be off the LAN (cellular): Tight with JPEG.
    public var encodingProfile: RFBEncodingProfile { .remote }
}
