#if canImport(UIKit)
import GameController
import HappyCore
import HappyStore
import UIKit

// Ours (addons): a machine's desktop in the native VNC viewer.
//
// The phone speaks RFB straight to the machine's VNC server, through a
// paired computer's workspace proxy (`ScreenTarget.connect`): neither the
// machine's daemon nor any agent is in the byte path, and nothing uses ssh.
// The VNC password lives only in the Keychain (`ScreenPasswordStore`) and in
// memory while connecting; it is never logged or shown.

/// A paired computer a display is tried through.
struct DesktopRoute: Sendable {
    let id: String
    let client: AgentClient
}

/// A machine's desktop, full screen: the live-browser viewer
/// (`LiveBrowserVNCController`) opened on one of its displays. It opens view
/// only (keys, taps and the input buttons say to Take control); Take control
/// sends taps and keys, and brings the keyboard up. With several displays a switcher
/// picks one: another endpoint reconnects, and displays that share one
/// framebuffer (a Mac shows all its displays in one) zoom to theirs.
@MainActor
final class DesktopViewerController: UIViewController {
    let machineId: String
    let machineName: String
    private let actions: MachineActions
    private let routes: [DesktopRoute]
    private let passwords: ScreenPasswordStore
    private var screens: [Screen]
    private(set) var current: Screen
    /// A password typed for this connection, kept once the server takes it.
    private var typedPassword: String?
    let viewer: LiveBrowserVNCController

    // Addons: the chat's desktop mini player (`DesktopDock`) docks this
    // viewer. Docked, Done minimizes to the mini instead of stopping, and
    // the ⋯ menu disconnects.
    /// Set by the dock: the viewer is docked, and Done calls this.
    var minimize: (() -> Void)? { didSet { if isViewLoaded { refreshChrome() } } }
    /// Docked, the ⋯ menu's Disconnect calls this.
    var onDisconnect: (() -> Void)? { didSet { if isViewLoaded { refreshChrome() } } }
    /// Called by the registry after it stopped this viewer (Move it here).
    var onClosed: (() -> Void)?
    /// The registry's `bringForward` calls this first when it is set.
    var onBringForward: (() -> Void)?
    /// Docked: the full screen went away (Minimize, or a swipe down).
    var onMinimized: (() -> Void)?
    var isDocked: Bool { minimize != nil }
    /// The current display's name.
    var displayName: String { current.name }
    /// A password prompt waiting for the viewer to be on screen (`wrong`).
    private var pendingPassword: Bool?

    private lazy var controlItem = UIBarButtonItem(title: Strings.Desktop.takeControl, image: nil, primaryAction: UIAction { [weak self] _ in self?.toggleControl() }, menu: nil)
    private lazy var displaysItem = UIBarButtonItem(title: nil, image: UIImage(systemName: "rectangle.on.rectangle"), primaryAction: nil, menu: nil)
    /// A Mac's server reads Super as ⌘.
    private let mac: Bool

    init(machineId: String, machineName: String, mac: Bool, screens: [Screen], screen: Screen, password: String, typed: Bool,
         routes: [DesktopRoute], actions: MachineActions, passwords: ScreenPasswordStore) {
        self.machineId = machineId
        self.mac = mac
        self.machineName = machineName
        self.screens = screens
        self.current = screen
        self.routes = routes
        self.actions = actions
        self.passwords = passwords
        self.typedPassword = typed ? password : nil
        let target = ScreenTarget(machineId: machineId, screen: screen, password: password)
        viewer = LiveBrowserVNCController(target: target, connect: Self.connector(target, routes: routes, machineId: machineId))
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The display tried through each route in turn; the first that opens
    /// is remembered for next time.
    nonisolated static func connector(_ target: ScreenTarget, routes: [DesktopRoute], machineId: String) -> LiveBrowserVNCController.Connect {
        {
            guard !routes.isEmpty else { throw BrowserError.outsideNetwork }
            var last: any Error = BrowserError.unavailable
            for route in routes {
                try Task.checkCancellation()
                do {
                    let client = route.client
                    let workspace = try await LiveBrowserFeed.within(.seconds(15)) { try await client.browserWorkspace() }
                    let stream = try await target.connect(client, workspaceID: workspace)
                    ScreenRoute.remember(route.id, machineId: machineId)
                    return stream
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    last = error
                }
            }
            throw last
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityIdentifier = "desktop-viewer"
        typealias S = Strings.Desktop

        viewer.texts = .init(connecting: S.connecting, reconnecting: S.reconnecting, failed: S.failed, wrongPassword: S.wrongPassword)
        viewer.inputEnabled = false
        // Keys, taps and the input buttons say how to take control.
        viewer.viewOnlyHint = S.takeControlHint
        viewer.commandKeysym = mac || current.auth == .ard ? VNCKeys.superKey : VNCKeys.control
        viewer.finalFailure = { error in
            switch error {
            case RFBError.noSupportedSecurity: return S.unsupportedSecurity
            case RFBError.unsupportedVersion, RFBError.refused: return S.failed
            case BrowserError.outsideNetwork, BrowserError.forbidden: return S.unreachable
            default: return nil
            }
        }
        viewer.onConnected = { [weak self] width, height, _ in self?.connected(width: width, height: height) }
        viewer.onAuthenticationFailed = { [weak self] in self?.passwordRefused() }

        addChild(viewer)
        viewer.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(viewer.view)
        NSLayoutConstraint.activate([
            viewer.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            viewer.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            viewer.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            viewer.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        viewer.didMove(toParent: self)
        installSecrets(machineId: machineId) // addons: device secret key button and paste guard

        controlItem.accessibilityIdentifier = "desktop-viewer-control"
        displaysItem.accessibilityLabel = S.displaySwitcher
        displaysItem.accessibilityIdentifier = "desktop-viewer-displays"
        refreshChrome()
        refreshScreens()
    }

    // MARK: Chrome

    private func refreshChrome() {
        typealias S = Strings.Desktop
        title = screens.count > 1 ? "\(machineName) · \(current.name)" : machineName
        navigationItem.leftBarButtonItem = closeItem()
        controlItem.title = viewer.inputEnabled ? S.viewOnly : S.takeControl
        controlItem.style = viewer.inputEnabled ? .plain : .done
        var items = [controlItem]
        if screens.count > 1 {
            displaysItem.menu = displaysMenu()
            items.append(displaysItem)
        }
        navigationItem.rightBarButtonItems = items

        var more: [UIMenuElement] = [
            UIAction(title: S.reconnect, image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.viewer.restart() },
        ]
        if current.auth == .vnc {
            more.append(UIAction(title: S.forgetPassword, image: UIImage(systemName: "key.slash"), attributes: .destructive) { [weak self] _ in
                self?.forgetPassword()
            })
        }
        var menus = [UIMenu(options: .displayInline, children: more)]
        if isDocked {
            menus.append(UIMenu(options: .displayInline, children: [
                UIAction(title: S.disconnect, image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { [weak self] _ in
                    self?.onDisconnect?()
                },
            ]))
        }
        viewer.extraMoreActions = menus
    }

    /// Done, or docked, Minimize (it goes to the mini player).
    private func closeItem() -> UIBarButtonItem {
        let action = UIAction { [weak self] _ in self?.close() }
        guard isDocked else { return UIBarButtonItem(systemItem: .done, primaryAction: action) }
        let item = UIBarButtonItem(title: nil, image: UIImage(systemName: "chevron.down"), primaryAction: action, menu: nil)
        item.accessibilityLabel = Strings.Desktop.minimize
        item.accessibilityIdentifier = "desktop-viewer-minimize"
        return item
    }

    private func displaysMenu() -> UIMenu {
        var children: [UIMenuElement] = screens.map { screen in
            UIAction(title: screen.name, state: screen.id == current.id ? .on : .off) { [weak self] _ in self?.choose(screen) }
        }
        if sharing(current).count > 1 {
            children.append(UIAction(title: Strings.Desktop.wholeDesktop, image: UIImage(systemName: "rectangle.expand.vertical")) { [weak self] _ in
                self?.viewer.screen.fit()
            })
        }
        return UIMenu(title: Strings.Desktop.displaySwitcher, children: children)
    }

    private func toggleControl() {
        viewer.inputEnabled.toggle()
        refreshChrome()
        UIAccessibility.post(notification: .announcement, argument: viewer.inputEnabled ? Strings.Desktop.controlOn : Strings.Desktop.controlOff)
        // A desktop doesn't say where its focus is, so the keyboard comes
        // up with control, ready to type (a hardware keyboard types already).
        if viewer.inputEnabled, GCKeyboard.coalesced == nil { viewer.showKeyboard() }
    }

    private func close() {
        if isDocked {
            minimize?()
            return
        }
        viewer.stop()
        dismiss(animated: true)
    }

    // MARK: Docked

    /// Gone to the mini player: view only, the keyboard down.
    func minimized() {
        viewer.inputEnabled = false
        viewer.screen.resignFirstResponder()
        view.endEditing(true)
        refreshChrome()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // It may have connected while it wasn't in a window.
        if sharing(current).count > 1 { showCurrentRegion() }
        if let wrong = pendingPassword {
            pendingPassword = nil
            askPassword(wrong: wrong)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isDocked, navigationController?.isBeingDismissed == true { onMinimized?() }
    }

    /// The current display's part of a shared framebuffer, in framebuffer
    /// pixels; nil for the whole frame.
    var shownRegion: CGRect? {
        guard let size = viewer.desktopSize else { return nil }
        return ScreenLayout.regions(sharing(current), framebuffer: size)?[current.id]
    }

    // MARK: Displays

    /// The displays on the same server as `screen` (one framebuffer).
    private func sharing(_ screen: Screen) -> [Screen] {
        screens.filter { $0.host.lowercased() == screen.host.lowercased() && $0.port == screen.port }
    }

    private func choose(_ screen: Screen) {
        guard screen.id != current.id else { return }
        let shared = sharing(current).contains { $0.id == screen.id }
        current = screen
        refreshChrome()
        if shared {
            showCurrentRegion()
            return
        }
        if screen.auth == .ard { return presentARD() }
        if screen.auth == .unauthenticated { return open(password: "", typed: false) }
        if let kept = passwords.password(machineId: machineId, screen: screen, among: screens) { return open(password: kept, typed: false) }
        askPassword(wrong: false)
    }

    /// The current display's part of a shared framebuffer, else the whole.
    private func showCurrentRegion() {
        guard let size = viewer.desktopSize,
              let region = ScreenLayout.regions(sharing(current), framebuffer: size)?[current.id] else { return viewer.screen.fit() }
        viewer.screen.show(region: region)
    }

    private func open(password: String, typed: Bool) {
        typedPassword = typed ? password : nil
        let target = ScreenTarget(machineId: machineId, screen: current, password: password)
        viewer.switchTarget(target, connect: Self.connector(target, routes: routes, machineId: machineId))
    }

    private func connected(width: Int, height: Int) {
        DesktopViewerRegistry.shared.connected(self, machineId: machineId) // addons: holds its machine again after a Reconnect
        if let typed = typedPassword, current.auth == .vnc {
            // Kept only once the server took it.
            try? passwords.save(typed, machineId: machineId, screenId: current.id)
        }
        typedPassword = nil
        if sharing(current).count > 1 { showCurrentRegion() }
    }

    /// A fresh list from the daemon, for the switcher; the metadata's stays
    /// when the daemon doesn't answer.
    private func refreshScreens() {
        let actions = actions, machineId = machineId
        Task { [weak self] in
            guard let fresh = try? await LiveBrowserFeed.within(.seconds(5), { try await actions.screenList(machineId: machineId) }),
                  !fresh.isEmpty, let self else { return }
            self.screens = fresh
            if let same = fresh.first(where: { $0.id == self.current.id }) { self.current = same }
            self.refreshChrome()
        }
    }

    // MARK: The password

    private func forgetPassword() {
        passwords.forget(machineId: machineId, screen: current, among: screens)
        UIAccessibility.post(notification: .announcement, argument: Strings.Desktop.forgotten)
    }

    private func passwordRefused() {
        passwords.forget(machineId: machineId, screen: current, among: screens)
        typedPassword = nil
        askPassword(wrong: true)
    }

    private func askPassword(wrong: Bool) {
        // Docked in the mini: full screen first, then the prompt.
        if isDocked, viewIfLoaded?.window == nil {
            pendingPassword = wrong
            onBringForward?()
            return
        }
        Self.askPassword(from: self, name: machineName, wrong: wrong) { [weak self] password in
            guard let self else { return }
            guard let password else { return }
            self.open(password: password, typed: true)
        }
    }

    private func presentARD() {
        Self.presentARD(from: self)
    }

    /// Asks for a display's VNC password once, in a secure field. Nil when
    /// cancelled. The value goes only to `completion`.
    static func askPassword(from presenter: UIViewController, name: String, wrong: Bool, completion: @escaping (String?) -> Void) {
        typealias S = Strings.Desktop
        let alert = UIAlertController(title: wrong ? S.passwordWrongTitle : S.passwordTitle, message: S.passwordMessage(name), preferredStyle: .alert)
        alert.addTextField { field in
            field.isSecureTextEntry = true
            field.placeholder = S.passwordPlaceholder
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.accessibilityIdentifier = "desktop-password"
        }
        alert.addAction(UIAlertAction(title: S.cancel, style: .cancel) { _ in completion(nil) })
        alert.addAction(UIAlertAction(title: S.connect, style: .default) { [weak alert] _ in
            let text = alert?.textFields?.first?.text ?? ""
            completion(text)
        })
        alert.view.accessibilityIdentifier = "desktop-password-prompt"
        presenter.present(alert, animated: true)
    }

    static func presentARD(from presenter: UIViewController) {
        let alert = UIAlertController(title: Strings.Desktop.ardTitle, message: Strings.Desktop.ardMessage, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Desktop.ok, style: .default))
        presenter.present(alert, animated: true)
    }
}

extension UIViewController {
    /// Opens `machine`'s desktop: its main display (`metadata.screens`),
    /// with the VNC password from the Keychain, asked for once when there
    /// is none. Through the paired computers `ScreenRoute` names, in order;
    /// with none, an alert says so and nothing opens.
    func openDesktop(machine: MachineRecord, session: AccountSession, context: AppContext) {
        let owner = DesktopViewerRegistry.owner(of: self) // addons: one viewer per machine
        let reopen: @MainActor () -> Void = { [weak self] in self?.openDesktop(machine: machine, session: session, context: context) }
        if DesktopViewerRegistry.shared.gate(machineId: machine.id, owner: owner, from: self, reopen: reopen) { return } // addons
        let screens = MachineScreens.parse(machine.metadata)
        guard let screen = MachineScreens.opening(screens) else { return }
        guard screen.auth != .ard else { return DesktopViewerController.presentARD(from: self) }
        let computers = Self.legacyLinkComputers(context.account)
        let ids = ScreenRoute.candidates(machine: machine, screen: screen, computers: computers,
                                         remembered: ScreenRoute.remembered(machineId: machine.id))
        let routes = ids.compactMap { id in Session.session(for: id, context: context).map { DesktopRoute(id: id, client: $0.client) } }
        guard !routes.isEmpty else {
            let alert = UIAlertController(title: Strings.Desktop.viewDesktop, message: Strings.Desktop.noComputer, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Desktop.ok, style: .default))
            present(alert, animated: true)
            return
        }
        let name = LegacyLinkRoute.displayName(machine: machine) ?? LegacyLinkRoute.host(session: nil, machine: machine) ?? Strings.Desktop.group
        // A Mac's server reads Super as ⌘ (happy-cli's `platform` is Node's).
        let mac = machine.metadata?["platform"]?.stringValue == "darwin"
        let passwords = ScreenPasswordStore(backend: SecurityKeychainBackend())
        let show: (String, Bool) -> Void = { [weak self] password, typed in
            // Another viewer may have opened while the password was asked.
            guard let self, !DesktopViewerRegistry.shared.gate(machineId: machine.id, owner: owner, from: self, reopen: reopen) else { return } // addons
            let viewer = DesktopViewerController(machineId: machine.id, machineName: name, mac: mac, screens: screens, screen: screen,
                                                 password: password, typed: typed, routes: routes,
                                                 actions: session.machineActions, passwords: passwords)
            DesktopViewerRegistry.shared.claim(viewer, machineId: machine.id, owner: owner) // addons
            let navigation = UINavigationController(rootViewController: viewer)
            navigation.modalPresentationStyle = .fullScreen
            self.present(navigation, animated: true)
        }
        if screen.auth == .unauthenticated { return show("", false) }
        if let kept = passwords.password(machineId: machine.id, screen: screen, among: screens) { return show(kept, false) }
        DesktopViewerController.askPassword(from: self, name: name, wrong: false) { password in
            guard let password else { return }
            show(password, true)
        }
    }
}
#endif
