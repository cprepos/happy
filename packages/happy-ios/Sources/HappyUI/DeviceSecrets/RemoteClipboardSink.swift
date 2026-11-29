import Foundation
import HappyCore

// Ours (addons): device secret handoff, through the remote clipboard.
//
// Isolation rules: see `SecretDeliverySink.swift`. In short, the value stays
// in this app and the RFB stream to the VNC server, nothing here logs, and
// no copy outlives `deliver`. The remote clipboard is blanked `clearAfter`
// later, so the value doesn't linger there.

/// Puts one field on the remote clipboard and pastes it (ClientCutText plus
/// Ctrl+V), then sends an empty clipboard 3 s later.
@MainActor
public final class RemoteClipboardSink: SecretSink {
    /// How long the value stays on the remote clipboard.
    public static let clearAfter: Duration = .seconds(3)

    /// Weak: the sink never keeps a closed viewer alive.
    private weak var target: (any RemoteTextTarget)?
    /// Bumped by each delivery, so an earlier delivery's clear doesn't
    /// blank a later value before its own 3 s are up.
    private var generation = 0
    /// Waits out `clearAfter`; tests pass a clock of their own.
    private let sleep: @Sendable (Duration) async throws -> Void

    public convenience init(target: any RemoteTextTarget) {
        self.init(target: target, sleep: { try await Task.sleep(for: $0) })
    }

    init(target: any RemoteTextTarget, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.target = target
        self.sleep = sleep
    }

    public func deliver(_ c: Credential, field: CredentialField) async throws {
        guard let target else { throw SecretSinkError.targetGone }
        try c.deliverString(field) { value in
            target.sendRemoteClipboard(value)
        }
        generation += 1
        let sent = generation
        let sleep = self.sleep
        // Unstructured, so the clear still happens if the caller's task
        // is cancelled, and even when this sink is let go before then; a
        // cancelled sleep clears at once.
        Task { @MainActor [weak self, weak target] in
            try? await sleep(Self.clearAfter)
            if let self, self.generation != sent { return }
            target?.clearRemoteClipboard()
        }
    }

    /// Blanks the remote clipboard now, e.g. when the viewer closes inside
    /// the 3 s.
    public func clearNow() {
        generation += 1
        target?.clearRemoteClipboard()
    }
}
