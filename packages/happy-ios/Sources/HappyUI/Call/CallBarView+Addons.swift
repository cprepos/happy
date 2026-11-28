#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

extension Strings.Call {
    static var options: String { "Voice options" }
}

/// Addons: an options button on the call bar, just after mute, that opens
/// the relay voice's sheet (`RelayCallBar`). The bar's own tap is left to
/// whoever drives it; upstream's calls never set this, so their bar is
/// unchanged. Laid out from `layoutSubviews` (one hook line).
extension CallBarView {
    /// What the options button does; nil hides it.
    var onOptions: (() -> Void)? {
        get { optionsButton?.action }
        set {
            if let newValue {
                let button = optionsButton ?? {
                    let button = CallBarOptionsButton(frame: .zero)
                    addSubview(button)
                    return button
                }()
                button.action = newValue
                button.isHidden = false
            } else if let button = optionsButton {
                button.action = nil
                button.isHidden = true
            }
            setNeedsLayout()
        }
    }

    private var optionsButton: CallBarOptionsButton? {
        subviews.lazy.compactMap { $0 as? CallBarOptionsButton }.first
    }

    /// Places the options button and keeps the words clear of it; VoiceOver
    /// finds it as an action on the bar's summary.
    func layoutAddons(_ layout: CallBarLayout, title: UILabel, subtitle: UILabel, summary: UIAccessibilityElement) {
        guard let button = optionsButton, !button.isHidden else {
            summary.accessibilityCustomActions = nil
            return
        }
        let box = layout.options
        button.frame = box
        button.glyph.frame = layout.optionsGlyph.offsetBy(dx: -box.minX, dy: -box.minY)

        // The words are centred between mute and end; past the button they
        // move right and give way at end, the line first.
        let clear = box.maxX
        var titleFrame = title.frame
        var subtitleFrame = subtitle.frame
        let start = titleFrame.width > 0 ? titleFrame.minX : subtitleFrame.minX
        if start < clear {
            let shift = clear - start
            titleFrame.origin.x += shift
            subtitleFrame.origin.x += shift
            let limit = layout.end.minX
            subtitleFrame.size.width = max(0, min(subtitleFrame.width, limit - subtitleFrame.minX))
            titleFrame.size.width = max(0, min(titleFrame.width, limit - titleFrame.minX))
            title.frame = titleFrame
            subtitle.frame = subtitleFrame
        }

        summary.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: Strings.Call.options) { [weak button] _ in
                guard let action = button?.action else { return false }
                action()
                return true
            },
        ]
    }
}

/// The options button: the bar's mute and end buttons' look (a 14 pt
/// semibold white symbol that dims while held) in a 44 pt touch box.
@MainActor
final class CallBarOptionsButton: UIButton {
    var action: (() -> Void)?
    let glyph = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "call-options"
        accessibilityLabel = Strings.Call.options
        glyph.image = UIImage(systemName: "slider.horizontal.3",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        glyph.tintColor = UIColor(Palette.CallBar.text)
        glyph.contentMode = .center
        glyph.isUserInteractionEnabled = false
        addSubview(glyph)
        addAction(UIAction { [weak self] _ in self?.glyph.alpha = 0.5 }, for: [.touchDown, .touchDragEnter])
        addAction(UIAction { [weak self] _ in self?.glyph.alpha = 1 }, for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel])
        addAction(UIAction { [weak self] _ in self?.action?() }, for: .primaryActionTriggered)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}
#endif
