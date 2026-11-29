#if canImport(UIKit)
import GameController
import HappyCore
import HappyLayout
import UIKit

/// Which viewer Take control opens: the native one, or noVNC's web page
/// as before, kept as a fallback. This device's choice, off by default.
enum LiveBrowserViewerSetting {
    static let key = "liveBrowserUsesNoVNC"

    static var usesWebViewer: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// The native viewer of a held live browser: its VNC socket, through the
/// workspace proxy, drawn by `LiveBrowserVNCView`, with a bar for the
/// keyboard, paste and copy, the trackpad and a right click; More
/// fits the zoomed page back to the screen. Any `VNCViewerTarget` opens in
/// it: a machine's desktop (`DesktopViewerController`) too, which sets the
/// hooks below; left alone they keep the browser's behaviour.
///
/// Typing needs no Keyboard button: it is the first responder while it
/// shows, so a hardware keyboard's keys always reach the browser, and the
/// on-screen keyboard comes up by itself when a tap puts the page's focus
/// in a field (the bridge's `editable_focused`, asked for just after the
/// tap) and goes again when the focus leaves it. A dropped
/// connection is tried again while the link is held; after a few tries in
/// a row with nothing it gives up (`onGiveUp`).
@MainActor
final class LiveBrowserVNCController: UIViewController {
    typealias Connect = @Sendable () async throws -> any BrowserStream

    static let attempts = 5

    /// What the status box says; the browser's unless a viewer sets its own.
    struct Texts {
        var connecting: String
        var reconnecting: String
        var failed: String
        var wrongPassword: String

        static var browser: Texts {
            typealias S = Strings.LiveBrowser.Viewer
            return Texts(connecting: S.connecting, reconnecting: S.reconnecting, failed: S.failed, wrongPassword: S.wrongPassword)
        }
    }

    private(set) var target: any VNCViewerTarget
    private var connect: Connect
    /// The connection is gone for good: the dock drops the control page.
    var onGiveUp: (() -> Void)?
    /// The bar's More menu: switch to the web viewer. Nil, it isn't offered.
    var onUseWebViewer: (() -> Void)? { didSet { if isViewLoaded, (oldValue == nil) != (onUseWebViewer == nil) { configureBar() } } }
    /// The server refused the password. Set, it is called instead of
    /// `onGiveUp` (the status says so), so the viewer can ask again and
    /// `switchTarget` with the new one.
    var onAuthenticationFailed: (() -> Void)?
    /// The server's greeting: the framebuffer's size and the desktop's name.
    var onConnected: ((_ width: Int, _ height: Int, _ name: String) -> Void)?
    /// A failure no retry will mend, with what the status says; nil retries.
    var finalFailure: ((any Error) -> String?)?
    var texts = Texts.browser
    /// More buttons for the bar, before More (the device secret key).
    var extraToolbarItems: [UIBarButtonItem] = [] { didSet { if isViewLoaded { configureBar() } } }
    /// More actions at the top of the More menu.
    var extraMoreActions: [UIMenuElement] = [] { didSet { if isViewLoaded { configureBar() } } }
    /// Whether taps, keys and pastes reach the remote screen. Off, the view
    /// still zooms and pans, and nothing is sent (view only).
    var inputEnabled = true { didSet { if inputEnabled != oldValue { applyInput() } } }
    /// The key Paste holds with V, and the key row's ⌘: Ctrl for the
    /// browser (Linux), Super for a Mac's desktop, whose server reads it as ⌘.
    var commandKeysym: UInt32 = VNCKeys.control { didSet { screen.commandKeysym = commandKeysym } } // addons: a hardware ⌘ too
    /// The remote framebuffer's size, once connected.
    private(set) var desktopSize: CGSize?
    /// Reads the state now: whether the page's focus is in a field, nil
    /// when the bridge doesn't say (one before `editable_focused`).
    var readFocus: (@MainActor () async -> Bool?)?
    /// `controlsTop` moved: the bar, or the keyboard under it, came or went.
    var onControlsMoved: (() -> Void)?

    let screen = LiveBrowserVNCView()
    private let bar = UIToolbar()
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusBox = UIView()
    private let toast = UILabel()
    private var toastClear: Task<Void, Never>?
    private lazy var keyRow = LiveBrowserVNCKeyRow(screen: screen, command: commandKeysym)
    private var placedControlsTop: CGFloat?

    private var client: VNCClient?
    private var session: Task<Void, Never>?
    /// Bumped with each target or restart: events from an older client are dropped.
    private var generation = 0
    private(set) var connected = false
    private(set) var stopped = false
    /// The connection is dropped for now (`suspend()`), not for good:
    /// `resume()` opens it again.
    private(set) var isSuspended = false // addons: the desktop mini player pauses
    /// What the browser last put on its clipboard; copied to this device's
    /// only when Copy is tapped.
    private(set) var serverClipboard: String?

    private let keyboardItem = UIBarButtonItem()
    private let pasteItem = UIBarButtonItem()
    private let copyItem = UIBarButtonItem()
    private let trackpadItem = UIBarButtonItem()
    private let rightClickItem = UIBarButtonItem()
    private let moreItem = UIBarButtonItem()

    /// The page's focus as the state last said it, while held.
    private var pageFocus: Bool?
    /// The on-screen keyboard is up because the focus went into a field:
    /// it goes again when the focus leaves. One opened with the Keyboard
    /// button stays until it is hidden.
    private var keyboardFollowsFocus = false
    /// The reads after a tap.
    private var focusCheck: Task<Void, Never>?

    init(target: any VNCViewerTarget, connect: @escaping Connect) {
        self.target = target
        self.connect = connect
        super.init(nibName: nil, bundle: nil)
    }

    /// The target opened as it opens itself, in `workspaceID` on `client`.
    convenience init(target: any VNCViewerTarget, client: AgentClient, workspaceID: String) {
        self.init(target: target) { try await target.connect(client, workspaceID: workspaceID) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityIdentifier = "live-browser-vnc"
        screen.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        statusBox.translatesAutoresizingMaskIntoConstraints = false
        toast.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(screen)
        view.addSubview(bar)
        view.addSubview(statusBox)
        view.addSubview(toast)

        status.textColor = .white
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.numberOfLines = 0
        status.textAlignment = .center
        status.accessibilityIdentifier = "live-browser-vnc-status"
        spinner.color = .white
        spinner.hidesWhenStopped = true
        let statusStack = UIStackView(arrangedSubviews: [spinner, status])
        statusStack.axis = .vertical
        statusStack.spacing = 8
        statusStack.alignment = .center
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusBox.addSubview(statusStack)
        statusBox.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        statusBox.layer.cornerRadius = 12
        statusBox.isUserInteractionEnabled = false

        toast.textColor = .white
        toast.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        toast.font = .preferredFont(forTextStyle: .footnote)
        toast.numberOfLines = 0
        toast.textAlignment = .center
        toast.layer.cornerRadius = 8
        toast.layer.masksToBounds = true
        toast.isHidden = true
        toast.accessibilityIdentifier = "live-browser-vnc-toast"

        NSLayoutConstraint.activate([
            screen.topAnchor.constraint(equalTo: view.topAnchor),
            screen.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            screen.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            screen.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // Above the keyboard while it shows, the safe area's bottom else.
            bar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            statusBox.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
            statusBox.centerYAnchor.constraint(equalTo: screen.centerYAnchor),
            statusBox.widthAnchor.constraint(lessThanOrEqualTo: screen.widthAnchor, constant: -48),
            statusStack.topAnchor.constraint(equalTo: statusBox.topAnchor, constant: 16),
            statusStack.bottomAnchor.constraint(equalTo: statusBox.bottomAnchor, constant: -16),
            statusStack.leadingAnchor.constraint(equalTo: statusBox.leadingAnchor, constant: 20),
            statusStack.trailingAnchor.constraint(equalTo: statusBox.trailingAnchor, constant: -20),
            toast.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: screen.bottomAnchor, constant: -16),
            toast.widthAnchor.constraint(lessThanOrEqualTo: screen.widthAnchor, constant: -48),
        ])
        view.keyboardLayoutGuide.usesBottomSafeArea = true

        // Everything the screen sends goes through here, so view only is
        // decided in one place.
        screen.send = { [weak self] events in
            guard let self, self.inputEnabled else { return }
            self.client?.pointer(events)
        }
        screen.sendKey = { [weak self] keysym, modifiers in
            guard let self, self.inputEnabled else { self?.viewOnlyInputDropped(); return } // addons: says how to take control
            self.client?.tap(keysym, modifiers: modifiers)
        }
        screen.sendText = { [weak self] text in
            guard let self, self.inputEnabled else { self?.viewOnlyInputDropped(); return } // addons: says how to take control
            self.client?.type(text)
        }
        screen.onPaste = { [weak self] in
            guard let self, self.inputEnabled else { self?.viewOnlyInputDropped(); return } // addons: says how to take control
            self.paste()
        }
        screen.onArmedChange = { [weak self] in self?.keyRow.update() }
        screen.onTap = { [weak self] in self?.screenTapped() }
        screen.onRightClickUsed = { [weak self] in self?.showRightClick(armed: false) }
        screen.onResigned = { [weak self] in self?.keyboardWentDown() }

        configureBar()
        show(status: texts.connecting, busy: true)
        start()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = controlsTop
        guard top != placedControlsTop else { return }
        placedControlsTop = top
        onControlsMoved?()
    }

    /// The top of the controls at the bottom, in this view: the bar's, or
    /// the key row's over the keyboard while it shows. What stands over
    /// the page (the approval bar) keeps above it.
    var controlsTop: CGFloat {
        let row = keyRow.window != nil ? keyRow.convert(keyRow.bounds, to: view).minY : .infinity
        return min(bar.frame.minY, row)
    }

    // MARK: The bar

    private func configureBar() {
        typealias S = Strings.LiveBrowser.Viewer
        keyboardItem.image = UIImage(systemName: "keyboard")
        keyboardItem.accessibilityLabel = S.keyboard
        keyboardItem.accessibilityIdentifier = "live-browser-vnc-keyboard"
        keyboardItem.primaryAction = UIAction(title: S.keyboard, image: UIImage(systemName: "keyboard")) { [weak self] _ in self?.toggleKeyboard() }

        pasteItem.image = UIImage(systemName: "doc.on.clipboard")
        pasteItem.accessibilityLabel = S.paste
        pasteItem.accessibilityIdentifier = "live-browser-vnc-paste"
        pasteItem.menu = UIMenu(children: [
            UIAction(title: S.paste, subtitle: S.pasteDetail, image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                if self?.viewOnlyBarButtonBlocked() == true { return } // addons: says how to take control
                self?.paste()
            },
            UIAction(title: S.typeClipboard, subtitle: S.typeClipboardDetail, image: UIImage(systemName: "keyboard.badge.ellipsis")) { [weak self] _ in
                if self?.viewOnlyBarButtonBlocked() == true { return } // addons: says how to take control
                self?.typeClipboard()
            },
        ])
        pasteItem.primaryAction = nil

        copyItem.image = UIImage(systemName: "doc.on.doc")
        copyItem.accessibilityLabel = S.copy
        copyItem.accessibilityIdentifier = "live-browser-vnc-copy"
        copyItem.primaryAction = UIAction(title: S.copy, image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.copy() }
        copyItem.isEnabled = serverClipboard != nil

        trackpadItem.image = UIImage(systemName: "rectangle.and.hand.point.up.left")
        trackpadItem.accessibilityLabel = S.trackpad
        trackpadItem.accessibilityIdentifier = "live-browser-vnc-trackpad"
        trackpadItem.primaryAction = UIAction(title: S.trackpad, image: UIImage(systemName: "rectangle.and.hand.point.up.left")) { [weak self] _ in
            self?.toggleTrackpad()
        }

        rightClickItem.image = UIImage(systemName: "cursorarrow.click.2")
        rightClickItem.accessibilityLabel = S.rightClick
        rightClickItem.accessibilityIdentifier = "live-browser-vnc-right-click"
        rightClickItem.accessibilityValue = S.rightClickOff
        rightClickItem.primaryAction = UIAction(title: S.rightClick, image: UIImage(systemName: "cursorarrow.click.2")) { [weak self] _ in
            self?.toggleRightClick()
        }

        moreItem.image = UIImage(systemName: "ellipsis")
        moreItem.accessibilityLabel = S.more
        moreItem.accessibilityIdentifier = "live-browser-vnc-more"
        var more: [UIMenuElement] = extraMoreActions
        // Zoomed in, back out to the whole page.
        more.append(UIAction(title: S.fit, subtitle: S.fitDetail, image: UIImage(systemName: "arrow.down.right.and.arrow.up.left")) { [weak self] _ in
            self?.screen.fit()
        })
        if onUseWebViewer != nil {
            more.append(UIAction(title: S.webViewer, image: UIImage(systemName: "globe")) { [weak self] _ in self?.onUseWebViewer?() })
        }
        moreItem.menu = UIMenu(children: more)

        let space = { UIBarButtonItem(systemItem: .flexibleSpace) }
        var items = [keyboardItem, space(), pasteItem, space(), copyItem, space(), trackpadItem, space(), rightClickItem, space()]
        for item in extraToolbarItems { items += [item, space()] }
        items.append(moreItem)
        bar.items = items
        bar.accessibilityIdentifier = "live-browser-vnc-bar"
        applyInput()
    }

    /// The input buttons follow `inputEnabled`; off, the keyboard and an
    /// armed right click go too.
    private func applyInput() {
        guard isViewLoaded else { return }
        for item in [keyboardItem, pasteItem, trackpadItem, rightClickItem] { item.isEnabled = inputEnabled }
        defer { viewOnlyKeepsTappable([keyboardItem, pasteItem, trackpadItem, rightClickItem]) } // addons: view only, they say how to take control
        guard !inputEnabled else { return }
        keyboardFollowsFocus = false
        if screen.isFirstResponder { screen.showsKeyboard = false }
        if screen.rightClickArmed {
            screen.rightClickArmed = false
            showRightClick(armed: false)
        }
        if screen.trackpad {
            screen.setTrackpad(false)
            trackpadItem.isSelected = false
        }
    }

    /// Right click arms the next tap: it right-clicks where it lands (as
    /// a trackpad, at the pointer), once. Tapped again, it is called off.
    private func toggleRightClick() {
        if viewOnlyBarButtonBlocked() { return } // addons: says how to take control
        let armed = !screen.rightClickArmed
        screen.rightClickArmed = armed
        showRightClick(armed: armed)
        say(armed ? Strings.LiveBrowser.Viewer.rightClickArmed : Strings.LiveBrowser.Viewer.rightClickCancelled)
    }

    private func showRightClick(armed: Bool) {
        rightClickItem.isSelected = armed
        rightClickItem.tintColor = armed ? .systemOrange : nil
        rightClickItem.image = UIImage(systemName: armed ? "cursorarrow.click.badge.clock" : "cursorarrow.click.2")
        rightClickItem.accessibilityValue = armed ? Strings.LiveBrowser.Viewer.rightClickOn : Strings.LiveBrowser.Viewer.rightClickOff
    }

    private func toggleKeyboard() {
        if viewOnlyBarButtonBlocked() { return } // addons: says how to take control
        keyboardFollowsFocus = false
        if screen.isFirstResponder {
            screen.showsKeyboard = false
        } else {
            showKeyboard()
        }
    }

    func showKeyboard() {
        screen.showsKeyboard = true
        screen.keyRow = keyRow
        screen.becomeFirstResponder()
    }

    // MARK: Typing without the Keyboard button

    // The first responder while the on-screen keyboard is down: a hardware
    // keyboard's keys come here and go to the browser as the screen sends
    // them. Not a text input, so no keyboard comes up for it.
    override var canBecomeFirstResponder: Bool { !stopped }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        claimKeys()
    }

    /// Takes the keys, unless the screen has them (its keyboard is up).
    private func claimKeys() {
        guard !stopped, !screen.isFirstResponder, !isFirstResponder, view.window != nil else { return }
        becomeFirstResponder()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = screen.hardwarePressesBegan(presses)
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = screen.hardwarePressesEnded(presses)
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        screen.hardwarePressesCancelled(presses)
        super.pressesCancelled(presses, with: event)
    }

    /// The screen let the keyboard go. Hidden here (the button, the key
    /// row's hide, the focus leaving a field), the keys come back to the
    /// controller; taken by another field, they stay there
    /// until the screen is tapped.
    private func keyboardWentDown() {
        guard !screen.showsKeyboard else { return }
        keyboardFollowsFocus = false
        // After the resign has finished.
        Task { [weak self] in self?.claimKeys() }
    }

    /// A tap clicked: the keys come back here, and the state is asked a
    /// moment later whether the click put the focus in a field (and again,
    /// a little later, for a page slow to move it).
    private func screenTapped() {
        if !inputEnabled { viewOnlyInputDropped() } // addons: says how to take control
        claimKeys()
        guard readFocus != nil else { return }
        focusCheck?.cancel()
        focusCheck = Task { [weak self] in
            for delay in [250, 700] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let read = self?.readFocus else { return }
                guard let editable = await read() else { return }
                guard !Task.isCancelled, let self else { return }
                self.pageFocus = editable
                self.follow(editable)
                if editable { return }
            }
        }
    }

    /// The state's `editable_focused` (nil when not held, or from a bridge
    /// without it): a change shows or hides the keyboard.
    func pageFocusChanged(_ editable: Bool?) {
        guard let editable else { pageFocus = nil; return }
        guard editable != pageFocus else { return }
        pageFocus = editable
        follow(editable)
    }

    /// The keyboard up for a field, down once the focus has left the field
    /// it came up for. Not with a hardware keyboard: it types already.
    private func follow(_ editable: Bool) {
        guard connected, !stopped, inputEnabled else { return }
        if editable {
            guard !screen.isFirstResponder, GCKeyboard.coalesced == nil else { return }
            showKeyboard()
            keyboardFollowsFocus = screen.isFirstResponder
        } else if keyboardFollowsFocus, screen.isFirstResponder {
            screen.showsKeyboard = false
        }
    }

    private func toggleTrackpad() {
        if viewOnlyBarButtonBlocked() { return } // addons: says how to take control
        screen.setTrackpad(!screen.trackpad)
        trackpadItem.isSelected = screen.trackpad
        say(screen.trackpad ? Strings.LiveBrowser.Viewer.trackpadOn : Strings.LiveBrowser.Viewer.touchOn)
    }

    /// This device's clipboard as the browser's, then Ctrl+V: a paste. Text
    /// the protocol can't carry (beyond Latin-1) is typed instead.
    func paste() {
        if onBeforePaste?(false) == true { return } // addons: device secret taint and remote clipboard blanking
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return say(Strings.LiveBrowser.Viewer.clipboardEmpty) }
        sendRemoteClipboard(text)
    }

    /// The bar's Paste, for a caller (the device secret flow): this
    /// device's clipboard pasted on the remote screen.
    func pasteFromPhone() { paste() }

    /// This device's clipboard typed key by key.
    func typeClipboard() {
        if onBeforePaste?(true) == true { return } // addons: device secret taint
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return say(Strings.LiveBrowser.Viewer.clipboardEmpty) }
        typeText(text)
    }

    // MARK: Text from the app (RemoteTextTarget)

    // These are the app's own, sent whether or not input is on: a person
    // asked for each (Paste, the key button). The text is never kept or
    // logged; it goes only into the RFB stream.

    /// `text` typed as key events: it never sits on the remote clipboard.
    func typeText(_ text: String) {
        client?.type(text)
    }

    /// `text` as the remote clipboard (ClientCutText), then pasted there
    /// (`commandKeysym` + V). Text the protocol can't carry (beyond
    /// Latin-1) is typed instead.
    func sendRemoteClipboard(_ text: String) {
        guard let client else { return }
        secretsWillSendClipboard(text) // addons: its echo is never taken as the browser's clipboard
        guard RFBMessage.latin1(text) != nil else { return client.type(text) }
        client.clipboard(text)
        // The server sets its selection as the cut text arrives; the paste
        // follows a moment later so it pastes what was just sent.
        let modifier = commandKeysym
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.client?.tap(VNCKeys.keysym(for: "v"), modifiers: [modifier])
        }
    }

    /// Blanks the remote clipboard (an empty ClientCutText).
    func clearRemoteClipboard() {
        secretsWillSendClipboard("") // addons: the blanking's echo is dropped too
        client?.clipboard("")
    }

    /// The browser's clipboard to this device's, only when asked.
    func copy() {
        guard let serverClipboard else { return }
        guard secretsAllowsCopy(serverClipboard) else { return } // addons: never copies text this app just sent
        UIPasteboard.general.string = serverClipboard
        say(Strings.LiveBrowser.Viewer.copied)
    }

    func say(_ text: String) {
        toastClear?.cancel()
        toast.text = "  \(text)  "
        toast.isHidden = false
        toastClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toast.isHidden = true
        }
    }

    private func show(status text: String?, busy: Bool) {
        status.text = text
        statusBox.isHidden = text == nil
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
        mirrorShow(status: text, busy: busy) // addons: the desktop mini player's status
    }

    // MARK: The connection

    func start() {
        guard session == nil, !stopped, !isSuspended else { return } // addons: not while suspended
        let generation = self.generation
        session = Task { [weak self] in await self?.runConnection(generation) }
    }

    /// Opens `target` instead, over `connect` (another display, or the same
    /// one with a new password): the connection now goes, the screen stays.
    func switchTarget(_ target: any VNCViewerTarget, connect: @escaping Connect) {
        guard !stopped else { return }
        self.target = target
        self.connect = connect
        restart()
    }

    /// The same target again, from nothing (after giving up).
    func restart() {
        guard !stopped else { return }
        generation += 1
        session?.cancel()
        session = nil
        connected = false
        desktopSize = nil
        if let client {
            self.client = nil
            Task { await client.close() }
        }
        guard isViewLoaded, !isSuspended else { return } // addons: suspended, `resume()` connects
        show(status: texts.connecting, busy: true)
        start()
    }

    /// The connection goes for now, not for good (the desktop mini player
    /// off screen): the last frame stays, the status says it is paused,
    /// and nothing reconnects until `resume()`.
    func suspend() {
        guard !stopped, !isSuspended else { return }
        isSuspended = true
        // Events from the dropped client, and its retry loop, stop here.
        generation += 1
        focusCheck?.cancel()
        focusCheck = nil
        screen.stopGlide()
        session?.cancel()
        session = nil
        connected = false
        if let client {
            self.client = nil
            Task { await client.close() }
        }
        show(status: Strings.Desktop.paused, busy: false)
    }

    /// Back from `suspend()`: the same target, connected again.
    func resume() {
        guard isSuspended, !stopped else { return }
        isSuspended = false
        restart()
    }

    /// The connection goes, for good: released, or the page left.
    func stop() {
        secretsViewerStopped() // addons: device secret clipboard hygiene
        stopped = true
        focusCheck?.cancel()
        focusCheck = nil
        if isFirstResponder { resignFirstResponder() }
        screen.stopGlide()
        session?.cancel()
        session = nil
        if let client {
            self.client = nil
            Task { await client.close() }
        }
    }

    private func runConnection(_ generation: Int) async {
        var failures = 0
        while !Task.isCancelled, !stopped, generation == self.generation {
            var reached = false
            do {
                let stream = try await connect()
                guard !Task.isCancelled, !stopped, generation == self.generation else { await stream.close(); return }
                let client = VNCClient(stream: stream, encodings: target.encodingProfile) // addons
                self.client = client
                let password = target.password
                try await withTaskCancellationHandler {
                    try await client.run(password: password) { [weak self] event in
                        if case .frame(let frame) = event {
                            // Made here, off the main thread; drawn there.
                            guard let image = VNCImage.make(frame) else { return }
                            await self?.draw(image, generation)
                            return
                        }
                        await self?.handle(event, generation)
                    }
                } onCancel: {
                    Task { await client.close() }
                }
            } catch {
                if Task.isCancelled || stopped || generation != self.generation { return }
                reached = connected
                connected = false
                client = nil
                if case RFBError.authenticationFailed = error {
                    if let onAuthenticationFailed {
                        session = nil
                        show(status: texts.wrongPassword, busy: false)
                        return onAuthenticationFailed()
                    }
                    return giveUp(texts.wrongPassword)
                }
                // The bridge won't have it: not held, gone, expired.
                if let refusal = error as? TunnelRefusal, [401, 403, 404, 410].contains(refusal.status) { return giveUp(texts.failed) }
                // The workspace's proxy refuses tunnels at all.
                if case BrowserError.tunnelsBlocked = error { return giveUp(texts.failed) }
                if let message = finalFailure?(error) { return giveUp(message) }
            }
            guard generation == self.generation else { return }
            failures = reached ? 1 : failures + 1
            if failures >= Self.attempts { return giveUp(texts.failed) }
            show(status: texts.reconnecting, busy: true)
            // 0.5, 1, 2, 4 seconds: inside the bridge's grace for a held
            // link whose socket closed.
            try? await Task.sleep(for: .milliseconds(500 << max(0, failures - 1)))
        }
    }

    private func draw(_ image: VNCImage, _ generation: Int) {
        guard generation == self.generation else { return }
        screen.show(image)
        mirrorFrame(image) // addons: the desktop mini player's picture
    }

    private func handle(_ event: VNCEvent, _ generation: Int) {
        guard generation == self.generation else { return }
        switch event {
        case .connected(let width, let height, let name):
            connected = true
            show(status: nil, busy: false)
            screen.desktop(width: width, height: height)
            desktopSize = CGSize(width: width, height: height)
            onConnected?(width, height, name)
        case .clipboard(let text):
            if secretsIgnoresServerClipboard(text) { return } // addons: our own cut text echoed back
            serverClipboard = text.isEmpty ? nil : text
            copyItem.isEnabled = serverClipboard != nil
        case .bell:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .frame:
            break
        }
    }

    private func giveUp(_ message: String) {
        session = nil
        show(status: message, busy: false)
        onGiveUp?()
    }
}

/// The keys a phone's keyboard lacks, over it: Esc, Tab, the modifiers
/// (held for the next key), the arrows and the page keys.
@MainActor
final class LiveBrowserVNCKeyRow: UIInputView {
    private weak var screen: LiveBrowserVNCView?
    private var modifierButtons: [(UIButton, UInt32)] = []

    init(screen: LiveBrowserVNCView, command: UInt32 = VNCKeys.control) {
        self.screen = screen
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        accessibilityIdentifier = "live-browser-vnc-keys"
        typealias S = Strings.LiveBrowser.Viewer
        let keys: [UIButton] = [
            key(S.escape, label: S.escape, VNCKeys.escape),
            key(S.tab, label: S.tab, VNCKeys.tab),
            modifier(S.control, label: S.control, VNCKeys.control),
            modifier(S.alt, label: S.alt, VNCKeys.alt),
            // ⌘ is Ctrl for the remote browser, which runs on Linux; a
            // Mac's desktop gets Super, its ⌘.
            modifier(S.command, label: S.command, command),
            key(symbol: "arrow.left", label: S.left, VNCKeys.left),
            key(symbol: "arrow.up", label: S.up, VNCKeys.up),
            key(symbol: "arrow.down", label: S.down, VNCKeys.down),
            key(symbol: "arrow.right", label: S.right, VNCKeys.right),
            key(S.home, label: S.home, VNCKeys.home),
            key(S.end, label: S.end, VNCKeys.end),
            key(S.pageUp, label: S.pageUp, VNCKeys.pageUp),
            key(S.pageDown, label: S.pageDown, VNCKeys.pageDown),
            key(S.delete, label: S.delete, VNCKeys.delete),
        ]
        let row = UIStackView(arrangedSubviews: keys)
        row.axis = .horizontal
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        let hide = UIButton(type: .system)
        hide.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        hide.accessibilityLabel = S.hideKeyboard
        hide.accessibilityIdentifier = "live-browser-vnc-hide-keyboard"
        hide.translatesAutoresizingMaskIntoConstraints = false
        hide.addAction(UIAction { [weak self] _ in self?.screen?.showsKeyboard = false }, for: .touchUpInside)
        addSubview(scroll)
        addSubview(hide)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -6),
            hide.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            hide.centerYAnchor.constraint(equalTo: centerYAnchor),
            hide.widthAnchor.constraint(equalToConstant: 44),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -6),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -12),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func makeButton(title: String?, symbol: String?, label: String) -> UIButton {
        var configuration = UIButton.Configuration.gray()
        configuration.title = title
        configuration.image = symbol.flatMap { UIImage(systemName: $0) }
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        return button
    }

    private func key(_ title: String? = nil, symbol: String? = nil, label: String, _ keysym: UInt32) -> UIButton {
        let made = makeButton(title: title, symbol: symbol, label: label)
        made.addAction(UIAction { [weak self] _ in self?.screen?.press(keysym) }, for: .touchUpInside)
        return made
    }

    private func modifier(_ title: String, label: String, _ keysym: UInt32) -> UIButton {
        let made = makeButton(title: title, symbol: nil, label: label)
        made.changesSelectionAsPrimaryAction = false
        made.addAction(UIAction { [weak self] _ in self?.screen?.arm(keysym) }, for: .touchUpInside)
        modifierButtons.append((made, keysym))
        return made
    }

    /// The modifiers armed show selected (⌘ and Ctrl together when they're one).
    func update() {
        let armed = screen?.armed ?? []
        for (button, keysym) in modifierButtons {
            var configuration = button.configuration ?? .gray()
            let on = armed.contains(keysym)
            configuration.baseBackgroundColor = on ? .liveBrowserFill : nil
            configuration.baseForegroundColor = on ? .liveBrowserOnFill : nil
            button.configuration = configuration
        }
    }
}

extension LiveBrowserVNCController: RemoteTextTarget {}
#endif
