#if canImport(UIKit)
import HappyCore
import HappyIcons
import HappyLayout
import UIKit

// Our additions to the inline question form, kept out of the upstream file
// so upstream merges don't conflict there; the upstream file only calls in,
// one line per call site marked `// addons`.

extension ChatQuestionState {
    /// Dismissed, by the agent's record or from here.
    var dismissed: Bool { form.dismissed || dismissedHere }
}

/// A written answer's field in a question form.
struct ChatQuestionField: Equatable, Sendable {
    var toolId: String
    var questionId: String
    /// What the draft holds: the field's own text while it is being typed in.
    var text: String
    var placeholder: String
    /// In the field's own coordinates.
    var placeholderFrame: CGRect
    var environment: TextEnvironment?
}

extension ChatRowRenderer {
    /// "Dismissed" in place of the form, once it is; nil before.
    static func dismissedForm(_ state: ChatQuestionState, text: ChatRowText) -> ChatStackEntry? {
        guard state.dismissed else { return nil }
        return section(nil, .text(MeasuredText(ChatTextStyles.inlineSubmittedHeader.string(text.words.questionDismissed, color: Palette.textSecondary, in: text.environment))), text: text)
    }

    /// The form with its X over the top right corner. Its hit comes first,
    /// so it wins where its slop reaches over the form. Busy, the X stays
    /// and takes no tap.
    static func dismissable(_ form: ChatPiece, state: ChatQuestionState, toolId: String) -> ChatPiece {
        ChatPiece(measurable: form.measurable) { frame in
            let drawn = form.draw(frame)
            let layout = InlineQuestionDismissLayout(form: frame)
            var items = drawn.items
            items.append(.icon(.ionicons("close"), size: InlineQuestionDismissLayout.Metrics.glyphSize, frame: layout.glyph, tint: Palette.textSecondary))
            var hits: [ChatHit] = []
            if !state.submitting { hits.append(ChatHit(frame: layout.hit, action: .questionDismiss(toolId: toolId))) }
            hits += drawn.hits
            return (items, hits)
        }
    }

    /// The written answer's field, as tall as what it holds. The text view
    /// itself is live (`ChatQuestionFieldView`); what it holds comes back
    /// here through the draft, so the row grows with it.
    static func questionField(_ question: InlineQuestion, state: ChatQuestionState, toolId: String, text rowText: ChatRowText) -> ChatStackEntry {
        let environment = rowText.environment
        let written = state.selections.custom[question.id] ?? ""
        let style = ChatTextStyles.inlineCustomInput
        let placeholder = MeasuredText(style.string(rowText.words.ownAnswerPlaceholder, color: Palette.textSecondary, in: environment))
        // A last empty line counts: the text view shows the caret on it.
        let measured = written.isEmpty ? placeholder : MeasuredText(style.string(written.hasSuffix("\n") ? written + " " : written, color: Palette.text, in: environment))
        let piece = ChatPiece(measurable: Measurable { width in
            InlineQuestionFieldLayout(width: width, text: measured.measurable, placeholder: placeholder.measurable).size
        }) { frame in
            let layout = InlineQuestionFieldLayout(width: frame.width, text: measured.measurable, placeholder: placeholder.measurable)
            typealias Metrics = InlineQuestionFieldLayout.Metrics
            let field = ChatQuestionField(
                toolId: toolId, questionId: question.id, text: written, placeholder: rowText.words.ownAnswerPlaceholder,
                placeholderFrame: layout.placeholder, environment: environment
            )
            return ([
                .box(ChatBox(frame: frame, fill: Palette.surface, border: Palette.legacyDivider, borderWidth: Metrics.borderWidth, radius: Metrics.radius)),
                .embed(.questionField(field), frame: frame),
            ], [])
        }
        return ChatStackEntry(piece: piece)
    }

    /// RequestUserInputView's wait for the communication: a spinner and
    /// "Loading question…" where the form will be.
    static func questionLoader(text: ChatRowText) -> ChatStackEntry {
        let label = MeasuredText(ChatTextStyles.inlineQuestionLoading.string(text.words.loadingQuestion, color: Palette.textSecondary, in: text.environment))
        let spinner = CGSize(width: 20, height: 20)
        let row = ChatPiece(measurable: Measurable { width in
            ChatAccessoryRowLayout(width: width, leading: spinner, text: label.measurable, gap: 8, alignment: .center).size
        }) { frame in
            let layout = ChatAccessoryRowLayout(width: frame.width, leading: spinner, text: label.measurable, gap: 8, alignment: .center)
            let textFrame = layout.text.offsetBy(dx: frame.minX, dy: frame.minY)
            return ([
                .spinner(layout.leading!.offsetBy(dx: frame.minX, dy: frame.minY), tint: Palette.textSecondary, scale: 1),
                .text(label.layout(for: textFrame), textFrame),
            ], [])
        }
        var entry = section(nil, row, text: text)
        entry.padding = LayoutInsets(top: 12, left: 0, bottom: 12, right: 0)
        return entry
    }
}
#endif
