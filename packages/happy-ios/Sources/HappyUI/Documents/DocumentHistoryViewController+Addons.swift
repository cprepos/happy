#if canImport(UIKit)
import HappyCore
import UIKit

// Our pull to refresh and Command-R on a document's history, kept out of
// DocumentHistoryViewController.swift so upstream merges do not conflict there.
extension DocumentHistoryViewController {
    @objc func refreshFromKeyboard() { runRefresh(on: tableView) }

    /// The pull: the log read again, and the computer's connection
    /// started over first when that read fails.
    func reload() async -> RefreshOutcome {
        if await load().value { return .refreshed }
        let outcome = await session.refresh()
        return await load().value ? .refreshed : outcome
    }
}
#endif
