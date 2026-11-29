#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

// Ours (addons): a chat's desktop mini player.

/// One chat's desktop, docked: the full-screen viewer kept alive while it
/// is minimized, and a small live picture of it over the composer, laid
/// out, dragged and resized as the live browser's player is
/// (`LiveBrowserDock`). One connection, two pictures: the viewer's VNC
/// controller hands each frame and its status to the player
/// (`mirror`, `mirrorStatus`).
///
/// The registry (`DesktopViewerRegistry`) keeps the chat as the viewer's
/// owner; the dock holds the viewer strongly, and hears from the registry
/// through the viewer's hooks (`onClosed`, `onBringForward`).
///
/// Off screen, or in the background, for `pauseGrace` the connection is
/// suspended ("Paused") and resumes when the chat shows again; the chat
/// closing disconnects. While the browser has the chat's one player slot
/// the mini is hidden and paused (`hide()`, `unhide()`).
@MainActor
final class DesktopDock: NSObject {
    private weak var host: UIViewController?
    /// The chat this dock is for: where the player was left is kept by it.
    let chatKey: String
    /// The docked viewer and its navigation, until disconnected or closed.
    private(set) var desktop: DesktopViewerController?
    private var navigation: UINavigationController?
    private(set) var player: DesktopPlayerView?
    /// The browser has the chat's player slot: no mini, and paused.
    private(set) var isHidden = false
    private(set) var isOnScreen = false
    /// The player came, went, moved or changed shape: the host lays out
    /// again.
    var onLayoutChange: (() -> Void)?
    /// The mini player is about to show: the browser's player makes way.
    var onPlayerOpens: (() -> Void)?
    /// The header's desktop button tapped (the chat decides what it does).
    var onHeaderTap: (() -> Void)?
    /// Browser or Desktop, while the chat has both.
    var chooser: UIMenu? { didSet { player?.chooser = chooser } }
    private var corner: LiveBrowserDockLayout.Corner
    private var big: Bool
    private var width: CGFloat?
    private var gripStart: CGFloat?
    private var atLimit: CGFloat?
    private var placed: (card: CGRect, anchor: CGFloat)?
    /// The picture's width over its height the player was last fitted to.
    private var fittedAspect: CGFloat?
    private var pause: Task<Void, Never>?
    static let pauseGrace: Duration = .seconds(5)

    /// The chat header's desktop button.
    private(set) lazy var headerItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "display"), primaryAction: UIAction { [weak self] _ in self?.onHeaderTap?() })
        item.accessibilityLabel = Strings.Desktop.showDesktop
        item.accessibilityIdentifier = "desktop-dock-open"
        return item
    }()

    init(host: UIViewController, chatKey: String) {
        self.host = host
        self.chatKey = chatKey
        let kept = Self.kept(chatKey, phone: LiveBrowserDock.isPhone)
        corner = kept.corner
        big = kept.big
        width = kept.width
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(appBackgrounded), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appForegrounded), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// The chat's dock up from `controller`: through its parents, its
    /// navigation and what presented it, to a chat screen.
    static func find(from controller: UIViewController) -> DesktopDock? {
        var seen = Set<ObjectIdentifier>()
        var queue: [UIViewController] = [controller]
        while let current = queue.popLast() {
            guard seen.insert(ObjectIdentifier(current)).inserted else { continue }
            if let chat = current as? LegacyChatViewController { return chat.desktopDock }
            if let navigation = current as? UINavigationController, let top = navigation.topViewController { queue.append(top) }
            queue += [current.presentingViewController, current.navigationController, current.parent].compactMap { $0 }
        }
        return nil
    }

    /// The desktop is open: from the full screen, the dock also shows it
    /// small. `expanded`, the full screen comes up now.
    func adopt(_ viewer: DesktopViewerController, navigation: UINavigationController, expanded: Bool) {
        if let desktop, desktop !== viewer { end() }
        desktop = viewer
        self.navigation = navigation
        viewer.minimize = { [weak self] in self?.minimize() }
        viewer.onDisconnect = { [weak self] in self?.end() }
        viewer.onClosed = { [weak self] in self?.dropViewer() }
        viewer.onBringForward = { [weak self] in self?.bringForward() }
        viewer.onMinimized = { [weak self, weak viewer] in
            // The registry's close dismisses it too, just before onClosed.
            guard viewer?.viewer.stopped == false else { return }
            self?.didMinimize()
        }
        // The connection starts as the VNC controller's view loads.
        viewer.loadViewIfNeeded()
        showPlayer()
        if expanded { expand() }
    }

    /// Whether the full screen is up (or on its way).
    var showsFullScreen: Bool {
        guard let navigation else { return false }
        return navigation.presentingViewController != nil && !navigation.isBeingDismissed
    }

    // MARK: Full screen

    /// The viewer full screen, zoomed from the player. Never pulled down
    /// while it has control: a drag there is the desktop's.
    func expand() {
        guard let desktop, let navigation, let host, host.viewIfLoaded?.window != nil, navigation.presentingViewController == nil else { return }
        cancelPause()
        desktop.viewer.resume()
        navigation.modalPresentationStyle = .fullScreen
        if let player {
            let options = UIViewController.Transition.ZoomOptions()
            options.interactiveDismissShouldBegin = { [weak desktop] _ in desktop?.viewer.inputEnabled != true }
            navigation.preferredTransition = .zoom(options: options) { [weak player] _ in player }
        } else {
            navigation.preferredTransition = nil
        }
        var presenter: UIViewController = host
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        presenter.present(navigation, animated: true)
    }

    /// The viewer's Minimize: back to the player, input off.
    func minimize() {
        guard let desktop, let navigation else { return }
        desktop.minimized()
        if player == nil { showPlayer() }
        guard navigation.presentingViewController != nil else { return }
        navigation.dismiss(animated: true) { [weak self] in self?.hostShows() }
    }

    /// The full screen went however it went (Minimize, a swipe down).
    func didMinimize() {
        guard let desktop else { return }
        desktop.minimized()
        if player == nil { showPlayer() }
        DispatchQueue.main.async { [weak self] in self?.hostShows() }
    }

    /// The registry wants the viewer seen (its owner asked again, or a
    /// password to ask): full screen.
    func bringForward() {
        guard desktop != nil else { return }
        if player == nil { showPlayer() }
        expand()
    }

    private func hostShows() {
        guard let view = host?.viewIfLoaded, view.window != nil else { return }
        setOnScreen(true)
    }

    // MARK: Ending

    /// ✕ or Disconnect: the connection stops, the machine is free, and the
    /// full screen goes if it shows.
    func end() {
        guard let desktop else { return }
        let navigation = self.navigation
        desktop.viewer.stop()
        DesktopViewerRegistry.shared.release(desktop, machineId: desktop.machineId)
        dropViewer()
        if let navigation, navigation.presentingViewController != nil { navigation.dismiss(animated: true) }
    }

    /// The chat closed: the desktop disconnects.
    func hostClosed() {
        end()
    }

    /// The viewer is no longer the dock's (the registry stopped and took
    /// it off screen, or `end`): the mini goes, nothing is dismissed here.
    func dropViewer() {
        guard let desktop else { return }
        cancelPause()
        desktop.viewer.mirror = nil
        desktop.viewer.mirrorStatus = nil
        desktop.minimize = nil
        desktop.onDisconnect = nil
        desktop.onClosed = nil
        desktop.onBringForward = nil
        desktop.onMinimized = nil
        self.desktop = nil
        navigation = nil
        isHidden = false
        fittedAspect = nil
        closePlayer(animated: true)
        onLayoutChange?()
    }

    // MARK: Sharing the slot with the browser

    /// The browser's player takes the chat's slot: the mini goes, paused.
    func hide() {
        guard let desktop, !isHidden else { return }
        isHidden = true
        closePlayer(animated: true)
        if !showsFullScreen {
            cancelPause()
            desktop.viewer.suspend()
        }
    }

    /// The mini has the slot again.
    func unhide() {
        guard desktop != nil else { return }
        showPlayer()
    }

    // MARK: On screen

    /// The chat shows (or its full screen does), or not: off, the
    /// connection is paused after `pauseGrace`.
    func setOnScreen(_ onScreen: Bool) {
        isOnScreen = onScreen
        if onScreen {
            cancelPause()
            if !isHidden || showsFullScreen { desktop?.viewer.resume() }
        } else {
            schedulePause()
        }
    }

    @objc private func appBackgrounded() {
        schedulePause()
    }

    @objc private func appForegrounded() {
        cancelPause()
        guard (isOnScreen && !isHidden) || showsFullScreen else { return }
        desktop?.viewer.resume()
    }

    private func schedulePause() {
        pause?.cancel()
        guard desktop != nil else { return }
        pause = Task { [weak self] in
            try? await Task.sleep(for: Self.pauseGrace)
            guard !Task.isCancelled, let self, let desktop = self.desktop else { return }
            let background = UIApplication.shared.applicationState == .background
            guard background || (!self.isOnScreen && !self.showsFullScreen) else { return }
            desktop.viewer.suspend()
        }
    }

    private func cancelPause() {
        pause?.cancel()
        pause = nil
    }

    // MARK: The player

    private func showPlayer() {
        guard let desktop else { return }
        isHidden = false
        onPlayerOpens?()
        openPlayer()
        if isOnScreen || showsFullScreen {
            cancelPause()
            desktop.viewer.resume()
        }
    }

    private func openPlayer() {
        guard let desktop, let view = host?.viewIfLoaded else { return }
        if let player {
            player.pulse()
            return
        }
        let player = DesktopPlayerView()
        self.player = player
        player.big = big
        player.chooser = chooser
        player.caption = Self.caption(desktop)
        player.onClose = { [weak self] in self?.end() }
        player.onFullScreen = { [weak self] in self?.expand() }
        player.onTap = { [weak self] in self?.expand() }
        player.onResize = { [weak self] in self?.resize() }
        player.onReconnect = { [weak self] in self?.reconnect() }
        player.onDrop = { [weak self] center in self?.drop(at: center) }
        player.onGrip = { [weak self] corner, state, translation in self?.grip(corner, state, translation) }
        player.onGripStep = { [weak self] step in self?.step(step) }
        view.addSubview(player)
        // Each delivers what it last had at once.
        desktop.viewer.mirrorStatus = { [weak player] status, busy in player?.show(status: status, busy: busy) }
        desktop.viewer.mirror = { [weak self] image in self?.show(image) }
        if let placed { layoutPlayer(card: placed.card, anchor: placed.anchor) }
        player.appear()
        onLayoutChange?()
    }

    private func closePlayer(animated: Bool) {
        guard let player else { return }
        self.player = nil
        desktop?.viewer.mirror = nil
        desktop?.viewer.mirrorStatus = nil
        player.disappear(animated: animated)
        onLayoutChange?()
    }

    private static func caption(_ desktop: DesktopViewerController) -> String {
        let display = desktop.displayName
        return display.isEmpty || display == desktop.machineName ? desktop.machineName : "\(desktop.machineName) · \(display)"
    }

    /// A frame: its display's part of it, and the player refitted when
    /// that part's shape changed.
    private func show(_ image: VNCImage) {
        guard let desktop, let player else { return }
        let region = desktop.shownRegion
        player.show(image.image, region: region, framebuffer: desktop.viewer.desktopSize)
        player.caption = Self.caption(desktop)
        let size = region?.size ?? CGSize(width: image.image.width, height: image.image.height)
        guard size.width > 0, size.height > 0 else { return }
        let aspect = size.width / size.height
        guard fittedAspect.map({ abs($0 - aspect) > 0.001 }) ?? true else { return }
        fittedAspect = aspect
        if let placed { layoutPlayer(card: placed.card, anchor: placed.anchor) }
        onLayoutChange?()
    }

    /// Reconnect: a paused connection resumes, one that gave up starts over.
    private func reconnect() {
        guard let desktop else { return }
        if desktop.viewer.isSuspended { desktop.viewer.resume() } else { desktop.viewer.restart() }
    }

    // MARK: Layout

    /// What rides the keyboard with the composer: the small player, at a
    /// bottom corner.
    var riders: [UIView] {
        guard let player, !corner.isTop, !big else { return [] }
        return [player]
    }

    /// How far the chat's content starts below the safe area's top: the
    /// big player's height and a gap while it shows, else 0.
    func topInset(in view: UIView) -> CGFloat {
        guard player != nil, big else { return 0 }
        let placed = placed ?? (view.bounds, view.bounds.height)
        return playerLayout(in: view, card: placed.card, anchor: placed.anchor).topInset
    }

    /// Where the player goes, in the host view's coordinates: the card's
    /// frame and the highest of the status line's top, the keyboard's.
    func layoutPlayer(card: CGRect, anchor: CGFloat) {
        placed = (card, anchor)
        guard let player, let view = host?.viewIfLoaded, !player.isDragging else { return }
        if player.superview !== view { view.addSubview(player) }
        view.bringSubviewToFront(player)
        player.apply(playerLayout(in: view, card: card, anchor: anchor))
    }

    private func playerLayout(in view: UIView, card: CGRect, anchor: CGFloat) -> LiveBrowserDockLayout {
        let strip = VoiceCoordinator.shared.sheetTop(in: view)
        return LiveBrowserDockLayout(.init(
            size: view.bounds.size, safeArea: LayoutInsets(view.safeAreaInsets), card: card,
            anchor: LiveBrowserDockLayout.anchor(anchor, strip), corner: corner, big: big,
            idiom: LiveBrowserDock.isPhone ? .phone : .pad, width: width, aspect: fittedAspect
        ))
    }

    /// ⇲ snaps to the other preset, the dragged size dropped.
    private func resize() {
        big.toggle()
        width = nil
        keep()
        player?.big = big
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
            if let placed = self.placed { self.layoutPlayer(card: placed.card, anchor: placed.anchor) }
            self.player?.layoutIfNeeded()
        }
        onLayoutChange?()
    }

    private func grip(_ grip: LiveBrowserDockLayout.Corner, _ state: UIGestureRecognizer.State, _ translation: CGPoint) {
        guard let player, let placed, let view = host?.viewIfLoaded else { return }
        let layout = playerLayout(in: view, card: placed.card, anchor: placed.anchor)
        switch state {
        case .began:
            gripStart = layout.frame.width
            atLimit = nil
            Haptics.prepare(.limit)
            player.isResizing = true
        case .changed:
            guard let start = gripStart else { return }
            resize(to: layout.width(dragging: grip, from: start, by: translation), in: layout)
        case .ended, .cancelled, .failed:
            guard gripStart != nil else { return }
            gripStart = nil
            player.isResizing = false
            keep()
            layoutPlayer(card: placed.card, anchor: placed.anchor)
        default: break
        }
    }

    private func step(_ step: Int) {
        guard player != nil, let placed, let view = host?.viewIfLoaded else { return }
        let layout = playerLayout(in: view, card: placed.card, anchor: placed.anchor)
        atLimit = nil
        resize(to: layout.frame.width + CGFloat(step) * LiveBrowserDockLayout.Metrics.resizeStep, in: layout)
        keep()
    }

    private func resize(to wanted: CGFloat, in layout: LiveBrowserDockLayout) {
        guard let placed else { return }
        let limited = layout.clamp(wanted)
        let limits = layout.limits
        let hit: CGFloat? = wanted <= limits.lowerBound ? limits.lowerBound : wanted >= limits.upperBound ? limits.upperBound : nil
        if let hit, hit != atLimit { Haptics.play(.limit) }
        atLimit = hit
        guard limited.rounded() != layout.frame.width else { return }
        width = limited.rounded()
        UIView.performWithoutAnimation { layoutPlayer(card: placed.card, anchor: placed.anchor) }
        if big { onLayoutChange?() }
    }

    private func drop(at center: CGPoint) {
        guard let view = host?.viewIfLoaded else { return }
        corner = LiveBrowserDockLayout.corner(nearest: center, in: view.bounds.size)
        keep()
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.4) {
            if let placed = self.placed { self.layoutPlayer(card: placed.card, anchor: placed.anchor) }
        }
        onLayoutChange?()
    }

    // MARK: Where it was left

    private static func key(_ chat: String) -> String { "desktopDock.\(chat)" }

    static func kept(_ chat: String, phone: Bool) -> LiveBrowserDockLayout.Kept {
        LiveBrowserDockLayout.Kept(stored: UserDefaults.standard.string(forKey: key(chat)), phone: phone)
    }

    private func keep() {
        let kept = LiveBrowserDockLayout.Kept(corner: corner, big: big, width: width)
        UserDefaults.standard.set(kept.stored, forKey: Self.key(chatKey))
    }
}
#endif
