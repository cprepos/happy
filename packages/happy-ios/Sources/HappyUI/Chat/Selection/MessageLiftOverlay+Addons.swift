#if canImport(UIKit)
import UIKit

// Addons to `MessageLiftOverlay`, kept out of MessageLiftOverlay.swift so
// upstream merges don't conflict there: a lifted message answers Edit >
// Copy (⌘C) and Select All (⌘A). Its words are drawn, not a text view's,
// so nothing else does while it is lifted. With the keyboard put away the
// overlay is the first responder; Copy takes what is selected, else the
// whole message, as the menu's Copy; Select All selects all of the words,
// with their menu. The overrides stay in the class body, one line each.
extension MessageLiftOverlay {
    /// Whether Copy or Select All may run; nil for every other action.
    static func liftAllows(_ action: Selector, closing: Bool, selection: MessageTextSelectionView) -> Bool? {
        if action == #selector(UIResponderStandardEditActions.copy(_:)) { return !closing }
        if action == #selector(UIResponderStandardEditActions.selectAll(_:)) { return !closing && selection.run.length > 0 }
        return nil
    }
}
#endif
