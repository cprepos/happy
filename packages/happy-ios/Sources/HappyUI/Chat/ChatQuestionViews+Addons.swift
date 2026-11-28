#if canImport(UIKit)
import HappyCore
import UIKit

// Our additions to the question views, kept out of the upstream file so
// upstream merges don't conflict there; the upstream file only calls in, one
// line per call site marked `// addons`.

/// Why an answer to the agent's question didn't land, in the agent's words
/// when it gave any; nil when there is nothing more to say than that it failed.
enum QuestionAnswerFailure {
    static func reason(_ error: any Error) -> String? {
        let reason: String?
        if case SessionActionError.failed(let text) = error {
            reason = text
        } else {
            reason = (error as? LocalizedError)?.errorDescription
        }
        guard let text = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// A hardware keyboard's Return in a written answer submits, as the button
/// does, and its newlines make lines (`SendShortcut`).
extension AgentQuestionSheetController {
    /// Return and its newlines, ahead of `inherited`, while `focused` (the
    /// written answer with the keyboard) is set.
    func sendShortcutCommands(_ inherited: [UIKeyCommand]?, focused: UITextView?) -> [UIKeyCommand]? {
        guard focused != nil else { return inherited }
        return SendShortcut.commands(send: #selector(sendShortcut(_:)), newline: #selector(newlineShortcut(_:))) + (inherited ?? [])
    }

    /// Neither while an input method is composing: Return is its. Nil for
    /// any other action, which the superclass decides.
    func sendShortcutAllows(_ action: Selector, focused: UITextView?) -> Bool? {
        guard action == #selector(sendShortcut(_:)) || action == #selector(newlineShortcut(_:)) else { return nil }
        return SendShortcut.takes(in: focused)
    }

    /// The written answer with the keyboard, of `inputs`.
    static func focusedAnswer(_ inputs: [UITextView?]) -> UITextView? {
        inputs.lazy.compactMap { $0 }.first { $0.isFirstResponder }
    }
}
#endif
