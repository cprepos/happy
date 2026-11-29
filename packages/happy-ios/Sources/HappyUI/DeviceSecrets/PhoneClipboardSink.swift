#if canImport(UIKit)
import Foundation
import HappyCore
import UIKit
import UniformTypeIdentifiers

// Ours (addons): device secret handoff, the default sink.
//
// Isolation rules: see `SecretDeliverySink.swift`. In short, the value stays
// in this app and the phone's own clipboard, nothing here logs, and no copy
// outlives `deliver`. `.localOnly` keeps it off Universal Clipboard, so it
// never reaches the Macs; it expires on its own after `lifetime`.

/// Puts one field on the phone's clipboard, local only, for a minute. The
/// user pastes it with the viewer's own Paste. The viewer calls
/// `clearIfStillOurs()` when it closes, which blanks the clipboard unless
/// something else has written to it since.
@MainActor
public final class PhoneClipboardSink: SecretSink {
    /// One sink for the app, so the viewer that closes clears what any
    /// flow put there.
    public static let shared = PhoneClipboardSink()

    /// How long iOS keeps the value before removing it by itself.
    public static let lifetime: TimeInterval = 60

    private let pasteboard: UIPasteboard
    /// The pasteboard's `changeCount` right after our write: the token that
    /// says the clipboard still holds our value. Never the value itself.
    private var ownChangeCount: Int?

    public init(pasteboard: UIPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    /// Whether the clipboard may still hold a value this sink put there.
    public var holdsValue: Bool {
        guard let ownChangeCount else { return false }
        return pasteboard.changeCount == ownChangeCount
    }

    public func deliver(_ c: Credential, field: CredentialField) async throws {
        let pasteboard = pasteboard
        try c.deliverString(field) { value in
            pasteboard.setItems(
                [[UTType.utf8PlainText.identifier: value]],
                options: Self.writeOptions(now: Date())
            )
        }
        ownChangeCount = pasteboard.changeCount
    }

    /// The write's options: this phone only, gone `lifetime` after `now`.
    static func writeOptions(now: Date) -> [UIPasteboard.OptionsKey: Any] {
        [.localOnly: true, .expirationDate: now.addingTimeInterval(lifetime)]
    }

    /// Blanks the clipboard if it hasn't changed since our write; leaves
    /// anything the user copied afterwards alone.
    public func clearIfStillOurs() {
        defer { ownChangeCount = nil }
        guard holdsValue else { return }
        pasteboard.setItems([], options: [:])
    }
}
#endif
