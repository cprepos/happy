#if canImport(UIKit)
import UIKit

/// Our addition to the composer, kept out of `SessionComposerView.swift` so
/// upstream merges do not conflict there: the live browser's red line. The
/// composer's layout passes it on (`browserText:`), the one line of ours in
/// the upstream file.
extension SessionComposerView {
    /// Where the composer keeps the line's measured text.
    private static var liveBrowserTextKey: UInt8 = 0

    /// The chat's red live-browser line's text, measured; nil while it
    /// is hidden. The screen draws the line on the card
    /// (`LegacyChatScreenLayout.browser`); the status row keeps room for it.
    var liveBrowserText: CGSize? {
        get { (objc_getAssociatedObject(self, &Self.liveBrowserTextKey) as? NSValue)?.cgSizeValue }
        set {
            guard newValue != liveBrowserText else { return }
            objc_setAssociatedObject(self, &Self.liveBrowserTextKey, newValue.map { NSValue(cgSize: $0) },
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            setNeedsLayout()
            composerDelegate?.composerDidInvalidateHeight(self)
        }
    }
}
#endif
