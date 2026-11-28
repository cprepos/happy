#if canImport(UIKit)
import UIKit

/// Our addition to the account switcher, kept out of AccountSwitcher.swift
/// so upstream merges do not conflict there: while the link isn't live, a
/// tap on its status also runs the screen's refresh. The tap itself still
/// does what upstream's does: it opens the accounts' menu, or, with the
/// phone's drawer (`onTap`), the drawer. The menu is never only a long
/// press away: on a computer whose link stays down (one that is off, or
/// whose server cannot start), the header was otherwise the one way out
/// that no longer answered a tap, and switching away needed Settings.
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

    /// The refresh, while the link isn't live, on the tap that opens the
    /// drawer (`.primaryActionTriggered`) or the menu
    /// (`.menuActionTriggered`, sent as the menu comes up). Called once,
    /// from `init`.
    func addRefreshAction() {
        view.addAction(UIAction { [weak self] _ in
            guard let self, link != .online else { return }
            onRefresh?()
        }, for: [.primaryActionTriggered, .menuActionTriggered])
    }

    /// Whether a tap opens the menu: always but with the drawer's tap
    /// (upstream's `onTap` took the menu off), whatever the link.
    func updatePrimaryAction() {
        view.showsMenuAsPrimaryAction = onTap == nil
    }
}
#endif
