#if canImport(UIKit)
import HappyCore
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
    /// (`LegacyChatScreenLayout.browser`); the status row keeps room for it
    /// and the voice text gives way to it.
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

/// The relay voice's blue row over the card while a voice session runs
/// ("Voice Assistant · Listening", its dot pulsing), as before the upstream
/// deletion; a tap reopens the voice sheet. The status row is the left half
/// of `ChatStatusLineLayout`, and its text gives way to the red
/// live-browser line on its right. Kept here so the upstream file keeps
/// one call per site.
extension SessionComposerView {
    private static var statusDotKey: UInt8 = 0
    private static var statusLabelKey: UInt8 = 0
    private static var statusSizeKey: UInt8 = 0

    private var statusDot: StatusDotView {
        if let kept = objc_getAssociatedObject(self, &Self.statusDotKey) as? StatusDotView { return kept }
        let made = StatusDotView()
        objc_setAssociatedObject(self, &Self.statusDotKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    private var statusLabel: UILabel {
        if let kept = objc_getAssociatedObject(self, &Self.statusLabelKey) as? UILabel { return kept }
        let made = UILabel()
        objc_setAssociatedObject(self, &Self.statusLabelKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    private var statusSize: CGSize {
        get { (objc_getAssociatedObject(self, &Self.statusSizeKey) as? NSValue)?.cgSizeValue ?? .zero }
        set { objc_setAssociatedObject(self, &Self.statusSizeKey, NSValue(cgSize: newValue), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// The row's views, under the card, and the voice state followed.
    func installVoiceStatus() {
        statusDot.isUserInteractionEnabled = false
        addSubview(statusDot)
        statusLabel.isUserInteractionEnabled = false
        statusLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(voiceStatusTapped)))
        addSubview(statusLabel)
        NotificationCenter.default.addObserver(self, selector: #selector(voiceChanged), name: .voiceStateChanged, object: nil)
    }

    /// The row's measured text for the layout; nil hides the row.
    var voiceStatusText: CGSize? { voiceStatus == nil ? nil : statusSize }

    /// Faded with the usage row.
    var voiceStatusViews: [UIView] { [statusDot, statusLabel] }

    func layoutVoiceStatus(_ row: AgentInputLayout.StatusRow?) {
        if let row {
            statusDot.setLayoutFrame(row.dot)
            statusLabel.setLayoutFrame(row.text)
        }
    }

    /// The row's words in the status style, or the row hidden.
    func applyVoiceStatus(_ style: TextStyle) {
        if let voiceStatus {
            let color = UIColor(Palette.iconBlue)
            statusLabel.attributedText = style.attributedString("\(Strings.Voice.title) · \(voiceStatus)", color: color, lineBreakMode: .byTruncatingTail)
            statusSize = statusLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
            statusDot.backgroundColor = color
            statusDot.isPulsing = true
        }
        statusDot.isHidden = voiceStatus == nil
        statusLabel.isHidden = voiceStatus == nil
        statusLabel.isUserInteractionEnabled = voiceStatus != nil
        statusLabel.accessibilityTraits = voiceStatus == nil ? .staticText : .button
    }

    private var voiceStatus: String? {
        switch VoiceCoordinator.shared.state(for: environment.account) {
        case .connecting: Strings.Voice.connecting
        case .active(let activity, let muted):
            muted ? Strings.Voice.muted : activity == .agentSpeaking ? Strings.Voice.agentSpeaking : activity == .userSpeaking ? Strings.Voice.userSpeaking : Strings.Voice.listening
        default: nil
        }
    }

    @objc private func voiceChanged() {
        applyDetails()
        setNeedsLayout()
        composerDelegate?.composerDidInvalidateHeight(self)
    }

    @objc private func voiceStatusTapped() {
        startVoice()
    }

    /// Starts the voice conversation, or reopens the one running; false
    /// before the composer is on a screen.
    @discardableResult
    private func startVoice() -> Bool {
        guard let host = hostViewController else { return false }
        blur()
        VoiceCoordinator.shared.start(account: environment.account, sessionId: environment.sessionId, presenting: host)
        return true
    }
}
#endif
