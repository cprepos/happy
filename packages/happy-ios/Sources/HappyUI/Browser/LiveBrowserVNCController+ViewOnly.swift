#if canImport(UIKit)
import Foundation
import ObjectiveC
import UIKit

// Ours (addons): what a view-only viewer says when it is used, kept out of
// LiveBrowserVNCController.swift so upstream merges don't conflict there.
// The controller only calls in. With no `viewOnlyHint` (the live browser)
// nothing here changes anything: the input buttons go disabled as before.

extension LiveBrowserVNCController {
    private static var hintKey: UInt8 = 0
    private static var lastHintKey: UInt8 = 0
    /// The hint is said at most this often.
    static let viewOnlyHintInterval: TimeInterval = 5

    /// Said while view only when a key, a tap or an input button arrives
    /// (the desktop viewer's "Tap Take control…"). Set, the input buttons
    /// stay tappable while view only, drawn dimmed, and say it instead of
    /// acting. Nil (the browser), view only is silent and they are disabled.
    /// Set before the view loads: the bar reads it as it is made.
    var viewOnlyHint: String? {
        get { objc_getAssociatedObject(self, &Self.hintKey) as? String }
        set { objc_setAssociatedObject(self, &Self.hintKey, newValue, .OBJC_ASSOCIATION_COPY_NONATOMIC) }
    }

    private var lastViewOnlyHint: Date? {
        get { objc_getAssociatedObject(self, &Self.lastHintKey) as? Date }
        set { objc_setAssociatedObject(self, &Self.lastHintKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Input arrived while view only and was dropped: the hint, once per
    /// `viewOnlyHintInterval`.
    func viewOnlyInputDropped() {
        guard !inputEnabled, let hint = viewOnlyHint else { return }
        let now = Date()
        if let last = lastViewOnlyHint, now.timeIntervalSince(last) < Self.viewOnlyHintInterval { return }
        lastViewOnlyHint = now
        say(hint)
        UIAccessibility.post(notification: .announcement, argument: hint)
    }

    /// An input button was tapped: true while view only (it must not act),
    /// after the hint. Unreachable for the browser, whose buttons are
    /// disabled while view only.
    func viewOnlyBarButtonBlocked() -> Bool {
        guard !inputEnabled else { return false }
        // A button is a deliberate tap: always answered.
        lastViewOnlyHint = nil
        viewOnlyInputDropped()
        return true
    }

    private static let dimmed = UIColor.tertiaryLabel

    /// After the buttons follow `inputEnabled`: with a hint, view only
    /// leaves them tappable and dimmed; back in control, the dimming goes.
    func viewOnlyKeepsTappable(_ items: [UIBarButtonItem]) {
        guard viewOnlyHint != nil else { return }
        for item in items {
            item.isEnabled = true
            if !inputEnabled {
                item.tintColor = Self.dimmed
            } else if item.tintColor == Self.dimmed {
                item.tintColor = nil
            }
        }
    }
}
#endif
