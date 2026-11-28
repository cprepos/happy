#if canImport(UIKit)
import HappyCore
import HappyIcons
import HappyLayout
import UIKit

// Ours (addons): an agent's request for the person (`AgentRequest`), drawn
// in a Happy CLI chat as a "Needs you" card: the agent's words, marked as
// its words, and one button. The card is planned with the chat's other rows
// (`ChatRowRenderer.plan` calls in); only its button is a live view
// (`ChatEmbed.agentRequest`). Nothing on it is ever sent back: the agent gets
// no reply, so the card has no completion state.

/// A request card's button: what it does, and the words it shows at the
/// row's text size.
struct AgentRequestButton: Equatable, Sendable {
    var request: AgentRequest
    var title: String
    var environment: TextEnvironment?
}

/// The card's words. English only for now, kept next to the card and out of
/// Strings/, so the translation catalogs and their counts don't change.
enum AgentRequestWords {
    static let needsYou = "Needs you"
    static let passwordRequested = "Password requested"
    static let openDesktop = "Open desktop"
    static let fillFromPasswordManager = "Fill from password manager"
    static let agentSaysUnverified = "Message from the agent (unverified)"
    static let requestedByAgentUnverified = "Requested by the agent (unverified)"
    static let noReason = "The agent asked you to look at a desktop."
    static func host(_ host: String) -> String { "Site: \(host)" }
    static func label(_ label: String) -> String { "For: \(label)" }
    static let intoBrowser = "Goes to: the live browser"
    static let intoDesktop = "Goes to: a desktop"

    static let noMachineTitle = "Can’t open the desktop"
    static let noMachine = "This chat’s computer isn’t known on this iPhone."
    static let noScreens = "This computer hasn’t shared a desktop. Turn on screen sharing on it, then try again."
    static let unavailableTitle = "Not available yet"
    static let unavailable = "Filling from a password manager isn’t set up in this build."
    static let ok = "OK"

    /// The agent's words as plain text, cut to `limit` characters; on one
    /// line, its line breaks become spaces.
    static func untrusted(_ text: String, limit: Int, oneLine: Bool) -> String {
        var cleaned = String(text.unicodeScalars.filter { scalar in
            if scalar == "\n" { return true }
            // Bidi overrides and isolates could make the words read as other words.
            if (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) { return false }
            return !CharacterSet.controlCharacters.contains(scalar) && !CharacterSet.illegalCharacters.contains(scalar)
        })
        if oneLine { cleaned = cleaned.replacingOccurrences(of: "\n", with: " ") }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit)) + "…"
    }
}

extension ChatRowRenderer {
    enum AgentRequestMetrics {
        static let marginH: CGFloat = 16
        static let marginV: CGFloat = 8
        static let padding: CGFloat = 12
        static let radius: CGFloat = 12
        static let iconSize: CGFloat = 16
        static let iconGap: CGFloat = 8
        static let gap: CGFloat = 6
        static let buttonGap: CGFloat = 10
        static let buttonHeight: CGFloat = 36
        static let buttonPaddingH: CGFloat = 16
        static let reasonLimit = 600
        static let reasonLines = 10
        static let hintLimit = 120
    }

    /// The card: its title by an icon, the agent's words as plain text
    /// (never markdown, so nothing in them is a link), the line saying whose
    /// words they are, and the button.
    static func agentRequestCard(_ id: String, _ request: AgentRequest, width: CGFloat, style: ChatRowStyle) -> ChatRowPlan {
        typealias M = AgentRequestMetrics
        typealias W = AgentRequestWords
        let environment = style.text.environment
        let title: String
        let icon: Icon
        var body: [String] = []
        let note: String
        let button: String
        switch request {
        case .screen(let screen):
            title = W.needsYou
            icon = .ionicons("desktop-outline")
            let reason = W.untrusted(screen.reason, limit: M.reasonLimit, oneLine: false)
            body = [reason.isEmpty ? W.noReason : reason]
            note = W.agentSaysUnverified
            button = W.openDesktop
        case .deviceSecret(let secret):
            title = W.passwordRequested
            icon = .ionicons("key-outline")
            if let host = secret.hint.host.map({ W.untrusted($0, limit: M.hintLimit, oneLine: true) }), !host.isEmpty { body.append(W.host(host)) }
            if let label = secret.hint.label.map({ W.untrusted($0, limit: M.hintLimit, oneLine: true) }), !label.isEmpty { body.append(W.label(label)) }
            switch secret.target {
            case .browser: body.append(W.intoBrowser)
            case .screen: body.append(W.intoDesktop)
            }
            note = W.requestedByAgentUnverified
            button = W.fillFromPasswordManager
        }

        let column = ChatColumn(rowWidth: width, maxContentWidth: style.maxContentWidth)
        let cardX = column.x + M.marginH
        let cardWidth = max(0, column.width - 2 * M.marginH)
        let inner = max(0, cardWidth - 2 * M.padding)
        let left = cardX + M.padding
        var items: [ChatDrawItem] = []
        var y = M.marginV + M.padding

        let titleWidth = max(0, inner - M.iconSize - M.iconGap)
        let titleLayout = MeasuredText(ChatTextStyles.bannerTitle.string(title, color: Palette.cardTitle, lineBreakMode: .byTruncatingTail, in: environment), maxLines: 1).layout(width: titleWidth)
        let titleHeight = max(titleLayout.size.height, M.iconSize)
        items.append(.icon(icon, size: M.iconSize, frame: CGRect(x: left, y: y + (titleHeight - M.iconSize) / 2, width: M.iconSize, height: M.iconSize), tint: Palette.boxWarningText))
        items.append(.text(titleLayout, CGRect(x: left + M.iconSize + M.iconGap, y: y + (titleHeight - titleLayout.size.height) / 2, width: titleWidth, height: titleLayout.size.height)))
        y += titleHeight + M.gap

        for (index, line) in body.enumerated() {
            let lines = index == 0 && body.count == 1 ? M.reasonLines : 2
            let layout = MeasuredText(ChatTextStyles.bannerSubtitle.string(line, color: Palette.cardDetail, lineBreakMode: .byTruncatingTail, in: environment), maxLines: lines).layout(width: inner)
            items.append(.text(layout, CGRect(x: left, y: y, width: inner, height: layout.size.height)))
            y += layout.size.height + M.gap
        }

        let noteLayout = MeasuredText(ChatTextStyles.toolDescription.string(note, color: Palette.textSecondary, lineBreakMode: .byTruncatingTail, in: environment), maxLines: 2).layout(width: inner)
        items.append(.text(noteLayout, CGRect(x: left, y: y, width: inner, height: noteLayout.size.height)))
        y += noteLayout.size.height + M.buttonGap

        let buttonText = MeasuredText(ChatTextStyles.permissionButton.string(button, color: Palette.cardTitle, lineBreakMode: .byTruncatingTail, in: environment), maxLines: 1).layout(width: inner)
        let buttonWidth = min(inner, ceil(buttonText.size.width) + 2 * M.buttonPaddingH)
        let buttonHeight = max(M.buttonHeight, ceil(buttonText.size.height) + 16)
        let buttonFrame = CGRect(x: left, y: y, width: buttonWidth, height: buttonHeight)
        items.append(.embed(.agentRequest(AgentRequestButton(request: request, title: button, environment: environment)), frame: buttonFrame))
        y += buttonHeight + M.padding

        let card = CGRect(x: cardX, y: M.marginV, width: cardWidth, height: y - M.marginV)
        items.insert(.box(ChatBox(frame: card, fill: Palette.cardFill, border: Palette.divider, borderWidth: 1, radius: M.radius)), at: 0)
        return ChatRowPlan(
            id: id, size: CGSize(width: max(0, width), height: y + M.marginV), items: items,
            accessibilityLabel: ([title] + body + [note]).joined(separator: ", ")
        )
    }
}

/// Where a request card's button goes: the chat it is in
/// (`LegacyChatViewController`), found up the responder chain.
@MainActor
protocol AgentRequestHosting: AnyObject {
    func handleAgentRequest(_ request: AgentRequest)
}

/// A request card's one button. A tap hands the request to the chat
/// (`AgentRequestHosting`); nothing is sent anywhere from here.
@MainActor
final class AgentRequestButtonView: UIView {
    private(set) var model: AgentRequestButton?
    private let button = UIButton(configuration: .filled())

    override init(frame: CGRect) {
        super.init(frame: frame)
        button.configuration?.cornerStyle = .capsule
        button.configuration?.baseBackgroundColor = .liveBrowserFill
        button.configuration?.baseForegroundColor = .liveBrowserOnFill
        button.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: ChatRowRenderer.AgentRequestMetrics.buttonPaddingH, bottom: 0, trailing: ChatRowRenderer.AgentRequestMetrics.buttonPaddingH)
        button.configuration?.titleLineBreakMode = .byTruncatingTail
        button.addAction(UIAction { [weak self] _ in self?.tapped() }, for: .touchUpInside)
        addSubview(button)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func apply(_ model: AgentRequestButton?) {
        guard model != self.model else { return }
        self.model = model
        guard let model else {
            button.configuration?.attributedTitle = nil
            return
        }
        var title = AttributedString(model.title)
        title.font = ChatTextStyles.permissionButton.font(in: model.environment)
        button.configuration?.attributedTitle = title
        switch model.request {
        case .screen: button.accessibilityIdentifier = "agent-request-open-desktop"
        case .deviceSecret: button.accessibilityIdentifier = "agent-request-fill-secret"
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = bounds
    }

    private func tapped() {
        guard let request = model?.request else { return }
        var responder: UIResponder? = self
        while let current = responder {
            if let host = current as? AgentRequestHosting { return host.handleAgentRequest(request) }
            responder = current.next
        }
    }
}

/// The request buttons a plan view shows, reused in order as its other
/// embeds are.
@MainActor
final class AgentRequestButtonPool {
    private(set) var views: [AgentRequestButtonView] = []
    private var index = 0

    /// A plan is placed from the first button again.
    func begin() { index = 0 }

    /// The next button, made and added to `host` if there is none to reuse,
    /// placed at `frame` showing `button`.
    func place(_ button: AgentRequestButton, frame: CGRect, in host: UIView) -> UIView {
        if index == views.count {
            let view = AgentRequestButtonView()
            views.append(view)
            host.addSubview(view)
        }
        let view = views[index]
        index += 1
        view.setLayoutFrame(frame)
        view.apply(button)
        return view
    }

    /// The buttons this plan didn't place: emptied and hidden.
    func hideRest() {
        for view in views[index...] {
            view.apply(nil)
            view.isHidden = true
        }
    }
}
#endif
