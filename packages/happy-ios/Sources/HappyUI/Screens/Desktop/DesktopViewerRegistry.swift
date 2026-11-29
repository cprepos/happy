#if canImport(UIKit)
import HappyCore
import HappyStore
import ObjectiveC
import UIKit

// Ours (addons): who may open a machine's desktop, and from where.
//
// - `AgentDesktopScope`: an agent's desktop request (`screen-request-human`,
//   or a `device-secret-request` aimed at a screen) is honoured only for the
//   machine its chat's session runs on. The agent request card (I1) and the
//   device secret router (I2) both ask here, and nowhere else.
// - `DesktopViewerRegistry`: one desktop viewer (one RFB connection) per
//   machine in the whole app, and which chat or screen owns it. In memory
//   only; an entry whose viewer is stopped, gone or gave up counts as free,
//   so it never sticks.

/// A screen that can own a desktop viewer, and knows its own machine.
@MainActor
protocol DesktopViewerOwning: AnyObject {
    /// Stable for this chat or screen: the registry's owner.
    var desktopOwnerKey: String { get }
    /// The machine an agent request from here may name; nil when unknown.
    var desktopOwnMachineId: String? { get }
}

extension LegacyChatViewController: DesktopViewerOwning {
    var desktopOwnerKey: String { "chat:\(sessionId)" }
    var desktopOwnMachineId: String? { session.record.flatMap(LegacyBrowserRoute.machineId) }
}

extension MachineViewController: DesktopViewerOwning {
    var desktopOwnerKey: String { "machine-screen:\(machineId)" }
    var desktopOwnMachineId: String? { machineId }
}

// MARK: The agent's machine

@MainActor
enum AgentDesktopScope {
    enum Resolution: Equatable {
        /// The request may open this machine (the chat's own).
        case allowed(String)
        /// The chat's machine isn't known here.
        case noMachine
        /// The request names another machine than the chat's.
        case otherMachine
    }

    /// `named` (nil or empty: the session's machine) against `own`.
    static func resolve(named: String?, own: String?) -> Resolution {
        guard let own, !own.isEmpty else { return .noMachine }
        guard let named, !named.isEmpty else { return .allowed(own) }
        return named == own ? .allowed(own) : .otherMachine
    }

    /// The machine an agent request from `controller` may open, or nil after
    /// saying why not (and then nothing opens).
    static func machineId(named: String?, from controller: UIViewController) -> String? {
        let own = DeviceSecretFlow.find((any DesktopViewerOwning).self, from: controller)?.desktopOwnMachineId
        switch resolve(named: named, own: own) {
        case .allowed(let id):
            return id
        case .noMachine:
            Task { await DeviceSecretFlow.tell(Text.title, AgentRequestWords.noMachine, on: controller) }
        case .otherMachine:
            Task { await DeviceSecretFlow.tell(Text.title, Text.otherMachine, on: controller) }
        }
        return nil
    }

    enum Text {
        static let title = "Can’t open the desktop"
        static let otherMachine = "This request names a different computer than this chat’s."
    }
}

// MARK: One viewer per machine

@MainActor
final class DesktopViewerRegistry {
    static let shared = DesktopViewerRegistry()

    private struct Entry {
        weak var viewer: DesktopViewerController?
        let owner: String
    }

    private var entries: [String: Entry] = [:]
    private static var ownerKey: UInt8 = 0

    /// The owner for a viewer opened from `controller`: the chat or screen
    /// up its chain, else that controller alone.
    static func owner(of controller: UIViewController) -> String {
        DeviceSecretFlow.find((any DesktopViewerOwning).self, from: controller)?.desktopOwnerKey
            ?? "controller:\(ObjectIdentifier(controller))"
    }

    /// The viewer open on `machineId` and its owner, if it is still live.
    func live(machineId: String) -> (viewer: DesktopViewerController, owner: String)? {
        guard let entry = entries[machineId] else { return nil }
        guard let viewer = entry.viewer, !viewer.viewer.stopped else {
            entries[machineId] = nil
            return nil
        }
        return (viewer, entry.owner)
    }

    /// Asked before a viewer of `machineId` opens for `owner`. False: none
    /// is open, go ahead. True: handled here. The owner's own viewer comes
    /// forward; another's is offered to move, and `reopen` runs once it has
    /// closed.
    func gate(machineId: String, owner: String, from presenter: UIViewController, reopen: @escaping @MainActor () -> Void) -> Bool {
        guard let open = live(machineId: machineId) else { return false }
        if open.owner == owner {
            bringForward(open.viewer, from: presenter)
            return true
        }
        typealias T = Text
        let alert = UIAlertController(title: T.title, message: T.message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: T.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: T.moveHere, style: .default) { [weak self, weak viewer = open.viewer] _ in
            guard let self else { return }
            guard let viewer else { return reopen() }
            self.close(viewer, then: reopen)
        })
        Self.top(of: presenter).present(alert, animated: true)
        return true
    }

    /// `viewer` now holds `machineId` for `owner`. Its giving up frees it.
    func claim(_ viewer: DesktopViewerController, machineId: String, owner: String) {
        objc_setAssociatedObject(viewer, &Self.ownerKey, owner, .OBJC_ASSOCIATION_COPY_NONATOMIC)
        entries[machineId] = Entry(viewer: viewer, owner: owner)
        viewer.viewer.onGiveUp = { [weak self, weak viewer] in
            guard let self, let viewer else { return }
            self.release(viewer, machineId: machineId)
        }
    }

    /// `viewer` connected (again, maybe after giving up and Reconnect): it
    /// holds its machine again, unless another viewer took it meanwhile, in
    /// which case this one closes so there is never a second connection.
    func connected(_ viewer: DesktopViewerController, machineId: String) {
        if let open = live(machineId: machineId), open.viewer !== viewer {
            return close(viewer, then: {})
        }
        let owner = claimedOwner(of: viewer) ?? "controller:\(ObjectIdentifier(viewer))"
        entries[machineId] = Entry(viewer: viewer, owner: owner)
    }

    /// The chat or screen `viewer` was opened for, as `claim` was told.
    func claimedOwner(of viewer: DesktopViewerController) -> String? {
        objc_getAssociatedObject(viewer, &Self.ownerKey) as? String
    }

    /// Frees `machineId` if `viewer` holds it.
    func release(_ viewer: DesktopViewerController, machineId: String) {
        guard let entry = entries[machineId], entry.viewer == nil || entry.viewer === viewer else { return }
        entries[machineId] = nil
    }

    /// Stops `viewer` (its `stop()` does the clipboard hygiene), takes it
    /// off screen, then runs `then`.
    private func close(_ viewer: DesktopViewerController, then: @escaping @MainActor () -> Void) {
        let navigation = viewer.navigationController
        viewer.viewer.stop()
        for (id, entry) in entries where entry.viewer === viewer { entries[id] = nil }
        viewer.onClosed?() // a chat's mini player lets it go
        let shown: UIViewController = navigation ?? viewer
        guard let presenting = shown.presentingViewController else { return then() }
        presenting.dismiss(animated: true) { then() }
    }

    /// The owner's viewer, shown again if it isn't on screen.
    func bringForward(_ viewer: DesktopViewerController, from presenter: UIViewController) {
        if let forward = viewer.onBringForward { return forward() } // a chat's mini player opens it full screen
        let shown: UIViewController = viewer.navigationController ?? viewer
        guard shown.viewIfLoaded?.window == nil, shown.presentingViewController == nil else { return }
        Self.top(of: presenter).present(shown, animated: true)
    }

    private static func top(of base: UIViewController) -> UIViewController {
        var top = base
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    enum Text {
        static let title = "Desktop already open"
        static let message = "This computer’s desktop is open in another chat"
        static let moveHere = "Move it here"
        static let cancel = "Cancel"
    }
}
#endif
