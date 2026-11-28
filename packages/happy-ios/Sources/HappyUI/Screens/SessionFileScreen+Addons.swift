#if canImport(UIKit)
import HappyCore
import UIKit

// Our pull to refresh and Command-R on a chat's file, kept out of
// SessionFileScreen.swift so upstream merges do not conflict there.
extension SessionFileViewController {
    @objc func refreshFromKeyboard() { runRefresh(on: lines) }

    /// The pull: the file read again from the computer, and the account's
    /// link asked again when that read fails.
    func reload() async -> RefreshOutcome {
        loadTask?.cancel()
        load()
        _ = await loadTask?.value
        guard error != nil else { return .refreshed }
        return await session.refresh(scope: .chat(sessionId))
    }
}
#endif
