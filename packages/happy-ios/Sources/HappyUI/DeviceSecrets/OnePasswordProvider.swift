#if canImport(UIKit)
import Foundation
import HappyCore

// Ours (addons): device secret handoff, 1Password.

/// The user's 1Password app, through the system AutoFill sheet (1Password
/// as the device's AutoFill provider). The user picks the item; nothing
/// names one for them.
///
/// `onepassword://` is the scheme 1Password for iOS has long registered;
/// it only tells whether the app is installed and opens it.
@MainActor
public final class OnePasswordProvider: AppPasswordManagerProvider {
    public let id = "onepassword"
    public let displayName = "1Password"
    public let appScheme = "onepassword"

    public init() {}
}
#endif
