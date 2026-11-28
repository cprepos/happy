#if canImport(UIKit)
import HappyCore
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

    /// The flow, into this viewer's display.
    func runSecretFlow(hint: DeviceSecretHint, origin: DeviceSecretOrigin, source: UIBarButtonItem?) async {
        guard !viewer.stopped else { return }
        await DeviceSecretFlow.run(hint: hint, origin: origin, target: viewer, browserTaint: nil, presenter: self, source: source)
    }
}
#endif
