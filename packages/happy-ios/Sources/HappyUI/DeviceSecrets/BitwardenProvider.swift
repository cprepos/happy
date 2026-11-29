#if canImport(UIKit)
import Foundation
import HappyCore
import UIKit

// Ours (addons): device secret handoff, Bitwarden.

/// The user's Bitwarden app. With a site to match (`DeviceSecretHint.host`:
/// the live browser's page, or `vnc://<machine>` for a desktop) and the
/// find-login action extension on this device, Bitwarden lists the logins
/// for that site itself (`BitwardenFindLogin`); otherwise the system
/// AutoFill sheet (Bitwarden as the device's AutoFill provider, unlocked
/// with Face ID there). Either way the user picks the item; nothing names
/// one for them.
///
/// `bitwarden://` is the scheme the Bitwarden Password Manager app registers
/// (its SSO and deep-link callbacks use it); it only tells whether the app
/// is installed and opens it.
@MainActor
public final class BitwardenProvider: AppPasswordManagerProvider {
    public let id = "bitwarden"
    public let displayName = "Bitwarden"
    public let appScheme = "bitwarden"

    public init() {}

    public func requestCredential(hint: DeviceSecretHint, origin: DeviceSecretOrigin, presenter: any SecretPresenter) async throws -> Credential {
        guard let controller = presenter as? UIViewController else { throw PasswordManagerError.unavailable }
        if let site = DeviceSecretSite(hint.host), BitwardenFindLogin.isAvailable {
            return try await BitwardenFindLogin.request(for: site, on: controller)
        }
        return try await AutoFillCredentialSheet.present(on: controller, hint: hint, origin: origin, providerName: displayName)
    }
}
#endif
