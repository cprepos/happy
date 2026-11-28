#if canImport(UIKit)
import HappyCore
import UIKit

// Our addons for the Legacy home screen (its refresh, and its reconnect
// on a move to another interface), kept out of HomeScreens.swift so
// upstream merges do not conflict there.
extension LegacyHomeViewController {
    /// Whether the way out moved to another interface (Wi-Fi to cellular,
    /// or back) since last heard: the socket is left on the old one, dead
    /// but still looking connected, so it is reconnected as on coming back.
    /// A move heard while there is no way out waits for one, as in
    /// `Session`'s watch.
    func networkMoved(_ satisfied: Bool) -> Bool {
        let moves = NetworkPath.shared.moves
        let moved = satisfied && moves != networkMoves
        if satisfied { networkMoves = moves }
        return moved
    }

    /// Asks the server again for home: through the list's pull, so its
    /// spinner shows, or straight to the account when no list is up (the
    /// connecting and offline notices). Command-R, or the status tapped
    /// while not online (`AccountSwitcher.onRefresh`).
    func refresh() {
        if let list = content as? SessionListViewController {
            list.refresh()
        } else {
            Task { [session] in _ = await session.refresh(scope: .home) }
        }
    }

    @objc func refreshFromKeyboard() { refresh() }
}
#endif
