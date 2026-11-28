import Foundation

/// Where a provider shows its credential sheet. Core stays free of UIKit:
/// HappyUI makes its view controllers conform, and its providers present
/// their sheet from the one they are handed.
@MainActor
public protocol SecretPresenter: AnyObject {}

/// The user's own password manager app on this device (Bitwarden, later
/// 1Password), asked to approve one credential. The user picks the item
/// there; the agent never names one. Implementations live in HappyUI
/// (`HappyUI/DeviceSecrets/`).
@MainActor
public protocol PasswordManagerProvider: AnyObject {
    /// Stable, for the Settings choice, e.g. `bitwarden`.
    var id: String { get }
    var displayName: String { get }
    var isInstalled: Bool { get }
    /// Shows the sheet from `presenter` and returns what the user approved.
    /// Throws `PasswordManagerError.cancelled` when they back out. `origin`
    /// says who asked: only an agent's request is labelled as one.
    func requestCredential(hint: DeviceSecretHint, origin: DeviceSecretOrigin, presenter: any SecretPresenter) async throws -> Credential
}

/// Who started a device secret flow: an agent's request card, or the user
/// (a viewer's key button). Holds no value.
public enum DeviceSecretOrigin: Sendable, Equatable {
    case agent
    case user
}

public enum PasswordManagerError: Error, Equatable, Sendable {
    case cancelled
    case notInstalled
    case unavailable
}
