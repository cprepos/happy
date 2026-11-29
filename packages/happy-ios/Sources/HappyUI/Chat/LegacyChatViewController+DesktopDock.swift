#if canImport(UIKit)
import HappyCore
import HappyStore
import UIKit

// Ours (addons): a Happy CLI chat's desktop mini player (`DesktopDock`),
// the header's desktop button, and the one mini player slot the chat's
// live browser and desktop share.

/// What the chat keeps for its desktop: the dock, whether its own computer
/// shares a display, and which mini player has the slot.
@MainActor
final class LegacyChatDesktop {
    let dock: DesktopDock
    /// The chat's own machine publishes screens: the header's button shows.
    var available = false
    /// The machine read for it, latest first.
    var reading: Task<Void, Never>?
    /// The chooser as last given the players: nil, none; else its check.
    var chooserShown: MiniPlayerKind??
    /// The mini player shown while both can show, kept per chat
    /// ("miniElected.<chatKey>").
    var elected: MiniPlayerKind {
        didSet { UserDefaults.standard.set(elected.rawValue, forKey: Self.key(dock.chatKey)) }
    }

    init(dock: DesktopDock) {
        self.dock = dock
        elected = UserDefaults.standard.string(forKey: Self.key(dock.chatKey)).flatMap(MiniPlayerKind.init(rawValue:)) ?? .browser
    }

    private static func key(_ chat: String) -> String { "miniElected.\(chat)" }
}

extension LegacyChatViewController {
    // MARK: Desktop mini player

    private static var desktopKey: UInt8 = 0

    /// Made on first use, as a lazy property would be.
    var desktopState: LegacyChatDesktop {
        if let kept = objc_getAssociatedObject(self, &Self.desktopKey) as? LegacyChatDesktop { return kept }
        let dock = DesktopDock(host: self, chatKey: "session.\(chatId)")
        let made = LegacyChatDesktop(dock: dock)
        objc_setAssociatedObject(self, &Self.desktopKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        dock.onLayoutChange = { [weak self] in
            self?.refreshMiniChooser()
            self?.view.setNeedsLayout()
        }
        // The desktop's mini shows: it has the slot, the browser's player goes.
        dock.onPlayerOpens = { [weak self] in
            guard let self else { return }
            self.desktopState.elected = .desktop
            self.liveDock.closePlayer(animated: true)
            self.refreshMiniChooser()
        }
        dock.onHeaderTap = { [weak self] in self?.desktopHeaderTapped() }
        return made
    }

    var desktopDock: DesktopDock { desktopState.dock }

    /// The live browser's part of the shared slot, set once with its dock
    /// (`liveBrowser`): its player showing elects the browser and hides the
    /// desktop's mini; a browser starting by itself doesn't take the slot
    /// from a live desktop, only shows the chooser.
    func shareMiniSlot(with dock: LiveBrowserDock) {
        dock.onPlayerOpens = { [weak self] in
            guard let self else { return }
            self.desktopState.elected = .browser
            self.desktopDock.hide()
            self.refreshMiniChooser()
        }
        dock.onPlayerMayAutoOpen = { [weak self] in
            guard let self else { return true }
            let state = self.desktopState
            return !(state.elected == .desktop && state.dock.desktop != nil)
        }
    }

    /// Both players' riders on the keyboard.
    var playerRiders: [UIView] { liveDock.riders + desktopDock.riders }

    /// The taller of the two big players' insets (only one shows).
    func playersTopInset(in view: UIView) -> CGFloat {
        max(liveDock.topInset(in: view), desktopDock.topInset(in: view))
    }

    /// The header's desktop button, while the chat's computer shares a
    /// display.
    var desktopHeaderItems: [UIBarButtonItem] {
        desktopState.available ? [desktopDock.headerItem] : []
    }

    // MARK: The chooser

    /// Browser or Desktop on both mini players while the chat has a live
    /// browser line and a docked desktop; none otherwise.
    func refreshMiniChooser() {
        let state = desktopState
        let both = liveDock.indicatorText != nil && state.dock.desktop != nil
        // The same chooser is left alone: a new menu would close one open.
        let shown: MiniPlayerKind? = both ? state.elected : nil
        if let last = state.chooserShown, last == shown { return }
        state.chooserShown = .some(shown)
        let menu = both ? MiniChooser.menu(elected: state.elected) { [weak self] kind in self?.electMini(kind) } : nil
        liveDock.chooser = menu
        state.dock.chooser = menu
    }

    /// The chooser's pick: that one's mini player, the other hidden.
    func electMini(_ kind: MiniPlayerKind) {
        let state = desktopState
        state.elected = kind
        switch kind {
        case .browser:
            state.dock.hide()
            liveDock.openPlayer()
        case .desktop:
            state.dock.unhide()
        }
        refreshMiniChooser()
    }

    /// The header's button: the desktop elected. Its mini shows again when
    /// the browser had the slot, else it opens full screen; with none open,
    /// the chat's own computer's desktop opens (the registry decides when
    /// another chat has it).
    private func desktopHeaderTapped() {
        view.endEditing(true)
        let state = desktopState
        state.elected = .desktop
        if state.dock.desktop != nil {
            if state.dock.isHidden { state.dock.unhide() } else { state.dock.expand() }
            refreshMiniChooser()
        } else {
            openOwnDesktop()
        }
    }

    /// The chat's own machine's desktop, docked as the mini player.
    func openOwnDesktop() {
        guard let machineId = desktopOwnMachineId else { return }
        let store = account.store
        Task { @MainActor [weak self] in
            let machine = await Task.detached(priority: .userInitiated) { try? store.machine(id: machineId) }.value
            guard let self, let machine else { return }
            self.openDesktop(machine: machine, session: self.account, context: self.context, screenId: nil, owner: self.desktopOwnerKey, mini: true)
        }
    }

    /// Whether the chat's own machine shares a display (its metadata's
    /// `screens`), read off the main thread; the header's button follows.
    func refreshDesktopAvailability() {
        let state = desktopState
        guard !isComposing, let machineId = desktopOwnMachineId else { return setDesktopAvailable(false) }
        let store = account.store
        state.reading?.cancel()
        state.reading = Task { @MainActor [weak self] in
            let machine = await Task.detached(priority: .utility) { try? store.machine(id: machineId) }.value
            guard !Task.isCancelled, let self else { return }
            self.setDesktopAvailable(!MachineScreens.parse(machine?.metadata).isEmpty)
        }
    }

    /// The button in or out of the header's items as they show now; a
    /// header not shown yet takes it with the rest (`composeItems`).
    private func setDesktopAvailable(_ available: Bool) {
        let state = desktopState
        guard available != state.available else { return }
        state.available = available
        guard var items = navigationItem.rightBarButtonItems else { return }
        let item = state.dock.headerItem
        items.removeAll { $0 === item }
        if available { items.append(item) }
        navigationItem.setRightBarButtonItems(items, animated: view.window != nil)
    }
}
#endif
