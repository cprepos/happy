#if canImport(UIKit)
import HappyCore
import UIKit

// Our pull to refresh and Command-R on a chat's changes, kept out of
// SessionChangesScreen.swift so upstream merges do not conflict there.
extension SessionChangesViewController {
    @objc func refreshFromKeyboard() { runRefresh(on: list.collectionView) }

    /// The pull: the changes read again from the computer, and the
    /// account's link asked again when that read finds no answer.
    func reload() async -> RefreshOutcome {
        switch mode {
        case .happyAgent?:
            loadGitState()
            _ = await gitStateTask?.value
            if case .ready = gitLoad { return .refreshed }
        case .legacy?:
            if await session.detailGitStatus.refresh(sessionId: sessionId) != nil { return .refreshed }
        case nil:
            break
        }
        return await session.refresh(scope: .chat(sessionId))
    }
}
#endif
