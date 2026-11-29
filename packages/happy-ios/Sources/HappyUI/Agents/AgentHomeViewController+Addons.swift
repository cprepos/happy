#if canImport(UIKit)
import UIKit

// Our Command-R on a computer's home, kept out of
// AgentHomeViewController.swift so upstream merges do not conflict there.
// The status tapped while not online runs the same refresh
// (`AccountSwitcher.onRefresh`).
extension AgentHomeViewController {
    @objc func refreshFromKeyboard() { v2.refresh() }
}

// The iPhone's header, kept out of AgentHomeViewController.swift. Upstream
// gave the account's face the drawer's tap there, so on a computer's home
// the face no longer opened the accounts' menu as it does on a Happy home:
// switching to another computer, or back, went through the drawer or
// Settings. The face opens the menu on every home; the drawer opens from a
// ☰ ahead of it, as on a place's root (`PhoneDrawer.menuItem`), and from a
// swipe in from the edge.
extension AgentHomeViewController {
    /// Where home keeps its ☰.
    private static var drawerItemKey: UInt8 = 0

    /// The bar's leading items: the switcher, after the drawer's ☰ where
    /// there is a drawer.
    func leadingItems(_ switcher: AccountSwitcher, drawer: Bool) -> [UIBarButtonItem] {
        drawer ? [drawerItem, switcher.barItem] : [switcher.barItem]
    }

    /// The drawer's ☰. The drawer is attached as home appears, after its
    /// bar is set, so the item looks it up on the tap.
    private var drawerItem: UIBarButtonItem {
        if let item = objc_getAssociatedObject(self, &Self.drawerItemKey) as? UIBarButtonItem { return item }
        let item = UIBarButtonItem(image: UIImage(systemName: "line.3.horizontal"), primaryAction: UIAction { [weak self] _ in
            guard let navigation = self?.navigationController else { return }
            PhoneDrawer.of(navigation)?.open()
        })
        item.accessibilityLabel = Strings.Drawer.open
        item.accessibilityIdentifier = "drawer-menu"
        item.sharesBackground = false
        objc_setAssociatedObject(self, &Self.drawerItemKey, item, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return item
    }
}
#endif
