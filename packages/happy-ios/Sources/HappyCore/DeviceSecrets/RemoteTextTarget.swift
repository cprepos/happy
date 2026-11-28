import Foundation

// Ours (addons): device secret handoff.
//
// Isolation rules for everything that touches a device secret:
// - A secret only ever lives in the iOS app. Nothing here sends one to the
//   agent, the CLI, the server, the bridge or an MCP.
// - Never log a value, put it in a session message, analytics, a crash
//   report, disk or the Keychain.
// - A value is a String only for the moment it is handed over; keep no copy.

/// A live viewer (desktop or browser) that a device secret can be delivered
/// into. Only the secret sinks (`TypeIntoViewerSink`, `RemoteClipboardSink`)
/// call these, each with a value it holds only for that call. Conformers
/// must not log, store or forward the text anywhere but the RFB stream.
@MainActor
public protocol RemoteTextTarget: AnyObject {
    /// Types `s` as key events on the remote machine, so it never sits in
    /// the remote clipboard.
    func typeText(_ s: String)
    /// Puts `s` on the remote clipboard (RFB ClientCutText) and pastes it
    /// there (Ctrl+V).
    func sendRemoteClipboard(_ s: String)
    /// Blanks the remote clipboard (an empty ClientCutText).
    func clearRemoteClipboard()
}
