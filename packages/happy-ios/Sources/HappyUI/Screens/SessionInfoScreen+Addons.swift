#if canImport(UIKit)
import HappyCore
import UIKit

// Our pull to refresh and Command-R on a chat's info, kept out of
// SessionInfoScreen.swift so upstream merges do not conflict there.
extension SessionInfoViewController {
    @objc func refreshFromKeyboard() { runRefresh(on: scroll) }

    /// The pull: the chat's own state asked of the server again, and its
    /// git status read again beside it. A page that never loaded starts
    /// its reading over too.
    func reload() async -> RefreshOutcome {
        if loadState != .ready { retryLoading() }
        let git = session.detailGitStatus
        let id = sessionId
        let status = Task { _ = await git.refresh(sessionId: id) }
        let outcome = await session.refresh(scope: .chat(id))
        await status.value
        return outcome
    }
}
#endif
