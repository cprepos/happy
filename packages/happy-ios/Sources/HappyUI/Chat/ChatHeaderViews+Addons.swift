#if canImport(UIKit)
import HappyCore
import UIKit

// The desktop app's Load previous history on an empty chat, kept out of
// ChatHeaderViews.swift so upstream merges do not conflict there.
extension ChatPlaceholderView {
    /// The one button: Load previous history (or its Retry) for a desktop
    /// app chat with history left on the computer, else Retry or Load more.
    func addonsButtonTapped() {
        if case .empty(_, let paging, let history)? = content, ChatEmptyContent(paging: paging, history: history).isHistoryAction {
            onHistoryAction?()
        } else {
            onAction?()
        }
    }
}
#endif
