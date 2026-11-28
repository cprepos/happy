import Foundation
import HappyCore

// Ours (addons): device secret handoff, typing into the viewer.
//
// Isolation rules: see `SecretDeliverySink.swift`. In short, the value stays
// in this app and the RFB stream to the VNC server, nothing here logs, and
// no copy outlives `deliver`. Typed as key events, it never sits in the
// remote clipboard.

/// Types one field into the open viewer as key events. Behind its own
/// button: the user puts the remote cursor in the field first.
@MainActor
public final class TypeIntoViewerSink: SecretSink {
    /// Weak: the sink never keeps a closed viewer alive.
    private weak var target: (any RemoteTextTarget)?

    public init(target: any RemoteTextTarget) {
        self.target = target
    }

    public func deliver(_ c: Credential, field: CredentialField) async throws {
        guard let target else { throw SecretSinkError.targetGone }
        try c.deliverString(field) { value in
            target.typeText(value)
        }
    }
}
