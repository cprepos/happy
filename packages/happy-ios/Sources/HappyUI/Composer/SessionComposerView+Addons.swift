#if canImport(UIKit)
import HappyLayout
import UIKit

/// Our addition to the composer, kept out of `SessionComposerView.swift` so
/// upstream merges do not conflict there: the live browser's red line. The
/// composer's layout passes it on (`browserText:`); the upstream file keeps
/// that line and the access it opens to `layout(width:)` and `textScale`.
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

    /// The status row's style at the person's text size: what the
    /// live-browser line is drawn in.
    var statusStyle: TextStyle {
        textScale.map { TextStyles.composerStatus.scaled($0) } ?? TextStyles.composerStatus
    }

    /// The card at `width`, in the composer's coordinates.
    func cardFrame(fitting width: CGFloat) -> CGRect {
        layout(width: width).card
    }

    /// The card and the status row's top (the card's, with no row), in
    /// the composer's coordinates: where the live browser's player stands.
    var liveBrowserAnchor: (card: CGRect, top: CGFloat) {
        let layout = layout(width: bounds.width)
        return (layout.card, (layout.status ?? layout.browser)?.frame.minY ?? layout.card.minY)
    }
}
#endif
