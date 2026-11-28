import Foundation

/// What the native VNC viewer (`LiveBrowserVNCController`) needs from the
/// thing it shows: the RFB password and a way to open the byte stream that
/// carries RFB. `LiveBrowserVNCTarget` (a held live browser) and
/// `ScreenTarget` (a machine's display) both conform.
///
/// `description` must never include the password.
public protocol VNCViewerTarget: Sendable, CustomStringConvertible {
    /// The VNC password the RFB handshake answers with; memory only.
    var password: String { get }
    /// A fresh stream carrying RFB to the VNC server, through `client`'s
    /// workspace proxy. Called again for each reconnect.
    func connect(_ client: AgentClient, workspaceID: String) async throws -> any BrowserStream
    /// The encodings to ask the server for; `.lossless` unless a target
    /// says otherwise.
    var encodingProfile: RFBEncodingProfile { get }
}

extension VNCViewerTarget {
    /// The live browser's stream stays lossless.
    public var encodingProfile: RFBEncodingProfile { .lossless }
}

public enum VNCViewerTargetError: Error, Equatable, Sendable {
    /// This kind of target can't be connected yet.
    case notImplemented
}
