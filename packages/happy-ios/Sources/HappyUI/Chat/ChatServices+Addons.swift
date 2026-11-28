#if canImport(UIKit)
import HappyCore

// Our additions to `ChatControls` and `ChatServices`, kept out of
// ChatServices.swift and its callers so upstream merges don't conflict there.

extension ChatControls {
    /// Upstream's deny, without a reason: `reason` is ours (a question's X
    /// tells the agent to carry on), so upstream's call sites stay as they are.
    func deny(sessionId: String, permissionId: String, mode: String?, allowedTools: [String]?, decision: ToolPermission.Decision?) async throws {
        try await deny(sessionId: sessionId, permissionId: permissionId, mode: mode, allowedTools: allowedTools, decision: decision, reason: nil)
    }
}

extension ChatServices {
    /// `desktop-load-history`: a desktop app chat's next chunk of earlier
    /// history, which then arrives by sync. Throws for Retry.
    static func addonsLoadDesktopHistory(_ actions: SessionActions) -> @Sendable (_ sessionId: String) async throws -> Void {
        { id in _ = try await actions.sessionLoadDesktopHistory(sessionId: id) }
    }
}
#endif
