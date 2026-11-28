#if canImport(UIKit)
import Foundation
import HappyCore
import UIKit

// Ours (addons): device secret handoff, the password manager choice.
//
// Isolation: nothing here holds a value. The registry only knows which
// provider apps exist and which one the user picked; the credential goes
// from the provider's sheet straight to the caller's sink.

/// A password manager app on this device, asked through the system AutoFill
/// sheet (`AutoFillCredentialSheet`). iOS gives other apps no API into
/// Bitwarden or 1Password; the QuickType "Passwords" key over a username or
/// password field is the system credential-provider path, with Face ID. The
/// app's URL scheme only says whether it is installed and opens it.
///
/// Conformers set `appScheme`; `isInstalled`, `openApp()` and
/// `requestCredential(hint:origin:presenter:)` come from the extension below.
@MainActor
public protocol AppPasswordManagerProvider: PasswordManagerProvider {
    /// The scheme the app registers, without `://` (e.g. `bitwarden`). It
    /// must be listed in `LSApplicationQueriesSchemes`, or `canOpenURL`
    /// always says no.
    var appScheme: String { get }
}

extension AppPasswordManagerProvider {
    private var appURL: URL? { URL(string: "\(appScheme)://") }

    public var isInstalled: Bool {
        guard let appURL else { return false }
        return UIApplication.shared.canOpenURL(appURL)
    }

    /// Opens the app itself: the fallback when the sheet can't be used, or
    /// the user wants to unlock or add the item there first. False when it
    /// isn't installed or iOS refused.
    @discardableResult
    public func openApp() async -> Bool {
        guard let appURL, isInstalled else { return false }
        return await UIApplication.shared.open(appURL)
    }

    /// Opens the AutoFill sheet whether or not `isInstalled` says the app is
    /// here: AutoFill offers every credential provider the user turned on,
    /// and `canOpenURL` can be wrong (a scheme the app no longer registers,
    /// a stale query list). "Not installed" is only a hint in Settings.
    public func requestCredential(hint: DeviceSecretHint, origin: DeviceSecretOrigin, presenter: any SecretPresenter) async throws -> Credential {
        guard let controller = presenter as? UIViewController else { throw PasswordManagerError.unavailable }
        return try await AutoFillCredentialSheet.present(on: controller, hint: hint, origin: origin, providerName: displayName)
    }
}

extension PasswordManagerProvider {
    /// Opens the provider's own app, for any provider that has one: callers
    /// hold `any PasswordManagerProvider` and never a concrete type.
    @discardableResult
    public func openAppIfAvailable() async -> Bool {
        guard let app = self as? any AppPasswordManagerProvider else { return false }
        return await app.openApp()
    }
}

/// The password managers this app can ask, and the user's default.
///
/// Callers go through `PasswordManagerProvider` only: list `providers`, take
/// `defaultProvider`, look one up by `provider(id:)`. A new manager is one
/// more `register(_:)`; nothing switches on concrete types.
@MainActor
public final class PasswordManagerRegistry {
    /// The app's registry: Bitwarden, then 1Password.
    public static let shared = PasswordManagerRegistry(
        providers: [BitwardenProvider(), OnePasswordProvider()],
        defaults: .standard
    )

    /// UserDefaults key holding the chosen default's `id`. Only the id: no
    /// value, no item name, nothing about a credential.
    public static let defaultProviderKey = "deviceSecrets.defaultPasswordManager"

    /// Posted (object: the registry) when the default or the list changes.
    public static let didChange = Notification.Name("PasswordManagerRegistry.didChange")

    /// Registered providers, in the order they were registered.
    public private(set) var providers: [any PasswordManagerProvider]
    private let defaults: UserDefaults

    /// `providers` must not be empty; the first is the last-resort default.
    public init(providers: [any PasswordManagerProvider], defaults: UserDefaults) {
        precondition(!providers.isEmpty, "PasswordManagerRegistry needs at least one provider")
        self.providers = []
        self.defaults = defaults
        for provider in providers { register(provider) }
    }

    /// Adds a provider at the end, or replaces the one with the same `id`
    /// in its place.
    public func register(_ provider: any PasswordManagerProvider) {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
        } else {
            providers.append(provider)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    public func provider(id: String) -> (any PasswordManagerProvider)? {
        providers.first { $0.id == id }
    }

    /// The `id` the user chose in Settings, if any (even one no longer
    /// registered).
    public var storedDefaultID: String? {
        defaults.string(forKey: Self.defaultProviderKey)
    }

    /// The stored choice when it is registered, else the first installed
    /// provider, else the first registered one (Bitwarden).
    public var defaultProvider: any PasswordManagerProvider {
        if let id = storedDefaultID, let chosen = provider(id: id) { return chosen }
        return providers.first { $0.isInstalled } ?? providers[0]
    }

    /// Stores `id` as the default. Ignored unless it is registered.
    public func setDefault(id: String) {
        guard provider(id: id) != nil else { return }
        defaults.set(id, forKey: Self.defaultProviderKey)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Forgets the choice, back to the first installed provider.
    public func clearDefault() {
        defaults.removeObject(forKey: Self.defaultProviderKey)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
#endif
