#if canImport(UIKit)
import HappyCore
import UIKit

// Our pull to refresh on the Legacy home list, kept out of
// SessionListScreens.swift so upstream merges do not conflict there.
extension SessionListViewController {
    /// The list's pull: the account's home asked of the server again.
    func installRefresh() {
        rendered.pull = PullToRefresh(list: rendered.list) { [weak self] in
            await self?.session.refresh(scope: .home) ?? .offline
        }
    }

    /// The pull's refresh without the pull, its spinner held over the
    /// rows: home's Command-R, or its status tapped while not online.
    func refresh() { rendered.pull?.refresh() }
}
#endif
