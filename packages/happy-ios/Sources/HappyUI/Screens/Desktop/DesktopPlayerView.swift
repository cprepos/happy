#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

// Ours (addons): the desktop's mini player in a chat (`DesktopDock`), laid
// out as the live browser's (`LiveBrowserDockLayout`), and the chooser both
// mini players show while a chat has both.

extension Strings.Desktop {
    static let chooseBrowser = "Browser"
    static let chooseDesktop = "Desktop"
    static let chooseTitle = "Show in mini player"
}

/// What a chat's one mini player shows: its live browser or its desktop.
enum MiniPlayerKind: String {
    case browser, desktop
}

/// The chooser's button on a mini player's bar: Browser or Desktop, from
/// a menu, while the chat has both.
@MainActor
enum MiniChooser {
    static func button() -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "rectangle.2.swap", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        configuration.baseForegroundColor = UIColor(Palette.cardTitle)
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = Strings.Desktop.chooseTitle
        button.accessibilityIdentifier = "mini-choose"
        button.isHidden = true
        return button
    }

    /// The menu: each kind, a check on the one shown.
    static func menu(elected: MiniPlayerKind, choose: @escaping @MainActor @Sendable (MiniPlayerKind) -> Void) -> UIMenu {
        UIMenu(title: Strings.Desktop.chooseTitle, children: [
            UIAction(title: Strings.Desktop.chooseBrowser, image: UIImage(systemName: "globe"), state: elected == .browser ? .on : .off) { _ in choose(.browser) },
            UIAction(title: Strings.Desktop.chooseDesktop, image: UIImage(systemName: "display"), state: elected == .desktop ? .on : .off) { _ in choose(.desktop) },
        ])
    }

    /// The live browser's player: the chooser just left of full screen
    /// (else of ⇲) where the bar has room clear of its left buttons, else
    /// over the picture's top-left corner on a dark disc.
    static func place(_ button: UIButton, in layout: LiveBrowserDockLayout, menu: UIMenu?) {
        button.menu = menu
        button.isHidden = menu == nil
        guard menu != nil else { return }
        let b = LiveBrowserDockLayout.Metrics.button
        let right = layout.fullScreen?.minX ?? layout.resize?.minX ?? layout.bar.maxX
        let left = [layout.close, layout.menu, layout.yolo].compactMap { $0?.maxX }.max() ?? 0
        if right - b >= left {
            button.frame = CGRect(x: right - b, y: 0, width: b, height: b)
            button.backgroundColor = .clear
            button.layer.cornerRadius = 0
        } else {
            let side: CGFloat = 32
            button.frame = CGRect(x: layout.picture.minX + 6, y: layout.picture.minY + 6, width: side, height: side)
            button.backgroundColor = UIColor.black.withAlphaComponent(0.45)
            button.layer.cornerRadius = side / 2
        }
    }

    /// The bar's middle slot, cut short of the chooser where it stands in
    /// it; nil when what is left is narrower than a button.
    static func room(_ slot: CGRect?, beside button: UIButton) -> CGRect? {
        guard let slot else { return nil }
        guard !button.isHidden, button.frame.intersects(slot) else { return slot }
        let width = button.frame.minX - slot.minX
        return width >= LiveBrowserDockLayout.Metrics.button ? CGRect(x: slot.minX, y: slot.minY, width: width, height: slot.height) : nil
    }
}

/// The desktop's floating picture: ✕ (disconnect), the chooser, full
/// screen and ⇲ on the bar, the machine and display under the picture, and
/// Reconnect once the connection gave up. Dragged, it lands in the nearest
/// corner; a grip in either bottom corner resizes it. Nothing is sent to
/// the desktop from here: a tap opens full screen.
@MainActor
final class DesktopPlayerView: UIView, UIGestureRecognizerDelegate {
    var onClose: (() -> Void)?
    var onFullScreen: (() -> Void)?
    var onResize: (() -> Void)?
    var onReconnect: (() -> Void)?
    var onTap: (() -> Void)?
    var onDrop: ((CGPoint) -> Void)?
    var onGrip: ((LiveBrowserDockLayout.Corner, UIGestureRecognizer.State, CGPoint) -> Void)?
    var onGripStep: ((Int) -> Void)?
    var isResizing = false { didSet { if isResizing != oldValue { setNeedsLayout() } } }
    var big = false {
        didSet {
            resize.setImage(UIImage(systemName: big ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"), for: .normal)
            resize.accessibilityLabel = big ? Strings.LiveBrowser.smaller : Strings.LiveBrowser.bigger
        }
    }
    /// Browser or Desktop, while the chat has both; nil hides it.
    var chooser: UIMenu? { didSet { setNeedsLayout() } }
    /// "machine · display" under the picture.
    var caption = "" {
        didSet {
            guard caption != oldValue else { return }
            footerLabel.text = caption
            accessibilityLabel = [Strings.Desktop.miniPlayer, caption].joined(separator: ", ")
        }
    }
    private(set) var isDragging = false
    /// The status shown over the picture (tests).
    private(set) var status: String?

    private let bar = UIView()
    private let picture = UIView()
    private let frameLayer = CALayer()
    private let message = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let close = DesktopPlayerView.overlayButton("xmark")
    private let full = DesktopPlayerView.overlayButton("arrow.up.backward.and.arrow.down.forward.square", pointSize: 15)
    private let resize = DesktopPlayerView.overlayButton("arrow.up.left.and.arrow.down.right")
    private let choose = MiniChooser.button()
    private let reconnect = UIButton(type: .system)
    private let footer = UIView()
    private let footerLabel = UILabel()
    private let badge = UILabel()
    private(set) var gripViews: [LiveBrowserResizeGrip] = []
    private(set) var layout: LiveBrowserDockLayout?
    private var dragStart = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        typealias M = LiveBrowserDockLayout.Metrics
        accessibilityIdentifier = "desktop-player"
        backgroundColor = UIColor(Palette.cardFill)
        layer.cornerRadius = M.radius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = UIColor(Palette.divider).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        picture.backgroundColor = .black
        picture.clipsToBounds = true
        picture.accessibilityIdentifier = "desktop-player-picture"
        // The whole display, never cropped: the layout fits the picture to
        // its aspect.
        frameLayer.contentsGravity = .resizeAspect
        frameLayer.magnificationFilter = .linear
        frameLayer.minificationFilter = .trilinear
        picture.layer.addSublayer(frameLayer)
        bar.layer.cornerRadius = M.radius
        bar.layer.cornerCurve = .continuous
        bar.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        bar.backgroundColor = UIColor(Palette.cardFill)
        message.font = Fonts.ui(.medium, size: 11)
        message.textColor = .white
        message.textAlignment = .center
        message.numberOfLines = 3
        message.isHidden = true
        message.accessibilityIdentifier = "desktop-player-status"
        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.accessibilityIdentifier = "desktop-player-spinner"
        close.accessibilityLabel = Strings.Desktop.disconnect
        close.accessibilityIdentifier = "desktop-player-close"
        close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        full.accessibilityLabel = Strings.LiveBrowser.fullScreen
        full.accessibilityIdentifier = "desktop-player-full-screen"
        full.addAction(UIAction { [weak self] _ in self?.onFullScreen?() }, for: .touchUpInside)
        resize.accessibilityIdentifier = "desktop-player-resize"
        resize.addAction(UIAction { [weak self] _ in self?.onResize?() }, for: .touchUpInside)
        reconnect.setTitle(Strings.Desktop.reconnect, for: .normal)
        reconnect.titleLabel?.font = Fonts.ui(.semiBold, size: 12)
        reconnect.accessibilityIdentifier = "desktop-player-reconnect"
        reconnect.isHidden = true
        reconnect.addAction(UIAction { [weak self] _ in self?.onReconnect?() }, for: .touchUpInside)
        footerLabel.font = Fonts.ui(.semiBold, size: 11)
        footerLabel.textColor = UIColor(Palette.cardTitle)
        footerLabel.lineBreakMode = .byTruncatingMiddle
        footerLabel.accessibilityIdentifier = "desktop-player-caption"
        badge.font = Fonts.ui(.semiBold, size: 12)
        badge.textColor = .white
        badge.textAlignment = .center
        badge.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        badge.layer.cornerRadius = 8
        badge.layer.masksToBounds = true
        badge.isHidden = true
        for view in [bar, picture, message, spinner, footer, close, full, resize, choose, reconnect, badge] as [UIView] { addSubview(view) }
        footer.addSubview(footerLabel)
        picture.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let move = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        move.delegate = self
        addGestureRecognizer(move)
        big = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.layer.borderColor = UIColor(Palette.divider).cgColor
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func overlayButton(_ symbol: String, pointSize: CGFloat = 13) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold))
        configuration.baseForegroundColor = UIColor(Palette.cardTitle)
        configuration.contentInsets = .zero
        return UIButton(configuration: configuration)
    }

    // MARK: What it shows

    /// A frame: `region` (framebuffer pixels, nil the whole frame) of
    /// `image`, a framebuffer `size` wide and tall.
    func show(_ image: CGImage, region: CGRect?, framebuffer size: CGSize?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.contents = image
        let whole = size ?? CGSize(width: image.width, height: image.height)
        if let region, whole.width > 0, whole.height > 0 {
            // Layer contents run from the top left, as the framebuffer does.
            frameLayer.contentsRect = CGRect(x: region.minX / whole.width, y: region.minY / whole.height,
                                             width: region.width / whole.width, height: region.height / whole.height)
        } else {
            frameLayer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        CATransaction.commit()
    }

    /// The connection's words (nil once it shows the desktop) and whether
    /// it is busy at it. Not busy with words left is a stop: it gave up,
    /// failed or is paused, and Reconnect shows.
    func show(status: String?, busy: Bool) {
        self.status = status
        message.text = status
        message.isHidden = status == nil
        frameLayer.opacity = status == nil ? 1 : 0.35
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
        reconnect.isHidden = status == nil || busy
        accessibilityValue = status
        setNeedsLayout()
    }

    // MARK: Layout

    func apply(_ layout: LiveBrowserDockLayout) {
        self.layout = layout
        bounds = CGRect(origin: .zero, size: layout.frame.size)
        center = CGPoint(x: layout.frame.midX, y: layout.frame.midY)
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let layout else { return }
        typealias M = LiveBrowserDockLayout.Metrics
        let b = M.button
        bar.frame = layout.bar
        picture.frame = layout.picture
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.frame = picture.bounds
        CATransaction.commit()
        message.frame = layout.picture.insetBy(dx: 8, dy: 8)
        spinner.center = CGPoint(x: layout.picture.midX, y: layout.picture.midY - (message.isHidden ? 0 : 34))
        close.frame = layout.close
        full.frame = layout.fullScreen ?? .zero
        full.isHidden = layout.fullScreen == nil
        resize.frame = layout.resize ?? .zero
        resize.isHidden = layout.resize == nil
        // The chooser in the menu's place (this player has no menu), else
        // at the left of the bar's middle.
        choose.menu = chooser
        let chooseSlot = layout.menu ?? layout.control.flatMap { $0.width >= b ? CGRect(x: $0.minX, y: 0, width: b, height: b) : nil }
        choose.isHidden = chooser == nil || chooseSlot == nil
        choose.frame = chooseSlot ?? .zero
        // Reconnect in the bar's middle where it fits, else the footer's.
        let font = reconnect.titleLabel?.font ?? Fonts.ui(.semiBold, size: 12)
        let textWidth = ceil((Strings.Desktop.reconnect as NSString).size(withAttributes: [.font: font]).width) + 16
        var slot = layout.control
        if let control = slot, !choose.isHidden, choose.frame.intersects(control) {
            slot = CGRect(x: choose.frame.maxX, y: control.minY, width: control.maxX - choose.frame.maxX, height: control.height)
        }
        if let slot, slot.width >= textWidth {
            reconnect.frame = CGRect(x: (slot.midX - textWidth / 2).rounded(), y: slot.minY, width: textWidth, height: slot.height)
        } else {
            let width = min(layout.footer.width - 2 * M.grip, textWidth)
            reconnect.frame = CGRect(x: (layout.footer.midX - width / 2).rounded(), y: layout.footer.minY, width: max(0, width), height: layout.footer.height)
        }
        footer.frame = layout.footer
        // The caption between the grips; gone while Reconnect stands there.
        let inFooter = !reconnect.isHidden && reconnect.frame.intersects(layout.footer)
        footerLabel.isHidden = inFooter
        footerLabel.textAlignment = .center
        footerLabel.frame = CGRect(x: M.grip, y: 0, width: max(0, layout.footer.width - 2 * M.grip), height: layout.footer.height)
        layer.cornerRadius = layout.radius
        bar.layer.cornerRadius = layout.radius
        layer.borderWidth = layout.isBig ? 0 : 1
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layout.radius).cgPath
        layoutGrips(layout)
    }

    private func layoutGrips(_ layout: LiveBrowserDockLayout) {
        while gripViews.count < layout.grips.count {
            let grip = LiveBrowserResizeGrip()
            grip.onPan = { [weak self, weak grip] state, translation in
                guard let self, let grip else { return }
                self.onGrip?(grip.corner, state, translation)
            }
            grip.onStep = { [weak self] step in self?.onGripStep?(step) }
            gripViews.append(grip)
            addSubview(grip)
        }
        let picture = layout.picture.size
        let value = Strings.LiveBrowser.sizeValue(width: Int(picture.width), height: Int(picture.height))
        for (index, grip) in gripViews.enumerated() {
            let place = index < layout.grips.count ? layout.grips[index] : nil
            grip.isHidden = place == nil
            grip.isAccessibilityElement = index == 0 && place != nil
            guard let place else { continue }
            grip.corner = place.corner
            grip.frame = place.frame
            grip.accessibilityValue = value
            bringSubviewToFront(grip)
        }
        badge.isHidden = !isResizing
        if isResizing {
            badge.text = Strings.LiveBrowser.size(width: Int(picture.width), height: Int(picture.height))
            badge.frame = layout.badge(badge.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)))
            bringSubviewToFront(badge)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is LiveBrowserResizeGrip)
    }

    // MARK: Coming and going

    func appear() {
        alpha = 0
        transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
            self.alpha = 1
            self.transform = .identity
        }
    }

    func disappear(animated: Bool) {
        guard animated, window != nil else { return removeFromSuperview() }
        UIView.animate(withDuration: 0.2, animations: {
            self.alpha = 0
            self.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
        }, completion: { _ in self.removeFromSuperview() })
    }

    func pulse() {
        UIView.animate(withDuration: 0.12, animations: { self.transform = CGAffineTransform(scaleX: 1.06, y: 1.06) }) { _ in
            UIView.animate(withDuration: 0.2) { self.transform = .identity }
        }
    }

    @objc private func tapped() { onTap?() }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard let superview else { return }
        // Big stays at the top: no corner to drag it to.
        if layout?.isBig == true, !isDragging { return }
        switch pan.state {
        case .began:
            isDragging = true
            dragStart = center
        case .changed:
            let moved = pan.translation(in: superview)
            center = CGPoint(x: dragStart.x + moved.x, y: dragStart.y + moved.y)
        case .ended, .cancelled, .failed:
            isDragging = false
            let velocity = pan.velocity(in: superview)
            let landing = CGPoint(x: center.x + velocity.x * 0.15, y: center.y + velocity.y * 0.15)
            onDrop?(landing)
        default: break
        }
    }
}
#endif
