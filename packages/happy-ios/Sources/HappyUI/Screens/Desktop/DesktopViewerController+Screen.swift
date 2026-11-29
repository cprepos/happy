#if canImport(UIKit)
import HappyCore
import HappyStore
import UIKit

// Ours (addons): `openDesktop` on a display picked by id, for an agent's
// "Needs you" card (`ScreenRequestHuman.screenId`).

extension UIViewController {
    /// Opens `machine`'s desktop on the display `screenId` names, else its
    /// main display, exactly as `openDesktop(machine:session:context:)`
    /// does. A machine that shares no display says so. `owner` is the chat
    /// it opens for (`DesktopViewerRegistry`), else the one up from here.
    /// For a chat, the chat's desktop dock (`DesktopDock`) takes it: full
    /// screen, or with `mini`, straight to the mini player.
    func openDesktop(machine: MachineRecord, session: AccountSession, context: AppContext, screenId: String?, owner: String? = nil, mini: Bool = false) {
        let owner = owner ?? DesktopViewerRegistry.owner(of: self) // addons: one viewer per machine
        let reopen: @MainActor () -> Void = { [weak self] in self?.openDesktop(machine: machine, session: session, context: context, screenId: screenId, owner: owner, mini: mini) }
        if DesktopViewerRegistry.shared.gate(machineId: machine.id, owner: owner, from: self, reopen: reopen) { return } // addons
        let screens = MachineScreens.parse(machine.metadata)
        guard let screen = screens.first(where: { $0.id == screenId }) ?? MachineScreens.opening(screens) else {
            let alert = UIAlertController(title: Strings.Desktop.viewDesktop, message: AgentRequestWords.noScreens, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Desktop.ok, style: .default))
            present(alert, animated: true)
            return
        }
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
            if owner.hasPrefix("chat:"), let dock = DesktopDock.find(from: self) { // addons: the chat's mini player
                return dock.adopt(viewer, navigation: navigation, expanded: !mini)
            }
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
