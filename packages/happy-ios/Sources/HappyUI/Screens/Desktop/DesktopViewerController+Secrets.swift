#if canImport(UIKit)
import HappyCore
import HappyStore
import ObjectiveC
import UIKit

// Ours (addons): the device secret flow in the desktop viewer. Kept out of
// DesktopViewerController.swift; it calls in once, from viewDidLoad.
//
// Isolation: nothing here holds a value; the flow (`DeviceSecretFlow`) and
// its sinks do, for the one delivery. The desktop's bytes go straight to
// its VNC server, so there is nothing to taint.

extension DesktopViewerController {
    private static var secretsMachineKey: UInt8 = 0

    /// The machine this viewer shows, as `installSecrets` was told.
    var secretsMachineId: String? {
        objc_getAssociatedObject(self, &Self.secretsMachineKey) as? String
    }

    /// The bar's key button and the Paste guard; then a screen request
    /// that opened this viewer runs, once it is on screen.
    func installSecrets(machineId: String) {
        objc_setAssociatedObject(self, &Self.secretsMachineKey, machineId, .OBJC_ASSOCIATION_COPY_NONATOMIC)
        viewer.onBeforePaste = DeviceSecretFlow.pasteGuard(for: viewer, taint: nil)
        viewer.extraToolbarItems += [DeviceSecretFlow.keyButton { [weak self] item in
            guard let self else { return }
            Task { await self.runSecretFlow(hint: DeviceSecretHint(), origin: .user, source: item) }
        }]
        let owner = DesktopViewerRegistry.shared.claimedOwner(of: self)
        guard let hint = DeviceSecretFlow.takePendingDesktop(machineId: machineId, owner: owner) else { return }
        Task { [weak self] in
            // Being presented now: the flow waits until it shows.
            guard let self, await DeviceSecretFlow.settledTop(from: self, timeout: .seconds(10)) != nil else { return }
            await self.runSecretFlow(hint: hint, origin: .agent, source: nil)
        }
    }

    /// The flow, into this viewer's display. The site is always this
    /// machine (`vnc://<hostname>`), never the host an agent named; its
    /// label stays, shown as the agent's words. Typing the password alone
    /// comes first: a desktop asks for its own password.
    func runSecretFlow(hint: DeviceSecretHint, origin: DeviceSecretOrigin, source: UIBarButtonItem?) async {
        guard !viewer.stopped else { return }
        let hint = Self.secretsHint(hint, hostname: secretsMachineHost())
        await DeviceSecretFlow.run(hint: hint, origin: origin, target: viewer, browserTaint: nil, presenter: self, source: source,
                                   passwordFirst: true)
    }

    /// `hint` with its host forced to `vnc://<hostname>` for the machine
    /// at `hostname`, the URI the user saves on that computer's login in
    /// their password manager; nil when the machine or its hostname isn't
    /// known here. The agent's host is never kept; its label is.
    static func secretsHint(_ hint: DeviceSecretHint, hostname: String?) -> DeviceSecretHint {
        var hint = hint
        hint.host = hostname.flatMap { secretsHostname($0) }.map { "vnc://\($0)" }
        return hint
    }

    /// This viewer's machine's host, as its record gives it.
    private func secretsMachineHost() -> String? {
        guard let machineId = secretsMachineId else { return nil }
        return LegacyLinkRoute.host(session: nil, machine: secretsMachineRecord(machineId))
    }

    /// The machine's record, from the account of a screen that presents
    /// this viewer (a chat or the machine's screen).
    private func secretsMachineRecord(_ machineId: String) -> MachineRecord? {
        var base = presentingViewController
        while let current = base {
            var queue: [UIViewController] = [current]
            while !queue.isEmpty {
                let each = queue.removeFirst()
                if each === self { continue }
                if let hosting = each as? any DeviceSecretFlowHosting,
                   let machine = try? hosting.deviceSecretAccount.store.machine(id: machineId) {
                    return machine
                }
                queue += each.children
            }
            base = current.presentingViewController
        }
        return nil
    }

    /// The bare hostname, lowercased, without `.local` or any domain
    /// (`Prep-Air.local` gives `prep-air`); nil for an IP address or
    /// anything that isn't a hostname.
    static func secretsHostname(_ host: String) -> String? {
        let lowered = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.contains(":"), lowered.contains(where: { $0.isLetter }) else { return nil }
        guard let label = lowered.split(separator: ".").first.map(String.init), !label.isEmpty,
              label.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" })
        else { return nil }
        return label
    }
}
#endif
