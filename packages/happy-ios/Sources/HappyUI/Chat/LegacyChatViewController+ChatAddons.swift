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

    // Refresh

    /// The list's pull, which Command-R and the header's tap run too.
    weak var pull: PullToRefresh?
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

    // MARK: Refresh

    /// Pull-to-refresh on the transcript: armed only at its true top.
    func installPullToRefresh(_ ultra: ChatUltraListAdapter) {
        let pull = PullToRefresh(list: ultra.list) { [weak self] in
            await self?.refreshChat() ?? .offline
        }
        pull.isEnabled = { [weak self] in self?.pullMayRefresh ?? false }
        ultra.pull = pull
        chatAddons.pull = pull
    }

    /// A pull may arm only at the true top: no older page on its way and
    /// no grown window still to render, so it never fights the paging.
    var pullMayRefresh: Bool {
        guard !ComposeChat.isComposeId(chatId), !PendingChats.isPendingChatId(chatId) else { return false }
        return historyPager?.olderStatus(windowReachesOldest: reachesOldest) != .loading
            && windowRequests.grows == appliedGrows
    }

    /// Pull-to-refresh's work: the account's link and this chat's messages
    /// asked again, and an older page that failed asked for again once the
    /// link is back.
    func refreshChat() async -> RefreshOutcome {
        let outcome = await account.refresh(scope: .chat(chatId))
        if outcome == .refreshed, let historyPager,
           historyPager.olderStatus(windowReachesOldest: reachesOldest) == .error {
            historyPager.olderAction()
        }
        return outcome
    }

    /// The pull's refresh without the pull: Command-R, or the header's
    /// status tapped while it is not online.
    func refresh() {
        guard pullMayRefresh else { return }
        chatAddons.pull?.refresh()
    }

    /// Command-R (`keyCommands`).
    @objc func refreshFromKeyboard() { refresh() }

    /// While the header's status says the link is down a tap refreshes
    /// instead of opening the chat's info.
    func refreshOnHeaderTap(_ header: ChatHeaderView) {
        let open = header.onOpen
        header.onOpen = { [weak self] in
            guard let self else { return }
            if link != .online { refresh() } else { open?() }
        }
    }
}
#endif
