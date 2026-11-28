#if canImport(UIKit)
import HappyCore
import HappyStore
import UIKit

// Our additions to `LegacyChatViewController` other than the live browser
// (which is in LegacyChatViewController+Addons.swift), kept out of the
// upstream file so upstream merges don't conflict there; the upstream file
// only calls in, one line per call site marked `// addons`.

/// What the screen's addons keep between calls. An extension can't hold
/// stored properties, so the screen keeps this one object
/// (`LegacyChatViewController.chatAddons`).
@MainActor
final class LegacyChatAddons {
    // Desktop history

    /// A Claude Desktop chat's own `desktop-load-history` call
    /// (`DesktopHistoryButtonState`): one at a time.
    var desktopHistoryLoad: DesktopHistoryButtonState.Load = .idle
    /// Counts the chats the screen has ended (`resetDesktopHistory`): a
    /// load that answers for one left is dropped.
    var desktopHistoryGeneration = 0
    /// The older end and the placeholder show the load again.
    var desktopHistoryChanged: (@MainActor () -> Void)?
}

extension LegacyChatViewController {
    /// Where the screen keeps its `LegacyChatAddons`.
    private static var chatAddonsKey: UInt8 = 0

    /// Made on first use, as a lazy property would be.
    var chatAddons: LegacyChatAddons {
        if let kept = objc_getAssociatedObject(self, &Self.chatAddonsKey) as? LegacyChatAddons { return kept }
        let made = LegacyChatAddons()
        objc_setAssociatedObject(self, &Self.chatAddonsKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    // MARK: Desktop history

    /// Load previous history, from the older end and from the empty chat's
    /// placeholder; `changed` shows the load on both again.
    func installDesktopHistory(_ olderEnd: ChatOlderEndView, _ placeholder: ChatPlaceholderView, changed: @escaping @MainActor () -> Void) {
        chatAddons.desktopHistoryChanged = changed
        olderEnd.onHistoryAction = { [weak self] in self?.loadDesktopHistory() }
        placeholder.onHistoryAction = { [weak self] in self?.loadDesktopHistory() }
    }

    /// What the older end offers of a Claude Desktop chat's history.
    func desktopHistory(reachedOldest: Bool) -> DesktopHistoryButtonState {
        DesktopHistoryButtonState.resolve(metadata: session.metadata, reachedOldest: reachedOldest, load: chatAddons.desktopHistoryLoad)
    }

    /// The empty chat's placeholder with Load previous history in it.
    /// Nothing in the store: the oldest page is reached once the server has
    /// nothing either (`ChatEmptyContent`).
    func withDesktopHistory(_ content: ChatPlaceholderView.Content) -> ChatPlaceholderView.Content {
        guard case .empty(let state, let paging, _) = content else { return content }
        return .empty(state, paging, history: DesktopHistoryButtonState.resolve(metadata: session.record?.metadata, reachedOldest: true, load: chatAddons.desktopHistoryLoad))
    }

    /// The chat ended: a load still running is for the chat left.
    func resetDesktopHistory(_ olderEnd: ChatOlderEndView) {
        chatAddons.desktopHistoryGeneration += 1
        chatAddons.desktopHistoryLoad = .idle
        olderEnd.history = .hidden
    }

    /// Load previous history: `desktop-load-history` with no params. A
    /// spinner while it runs and Retry if it fails; on success the messages
    /// and the lower `before` arrive by sync, so nothing else is done. The
    /// same call from the older end and from the empty chat's placeholder.
    func loadDesktopHistory() {
        let state = chatAddons
        guard state.desktopHistoryLoad != .running else { return }
        let generation = state.desktopHistoryGeneration
        let sessionId = chatId
        let load = services.loadDesktopHistory
        state.desktopHistoryLoad = .running
        state.desktopHistoryChanged?()
        Task { [weak self] in
            let failed: Bool
            do { try await load(sessionId); failed = false } catch { failed = true }
            guard let self, self.chatAddons.desktopHistoryGeneration == generation else { return }
            self.chatAddons.desktopHistoryLoad = failed ? .failed : .idle
            self.chatAddons.desktopHistoryChanged?()
        }
    }
}
#endif
