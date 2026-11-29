#if canImport(UIKit)
import HappyCore
import HappyStore
import UIKit

// Ours (addons): a Happy CLI chat's desktop mini player (`DesktopDock`),
// the header's menu that picks what the mini player shows, and the one
// mini player slot the chat's live browser and desktop share.

/// What the chat keeps for its desktop: the dock, whether its own computer
/// shares a display, and which mini player has the slot.
@MainActor
final class LegacyChatDesktop {
    let dock: DesktopDock
    /// The chat's own machine publishes screens: the menu lists Desktop.
    var available = false
    /// That machine's name, the menu's Desktop subtitle.
    var machineName: String?
    /// The header's button is in the header's items.
    var headerShown = false
    /// The machine read for it, latest first.
    var reading: Task<Void, Never>?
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
            self?.refreshMiniHeader()
            self?.view.setNeedsLayout()
        }
        // The desktop's mini shows: it has the slot, the browser's player goes.
        dock.onPlayerOpens = { [weak self] in
            guard let self else { return }
            self.desktopState.elected = .desktop
            self.liveDock.closePlayer(animated: true)
            self.refreshMiniHeader()
        }
        dock.headerItem.menu = UIMenu(title: Strings.Desktop.chooseTitle, children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.miniMenuItems() ?? [])
        }])
        return made
    }

    var desktopDock: DesktopDock { desktopState.dock }

    /// The live browser's part of the shared slot, set once with its dock
    /// (`liveBrowser`): its player showing elects the browser and hides the
    /// desktop's mini; a browser starting by itself doesn't take the slot
    /// from a live desktop (the header's menu picks it).
    func shareMiniSlot(with dock: LiveBrowserDock) {
        dock.onPlayerOpens = { [weak self] in
            guard let self else { return }
            self.desktopState.elected = .browser
            self.desktopDock.hide()
            self.refreshMiniHeader()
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

    /// The header's mini player button, while the chat's computer shares a
    /// display or the chat has a live browser.
    var desktopHeaderItems: [UIBarButtonItem] {
        desktopState.headerShown ? [desktopDock.headerItem] : []
    }

    // MARK: The header's menu

    /// The mini player showing now: nil, none.
    private var miniShown: MiniPlayerKind? {
        let state = desktopState
        if liveDock.player != nil { return .browser }
        if state.dock.desktop != nil, !state.dock.isHidden { return .desktop }
        return nil
    }

    /// Desktop, while the chat's computer shares a display, and Browser,
    /// greyed while the chat has no live browser; a check on the one shown.
    private func miniMenuItems() -> [UIMenuElement] {
        let state = desktopState
        let shown = miniShown
        var items: [UIMenuElement] = []
        if state.available {
            items.append(UIAction(title: Strings.Desktop.chooseDesktop, subtitle: state.machineName, image: UIImage(systemName: "display"),
                                  state: shown == .desktop ? .on : .off) { [weak self] _ in self?.desktopPicked() })
        }
        let line = liveDock.indicatorText
        items.append(UIAction(title: Strings.Desktop.chooseBrowser, subtitle: line ?? Strings.Desktop.noLiveBrowser, image: UIImage(systemName: "globe"),
                              attributes: line == nil ? .disabled : [], state: shown == .browser ? .on : .off) { [weak self] _ in self?.electMini(.browser) })
        return items
    }

    /// The header's button: its icon the mini shown (else the one there is
    /// to pick), in or out of the header's items as they show now; a header
    /// not shown yet takes it with the rest (`composeItems`).
    func refreshMiniHeader() {
        let state = desktopState
        let item = state.dock.headerItem
        let kind = miniShown ?? (state.available ? .desktop : .browser)
        let image = kind == .browser ? "globe" : "display"
        if item.image != UIImage(systemName: image) { item.image = UIImage(systemName: image) }
        let shows = state.available || liveDock.indicatorText != nil
        guard shows != state.headerShown else { return }
        state.headerShown = shows
        guard var items = navigationItem.rightBarButtonItems else { return }
        items.removeAll { $0 === item }
        if shows { items.append(item) }
        navigationItem.setRightBarButtonItems(items, animated: view.window != nil)
    }

    /// The menu's pick: that one's mini player, the other hidden.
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
        refreshMiniHeader()
    }

    /// The menu's Desktop: the desktop elected. Its mini shows again when
    /// the browser had the slot, else it opens full screen; with none open,
    /// the chat's own computer's desktop opens (the registry decides when
    /// another chat has it).
    private func desktopPicked() {
        view.endEditing(true)
        let state = desktopState
        state.elected = .desktop
        if state.dock.desktop != nil {
            if state.dock.isHidden { state.dock.unhide() } else { state.dock.expand() }
            refreshMiniHeader()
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
    /// `screens`), read off the main thread; the header's menu follows.
    func refreshDesktopAvailability() {
        let state = desktopState
        guard !isComposing, let machineId = desktopOwnMachineId else { return setDesktopAvailable(false) }
        let store = account.store
        state.reading?.cancel()
        state.reading = Task { @MainActor [weak self] in
            let machine = await Task.detached(priority: .utility) { try? store.machine(id: machineId) }.value
            guard !Task.isCancelled, let self else { return }
            state.machineName = LegacyLinkRoute.displayName(machine: machine) ?? LegacyLinkRoute.host(session: nil, machine: machine)
            self.setDesktopAvailable(!MachineScreens.parse(machine?.metadata).isEmpty)
        }
    }

    /// The menu's Desktop listed or not; the header's button follows.
    private func setDesktopAvailable(_ available: Bool) {
        let state = desktopState
        guard available != state.available else { return }
        state.available = available
        refreshMiniHeader()
    }
}
#endif
