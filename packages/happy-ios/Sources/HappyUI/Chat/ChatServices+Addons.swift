#if canImport(UIKit)
import HappyCore

// Our addition to `ChatControls`, kept out of ChatServices.swift's callers so
// upstream merges don't conflict there.

extension ChatControls {
    /// Upstream's deny, without a reason: `reason` is ours (a question's X
    /// tells the agent to carry on), so upstream's call sites stay as they are.
    func deny(sessionId: String, permissionId: String, mode: String?, allowedTools: [String]?, decision: ToolPermission.Decision?) async throws {
        try await deny(sessionId: sessionId, permissionId: permissionId, mode: mode, allowedTools: allowedTools, decision: decision, reason: nil)
    }
}
#endif
