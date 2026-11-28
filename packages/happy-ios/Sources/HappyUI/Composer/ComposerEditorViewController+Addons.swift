#if canImport(UIKit)
import HappyLayout
import ObjectiveC
import UIKit

// Our additions to `ComposerEditorViewController`, kept out of the upstream
// file so upstream merges don't conflict there; the upstream file only calls
// in, one line per call site marked `// addons`.

/// The editor's state of ours: the send shortcut's closures and what the
/// keyboard has said, an iPad's minimized bar included.
final class ComposerEditorAddons {
    /// Whether the card's send button would send this text; ⌘↩ does
    /// nothing without it (`SendShortcut`).
    var canSend: ((String) -> Bool)?
    /// ⌘↩ allowed: after the text has gone back to the card and this has
    /// collapsed, the card sends it as its button would.
    var onSend: (() -> Void)?
    /// The keyboard's top in the window, as the card's screen had it,
    /// until a notification or the guide says otherwise.
    var openingKeyboardTop: CGFloat?
    /// The keyboard's frame, in the screen's coordinates, as its last
    /// notification here said; nil until one does.
    var heardFrame: CGRect?
    /// Moves with every frame heard, so a held hide of the minimized bar
    /// goes only if nothing came after it.
    var heard = 0
    /// The guide that sees an iPad's minimized bar, which iPadOS counts as
    /// undocked (`UndockedKeyboardGuide`).
    var undocked: UndockedKeyboardGuide?
}

extension ComposerEditorViewController {
    private static var addonsKey: UInt8 = 0

    var addons: ComposerEditorAddons {
        if let kept = objc_getAssociatedObject(self, &Self.addonsKey) as? ComposerEditorAddons { return kept }
        let made = ComposerEditorAddons()
        objc_setAssociatedObject(self, &Self.addonsKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    /// Whether the card's send button would send this text (`SendShortcut`).
    var canSend: ((String) -> Bool)? {
        get { addons.canSend }
        set { addons.canSend = newValue }
    }

    /// What ⌘↩ does once allowed, after this has collapsed.
    var onSend: (() -> Void)? {
        get { addons.onSend }
        set { addons.onSend = newValue }
    }

    // MARK: The keyboard, an iPad's minimized bar included

    /// End of `viewDidLoad`: `keyboardTop` is still where the card's screen
    /// had the keyboard, in the window.
    func editorAddonsDidLoad(keyboardTop: CGFloat?) {
        KeyboardFrames.start()
        addons.openingKeyboardTop = keyboardTop
        view.keyboardLayoutGuide.followsUndockedKeyboard = false
        NotificationCenter.default.addObserver(self, selector: #selector(editorKeyboardDidChange(_:)), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        let undocked = UndockedKeyboardGuide.over(view)
        addons.undocked = undocked
        NotificationCenter.default.addObserver(self, selector: #selector(editorUndockedMoved), name: UndockedKeyboardGuide.changed, object: undocked)
    }

    /// The keyboard's top in the view, on every layout: what the chats read
    /// (`KeyboardCover`), from this screen's notifications, the app's last
    /// frame and the layout guide, an iPad's minimized bar included.
    func editorKeyboardTop() -> CGFloat? {
        let guideTop = view.keyboardLayoutGuide.layoutFrame.minY
        if let cover = view.keyboardCover(heard: addons.heardFrame, guideTop: guideTop, undocked: addons.undocked) { return cover.top }
        guard addons.heardFrame == nil, let opening = addons.openingKeyboardTop, let window = view.window else { return nil }
        let top = view.convert(CGPoint(x: 0, y: opening), from: window).y
        return top < view.bounds.maxY ? top : nil
    }

    /// A will-change notification's frame. True when it is the minimized
    /// bar saying it goes, which it also says as it swaps for its word
    /// suggestions and back while the person types, the new frame right
    /// behind: that is held, and goes only if nothing has come up
    /// meanwhile. Otherwise the frame is heard and the caller animates.
    func editorHoldsBarHide(_ end: CGRect, duration: Double) -> Bool {
        addons.heard &+= 1
        let heard = addons.heard
        // Collapsing into the minimized bar, the bar comes after the docked
        // keyboard's going: read again once that has played.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, duration) + 0.1) { [weak self] in
            guard let self, self.view.window != nil else { return }
            self.view.setNeedsLayout()
        }
        if let top = editorKeyboardTop(), view.bounds.maxY - top <= KeyboardCover.Metrics.barMaxCover,
           KeyboardCover.covered(view.keyboardFrame(fromScreen: end), bounds: view.bounds, safeBottom: view.safeAreaInsets.bottom) == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, duration) + 0.15) { [weak self] in
                guard let self, self.addons.heard == heard, self.view.window != nil else { return }
                self.addons.heardFrame = end
                self.view.setNeedsLayout()
            }
            return true
        }
        addons.heardFrame = end
        return false
    }

    @objc private func editorKeyboardDidChange(_ note: Notification) {
        guard view.window != nil, let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        // A frame covering nothing is the bar's going, settled on its own.
        guard KeyboardCover.covered(view.keyboardFrame(fromScreen: end), bounds: view.bounds, safeBottom: view.safeAreaInsets.bottom) != nil else { return }
        addons.heardFrame = end
        view.setNeedsLayout()
    }

    /// The minimized bar moved: the text rises at once, and drops only
    /// once nothing has replaced the bar (its swap for its suggestions).
    @objc private func editorUndockedMoved() {
        guard view.window != nil else { return }
        guard editorKeyboardTop() == nil else { return view.setNeedsLayout() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.view.setNeedsLayout() }
    }

    // MARK: A hardware keyboard's Return (`SendShortcut`)

    /// Return and its newlines, ahead of `inherited`, while the text has
    /// the keyboard.
    func sendShortcutCommands(_ inherited: [UIKeyCommand]?) -> [UIKeyCommand]? {
        guard textView.isFirstResponder else { return inherited }
        return SendShortcut.commands(send: #selector(sendShortcut(_:)), newline: #selector(newlineShortcut(_:))) + (inherited ?? [])
    }

    /// Neither while an input method is composing: Return is its. Nil for
    /// any other action, which the superclass decides.
    func sendShortcutAllows(_ action: Selector) -> Bool? {
        guard action == #selector(sendShortcut(_:)) || action == #selector(newlineShortcut(_:)) else { return nil }
        return SendShortcut.takes(in: textView)
    }

    @objc func newlineShortcut(_ sender: Any?) {
        SendShortcut.insertNewline(in: textView)
    }

    /// ⌘↩: `collapse` (upstream's, private) puts the text back on the
    /// card, then the card sends it.
    func editorSendShortcut(collapse: () -> Void) {
        guard let onSend else { return }
        SendShortcut.fire(allowed: canSend?(textView.text ?? "") ?? false) {
            collapse()
            onSend()
        }
    }
}
#endif
