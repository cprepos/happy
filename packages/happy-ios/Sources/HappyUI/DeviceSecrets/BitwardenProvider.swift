#if canImport(UIKit)
import Foundation
import HappyCore

// Ours (addons): device secret handoff, Bitwarden.

/// The user's Bitwarden app, through the system AutoFill sheet (Bitwarden
/// as the device's AutoFill provider, unlocked with Face ID there). The
/// user picks the item; nothing names one for them.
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
}
#endif
