#if canImport(UIKit)
import HappyCore
import UIKit

// Our additions to `ChatPlanView`, kept out of `ChatPlanView.swift` so
// upstream merges don't conflict there: the live browsers' chips and the
// questions' written-answer fields, which the plan view keeps in pools.

/// The live-browser chips a plan view shows (`LiveBrowserChipView`), reused
/// in order as its other embeds are.
@MainActor
final class LiveBrowserChipPool {
    private(set) var views: [LiveBrowserChipView] = []
    private var index = 0

    /// A plan is placed from the first chip again.
    func begin() { index = 0 }

    /// The next chip, made and added to `host` if there is none to reuse,
    /// placed at `frame` showing `link`.
    func place(_ link: LiveBrowserLink, frame: CGRect, in host: UIView) -> UIView {
        if index == views.count {
            let view = LiveBrowserChipView()
            views.append(view)
            host.addSubview(view)
        }
        let view = views[index]
        index += 1
        view.setLayoutFrame(frame)
        view.apply(link)
        return view
    }

    /// The chips this plan didn't place: emptied and hidden.
    func hideRest() {
        for view in views[index...] {
            view.apply(nil)
            view.isHidden = true
        }
    }
}

/// The written-answer fields a plan view shows (`ChatQuestionFieldView`),
/// taken in order, so a row planned for each keystroke keeps the view being
/// typed in, and with it the keyboard.
@MainActor
final class QuestionFieldPool {
    private(set) var views: [ChatQuestionFieldView] = []
    private var index = 0

    /// A plan is placed from the first field again.
    func begin() { index = 0 }

    /// The next field, made and added to `host` if there is none to reuse,
    /// placed at `frame` showing `field`; its edits and Return go to
    /// `onAction`.
    func place(_ field: ChatQuestionField, frame: CGRect, in host: UIView, onAction: @escaping (ChatRowAction) -> Void) -> UIView {
        if index == views.count {
            let view = ChatQuestionFieldView()
            views.append(view)
            host.addSubview(view)
        }
        let view = views[index]
        index += 1
        view.onChange = { text in onAction(.questionCustom(toolId: field.toolId, questionId: field.questionId, text: text)) }
        view.onSubmit = { onAction(.questionSubmit(toolId: field.toolId)) }
        view.setLayoutFrame(frame)
        view.apply(field)
        return view
    }

    /// The fields this plan didn't place: unhooked, emptied and hidden.
    func hideRest() {
        for view in views[index...] {
            view.onChange = nil
            view.apply(nil)
            view.isHidden = true
        }
    }
}

extension ChatPlanView {
    /// What the plan's question fields send on: its own `onAction`, then.
    var questionFieldAction: (ChatRowAction) -> Void {
        { [weak self] action in self?.onAction?(action) }
    }
}
#endif
