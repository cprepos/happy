#if canImport(UIKit)
import CryptoKit
import Foundation
import HappyCore
import ObjectiveC
import UIKit

// Ours (addons): the device secret flow's hooks in the native viewer, kept
// out of LiveBrowserVNCController.swift so upstream merges don't conflict
// there. The controller only calls in, from Paste, Type clipboard and stop.
//
// Isolation: nothing here holds a value. The hooks see only that a paste
// was asked for; the text is read from the phone clipboard by whoever
// sends it, at the moment it is sent. The echo guard keeps a keyed hash
// (HMAC-SHA256, a random key per viewer) of what was sent, for
// `echoWindow`, never the text, and forgets it all on stop.

extension LiveBrowserVNCController {
    private static var beforePasteKey: UInt8 = 0

    /// Asked before Paste (`typed` false) or Type clipboard (`typed` true)
    /// sends the phone clipboard. True: the hook took the paste over (the
    /// device secret flow taints the browser first, then sends it itself),
    /// and the controller sends nothing. Set by the viewer's host.
    var onBeforePaste: ((_ typed: Bool) -> Bool)? {
        get { objc_getAssociatedObject(self, &Self.beforePasteKey) as? (Bool) -> Bool }
        set { objc_setAssociatedObject(self, &Self.beforePasteKey, newValue, .OBJC_ASSOCIATION_COPY_NONATOMIC) }
    }

    /// The viewer goes for good: a device secret on the phone clipboard
    /// goes too (unless something else was copied since), and the remote
    /// clipboard is blanked now if a blanking is still due. Called first in
    /// `stop()`, while the connection can still send the empty cut text.
    func secretsViewerStopped() {
        // The echo guard's hashes go too, after the last blanking is sent.
        defer { objc_setAssociatedObject(self, &Self.echoGuardKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
        guard !stopped else { return }
        PhoneClipboardSink.shared.clearIfStillOurs()
        DeviceSecretFlow.viewerClosing(self)
    }

    // MARK: The remote clipboard's echo

    private static var echoGuardKey: UInt8 = 0
    /// How long text this app sent is not taken back from the server.
    static let echoWindow: Duration = .seconds(10)

    /// What this viewer sent as its remote clipboard lately, as keyed
    /// hashes only. A VNC server may echo a ClientCutText back as its own
    /// ServerCutText; without this the device secret just pasted (or the
    /// empty blanking) would become `serverClipboard`, and Copy would put
    /// it on the phone's clipboard with no expiry.
    @MainActor
    private final class ClipboardEchoGuard {
        private let key = SymmetricKey(size: .bits256)
        private var sent: [(digest: Data, until: ContinuousClock.Instant)] = []

        func note(_ text: String) {
            prune()
            sent.append((digest(text), ContinuousClock.now + LiveBrowserVNCController.echoWindow))
        }

        func matches(_ text: String) -> Bool {
            prune()
            guard !sent.isEmpty else { return false }
            let digest = digest(text)
            return sent.contains { $0.digest == digest }
        }

        private func prune() {
            let now = ContinuousClock.now
            sent.removeAll { $0.until <= now }
        }

        private func digest(_ text: String) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key))
        }
    }

    private var echoGuard: ClipboardEchoGuard {
        if let kept = objc_getAssociatedObject(self, &Self.echoGuardKey) as? ClipboardEchoGuard { return kept }
        let made = ClipboardEchoGuard()
        objc_setAssociatedObject(self, &Self.echoGuardKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    /// Called as `sendRemoteClipboard` and `clearRemoteClipboard` send cut
    /// text (the device secret sinks, the guarded Paste, a plain Paste):
    /// its echo is dropped for `echoWindow`.
    func secretsWillSendClipboard(_ text: String) {
        guard !stopped else { return }
        echoGuard.note(text)
    }

    /// Server cut text that is only our own coming back (a value or the
    /// blanking we sent, within `echoWindow`): not the browser's clipboard.
    func secretsIgnoresServerClipboard(_ text: String) -> Bool {
        guard let kept = objc_getAssociatedObject(self, &Self.echoGuardKey) as? ClipboardEchoGuard else { return false }
        return kept.matches(text)
    }

    /// Copy never puts text on the phone that this viewer just sent (a
    /// second check, should an echo have got past the first).
    func secretsAllowsCopy(_ text: String) -> Bool {
        !secretsIgnoresServerClipboard(text)
    }
}
#endif
