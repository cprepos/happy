import Foundation
import HappyCore

// Ours (addons): device secret handoff, what the secret sinks share.
//
// Isolation rules (every file in this folder):
// - A device secret lives only in this app. No sink sends one to the agent,
//   the CLI, the server, the bridge or an MCP, nor to a session message.
// - No logging of any kind in these files: no print, Logger, os_log, dump,
//   analytics event or crash breadcrumb, not even of a length.
// - A field is read only inside `Credential.withBytes`, turned into a String
//   only for the moment of delivery, and no copy is kept once it returns.
//   (Swift can't zero a String's storage; keeping its life to the one call
//   is the most it allows.)
// - Nothing is written to disk or the Keychain.

/// Why a sink could not deliver. Carries no part of the value.
public enum SecretSinkError: Error, Equatable, Sendable {
    /// The credential doesn't hold that field, or it was already wiped.
    case fieldMissing
    /// The viewer the sink was made for has closed.
    case targetGone
}

extension Credential {
    /// The field as a String for the length of `body` only. Throws
    /// `SecretSinkError.fieldMissing` when the field isn't held.
    func deliverString<R>(_ field: CredentialField, _ body: (String) throws -> R) throws -> R {
        let result: R? = try withBytes(field) { bytes in
            try body(String(decoding: bytes, as: UTF8.self))
        }
        guard let result else { throw SecretSinkError.fieldMissing }
        return result
    }
}
