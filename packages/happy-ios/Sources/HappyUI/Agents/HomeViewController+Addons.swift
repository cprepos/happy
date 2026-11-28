#if canImport(UIKit)
import HappyCore
import UIKit

// Our pull to refresh on a computer's home, kept out of
// HomeViewController.swift so upstream merges do not conflict there.
extension HomeViewController {
    /// The sidebar's pull: the computer's connection and home asked again.
    /// It does not pull while there is no session or while `searching`.
    func installRefresh(searching: @escaping @MainActor () -> Bool) {
        let pull = PullToRefresh(list: sidebar.list) { [weak self] in
            await self?.session?.refresh() ?? .offline
        }
        pull.isEnabled = { [weak self] in self?.session != nil && !searching() }
        sidebar.pull = pull
    }

    /// The pull's refresh without the pull, its spinner held over the
    /// rows: Command-R, or the status tapped while it is not online.
    func refresh() {
        guard session != nil else { return }
        sidebar.pull?.refresh()
    }
}
#endif
