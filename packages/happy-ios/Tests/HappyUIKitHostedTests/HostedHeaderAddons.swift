#if canImport(UIKit)
import UIKit

// Addons: an iPhone's home leads with the drawer's ☰ ahead of the account
// switcher (`AgentHomeViewController.leadingItems`), so the switcher is no
// longer `leftBarButtonItem`. Tests find it by its id among the left items.
extension UINavigationItem {
    /// The account switcher's bar item, wherever it sits on the left.
    var accountSwitcherItem: UIBarButtonItem? {
        leftBarButtonItems?.first { $0.customView?.accessibilityIdentifier == "account-switcher" }
    }

    /// The left items' ids, a custom view's own where it has one.
    var leftIdentifiers: [String?]? {
        leftBarButtonItems?.map { $0.customView?.accessibilityIdentifier ?? $0.accessibilityIdentifier }
    }

    /// What an iPhone's home leads with, and any other idiom's.
    static var homeLeftIdentifiers: [String?] {
        UIDevice.current.userInterfaceIdiom == .phone ? ["drawer-menu", "account-switcher"] : ["account-switcher"]
    }
}
#endif
