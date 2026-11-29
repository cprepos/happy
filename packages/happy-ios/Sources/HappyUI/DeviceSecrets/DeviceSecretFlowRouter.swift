#if canImport(UIKit)
import Foundation
import HappyCore
import HappyStore
import UIKit

// Ours (addons): where an agent's `device-secret-request` goes once the user
// taps its card (`DeviceSecretRequestRouter.handler`).
//
// Isolation: the request holds no value, and nothing is answered: no
// "filled", no "cancelled". A browser request is honoured only for the
// chat's own live browser; a screen request only for the chat's own machine
// (`AgentDesktopScope`), whose desktop viewer it opens, one per machine
// (`DesktopViewerRegistry`). The hint is the agent's words, shown as such
// by the sheet.

/// A screen that knows its account, so a screen request can open a
/// machine's desktop from it.
@MainActor
protocol DeviceSecretFlowHosting: AnyObject {
    var deviceSecretAccount: AccountSession { get }
    var deviceSecretContext: AppContext { get }
}

extension LegacyChatViewController: DeviceSecretFlowHosting {
    var deviceSecretAccount: AccountSession { account }
    var deviceSecretContext: AppContext { context }
}

extension MachineViewController: DeviceSecretFlowHosting {
    var deviceSecretAccount: AccountSession { session }
    var deviceSecretContext: AppContext { context }
}

extension DeviceSecretFlow {
    /// Sets `DeviceSecretRequestRouter.handler`. Called as each chat's
    /// live browser dock is made (`LiveBrowserDock.init`), so it is set
    /// before any chat can show a request card. Setting it again is a no-op.
    static func installRouter() {
        DeviceSecretRequestRouter.handler = { request, controller in
            DeviceSecretFlow.route(request, from: controller)
        }
    }

    static func route(_ request: DeviceSecretRequest, from controller: UIViewController) {
        switch request.target {
        case .browser(let linkId):
            routeBrowser(linkId: linkId, hint: request.hint, from: controller)
        case .screen(let machineId, let screenId):
            routeScreen(machineId: machineId, screenId: screenId, hint: request.hint, from: controller)
        }
    }

    // MARK: Browser

    private static func routeBrowser(linkId: String, hint: DeviceSecretHint, from controller: UIViewController) {
        typealias T = DeviceSecretFlowText
        // Only this chat's own browser: never one the agent names otherwise.
        guard let dock = find((any LiveBrowserDockHosting).self, from: controller)?.liveBrowserDock,
              let link = dock.link, link.id == linkId else {
            Task { await tell(T.wrongBrowserTitle, T.wrongBrowser, on: controller) }
            return
        }
        let taint = dock.secretTaint()
        let viewer = dock.noVNCPage?.viewer.flatMap { $0.stopped ? nil : $0 }
        let hint = browserHint(hint, pageURL: dock.secretPageURL)
        Task {
            await run(hint: hint, origin: .agent, target: viewer, browserTaint: taint, presenter: (viewer as UIViewController?) ?? controller)
            // Copied with no viewer open: the browser shows, so the user can
            // take control and paste (which taints it first).
            if viewer == nil, PhoneClipboardSink.shared.holdsValue, dock.link?.id == linkId { dock.openPlayer() }
        }
    }

    /// The site matched is the page the login goes into, not the one the
    /// agent named; its label stays, shown as the agent's words. No page
    /// known: the agent's hint as it is.
    static func browserHint(_ hint: DeviceSecretHint, pageURL: String?) -> DeviceSecretHint {
        var hint = hint
        if let page = LiveBrowserDock.secretHint(pageURL: pageURL).host { hint.host = page }
        return hint
    }

    // MARK: Screen

    /// A screen request waiting for its desktop viewer to open, briefly:
    /// the machine's id, the chat it came from and the agent's hint, never
    /// a value.
    private struct PendingDesktop {
        var machineId: String
        var owner: String
        var hint: DeviceSecretHint
        var until: ContinuousClock.Instant
    }

    private static var pendingDesktop: PendingDesktop?
    /// How long an opening desktop (its VNC password asked for first) may
    /// take before the request is dropped.
    private static let desktopWait: Duration = .seconds(90)

    private static func routeScreen(machineId named: String, screenId: String, hint: DeviceSecretHint, from controller: UIViewController) {
        typealias T = DeviceSecretFlowText
        // Only this chat's own machine: never one the agent names otherwise.
        guard let machineId = AgentDesktopScope.machineId(named: named, from: controller) else { return }
        let owner = DesktopViewerRegistry.owner(of: controller)
        // This chat's viewer of it already open: the flow runs there.
        if let open = DesktopViewerRegistry.shared.live(machineId: machineId), open.owner == owner {
            let viewer = open.viewer
            DesktopViewerRegistry.shared.bringForward(viewer, from: controller)
            Task { await viewer.runSecretFlow(hint: hint, origin: .agent, source: nil) }
            return
        }
        guard let hosting = find((any DeviceSecretFlowHosting).self, from: controller) else {
            Task { await tell(T.noDesktopTitle, T.noDesktopHere, on: controller) }
            return
        }
        let account = hosting.deviceSecretAccount, context = hosting.deviceSecretContext
        guard let machine = try? account.store.machine(id: machineId) else {
            Task { await tell(T.noDesktopTitle, T.unknownMachine, on: controller) }
            return
        }
        pendingDesktop = PendingDesktop(machineId: machineId, owner: owner, hint: hint, until: ContinuousClock.now + desktopWait)
        Task {
            guard let top = await settledTop(from: controller) else { return }
            // Open in another chat: `openDesktop` offers to move it here.
            top.openDesktop(machine: machine, session: account, context: context, screenId: screenId, owner: owner)
        }
    }

    /// The waiting request for `machineId`'s desktop, once, for a viewer
    /// the same chat opened: called as its viewer is made.
    static func takePendingDesktop(machineId: String, owner: String?) -> DeviceSecretHint? {
        guard let pending = pendingDesktop else { return nil }
        guard pending.until > ContinuousClock.now else {
            pendingDesktop = nil
            return nil
        }
        guard pending.machineId == machineId, pending.owner == owner else { return nil }
        pendingDesktop = nil
        return pending.hint
    }

    // MARK: Finding the screen

    /// `controller` or the first thing up its responder chain, then up
    /// what presents it, that is a `Wanted`.
    static func find<Wanted>(_ type: Wanted.Type, from controller: UIViewController) -> Wanted? {
        var base: UIViewController? = controller
        while let current = base {
            var responder: UIResponder? = current
            while let each = responder {
                if let wanted = each as? Wanted { return wanted }
                responder = each.next
            }
            base = current.presentingViewController
        }
        return nil
    }
}
#endif
