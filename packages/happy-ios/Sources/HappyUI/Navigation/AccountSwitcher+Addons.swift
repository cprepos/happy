#if canImport(UIKit)
import UIKit

/// Our addition to the account switcher, kept out of AccountSwitcher.swift
/// so upstream merges do not conflict there: while the link isn't live, a
/// tap on its status runs the screen's refresh. Without the phone's drawer
/// (`onTap` nil) the menu is then a long press away; with it, the same tap
/// still opens the drawer, as upstream's does, and the refresh runs too.
/// Online, a tap does what upstream's does.
extension AccountSwitcher {
    /// Where the switcher keeps the screen's refresh.
    private static var onRefreshKey: UInt8 = 0

    /// The screen's refresh, run by a tap while the link isn't live.
    var onRefresh: (() -> Void)? {
        get { objc_getAssociatedObject(self, &Self.onRefreshKey) as? () -> Void }
        set {
            objc_setAssociatedObject(self, &Self.onRefreshKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            updatePrimaryAction()
        }
    }

    /// The tap's own action: the refresh, while the link isn't live.
    /// Called once, from `init`.
    func addRefreshAction() {
        view.addAction(UIAction { [weak self] _ in
            guard let self, link != .online else { return }
            onRefresh?()
        }, for: .primaryActionTriggered)
    }

    /// Whether a tap opens the menu: never with the drawer's tap (upstream's
    /// `onTap` took the menu off), nor while a refresh is what a tap does.
    func updatePrimaryAction() {
        view.showsMenuAsPrimaryAction = onTap == nil && (link == .online || onRefresh == nil)
    }
}
#endif
