import HappyCore
import UIKit

// Our addons for the Legacy home screen, kept out of HomeScreens.swift so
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
}
