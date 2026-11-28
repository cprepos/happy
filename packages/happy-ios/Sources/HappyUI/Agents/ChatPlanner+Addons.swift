#if canImport(UIKit)
import UIKit

// Our addition to `ChatPlanner`, kept out of `ChatPlanner.swift` so upstream
// merges don't conflict there. The live browsers an agent message linked
// (`ChatItem.Piece.liveBrowser`) are drafted in `body` as its own first
// cases, away from where upstream adds: each across the column, as an
// inline page is, at its own height.

extension ChatPlanner {
    /// A live browser's card, which never measures itself.
    static let liveBrowserHeight = LiveBrowserChipView.height
}
#endif
