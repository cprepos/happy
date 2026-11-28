#if canImport(UIKit)
import HappyLayout
import ObjectiveC
import UIKit

// Addons to `ChatUltraKeyboard`, kept out of ChatUltraKeyboard.swift so
// upstream merges don't conflict there; the upstream file only calls in, one
// line per call site marked `// addons`.
//
// What the keyboard covers is `KeyboardCover`'s one rule, an iPad's
// minimized bar included: the frame a notification gives, wherever along
// the bottom it sits, and the layout guide. The bar is read again after
// each of its notifications has played, whenever the screen moves in the
// screen (a Stage Manager window dragged or resized), and as the screen
// appears, from the app's last frame (`KeyboardFrames`), as no
// notification says it is still up.
//
// iPadOS counts the bar as an undocked keyboard, which the screen's guide
// doesn't follow and its notifications can leave out: a second guide that
// follows it (`UndockedKeyboardGuide`) says where the bar is, read again
// whenever it moves. The docked keyboard is left to its notifications.

/// The keyboard's state of ours: what was heard of the minimized bar.
@MainActor
final class ChatUltraKeyboardBar {
    /// The guide that sees the minimized bar.
    let undocked: UndockedKeyboardGuide
    /// The keyboard's frame, in the screen's coordinates, as the last
    /// notification heard while the screen was shown said; nil until one
    /// is, and while the controller carries the keyboard.
    var heardFrame: CGRect?
    /// Where the screen was in its screen when the keyboard was last read:
    /// moved, the keyboard is read again.
    var measuredIn: CGRect?
    /// The bar's last notification said it went while the guide still
    /// covered the screen: every layout reads the guide until it lets go.
    var holdsOnGuide = false
    /// The next read takes only the minimized bar the app last heard, not
    /// the guide (`startsDown`).
    var barOnly = false
    /// The `generation` a held going of the bar waits on.
    var settling: UInt64?

    init(undocked: UndockedKeyboardGuide) {
        self.undocked = undocked
    }
}

extension ChatUltraKeyboard {
    private static var barKey: UInt8 = 0

    /// How long the bar's going waits for what replaces it.
    private static let barSwapWait: TimeInterval = 0.15

    /// Made at `init`, over its view (`barAddonsDidInit`).
    private var bar: ChatUltraKeyboardBar {
        if let made = objc_getAssociatedObject(self, &Self.barKey) as? ChatUltraKeyboardBar { return made }
        let made = ChatUltraKeyboardBar(undocked: UndockedKeyboardGuide.over(view ?? UIView()))
        objc_setAssociatedObject(self, &Self.barKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    /// After `init`: the guide that sees the minimized bar, and the
    /// notifications that move it.
    func barAddonsDidInit() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardDidChangeFrame(_:)), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(undockedMoved), name: UndockedKeyboardGuide.changed, object: bar.undocked)
        KeyboardFrames.start()
    }

    /// `activate`: pushed with the keyboard coming up, the guide already
    /// says where it will rest, ahead of its notification: only the
    /// minimized bar, up all along and never to be heard again, is read
    /// now. Back from a screen presented over this one (the live browser
    /// full screen, the editor), the bar's guide settles in the window a
    /// little after the first layout, and may never say it moved. True:
    /// the next layout reads the keyboard.
    func barActivates(startsDown: Bool) -> Bool {
        bar.barOnly = startsDown
        bar.heardFrame = nil
        bar.measuredIn = nil
        bar.holdsOnGuide = false
        rereadBar(after: 0.6)
        return true
    }

    /// `prepareLayout`'s height, nil when there is nothing to read. Read
    /// again as the screen appears, after each of the minimized bar's
    /// notifications has played, and as the screen moves in its screen
    /// with the bar up: the bar, or a keyboard the screen never heard (it
    /// was away, or made with the keyboard up), is in the guide and the
    /// app's last frame (`KeyboardFrames`).
    func barLayoutHeight(guideTop: CGFloat) -> CGFloat? {
        guard isActive, let view, let window = view.window, !isDriving else { return nil }
        let place = view.convert(view.bounds, to: window.screen.coordinateSpace)
        // The minimized bar is read again as the screen moves in its
        // screen (a Stage Manager window dragged or resized).
        if barUp || bar.holdsOnGuide, let measuredIn = bar.measuredIn, measuredIn != place { resync = true }
        if bar.holdsOnGuide { resync = true }
        guard resync else { return nil }
        resync = false
        bar.measuredIn = place
        let barOnly = bar.barOnly
        bar.barOnly = false
        let cover = measure(in: view, guideTop: guideTop, barOnly: barOnly)
        let height = cover.map { view.bounds.maxY - $0.top } ?? 0
        keyboardLog.debug("chat resync barOnly=\(barOnly, privacy: .public) guideTop=\(guideTop, privacy: .public) height=\(height, privacy: .public)")
        if cover == nil { bar.holdsOnGuide = false }
        return height
    }

    /// The controller's update: a keyboard it can carry is docked, so the
    /// guide reads it afresh once it lets go.
    func barDriven() {
        bar.heardFrame = nil
        bar.holdsOnGuide = false
    }

    /// Before `keyboardWillChangeFrame`'s guard: whoever moves this
    /// keyboard, it may be collapsing into the bar.
    func barWillChange(_ notification: Notification) {
        guard isActive else { return }
        rereadBar(after: notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25)
    }

    /// `keyboardWillChangeFrame` past its guard; true, always, as this
    /// takes the notification. Wherever along the bottom the keyboard is,
    /// the minimized bar floating over the edge too; one dragged up the
    /// screen covers nothing, as the layout guide reads it with
    /// `followsUndockedKeyboard` off.
    func barHandlesWill(_ frame: CGRect, duration: Double, in view: UIView) -> Bool {
        keyboardLog.debug("chat will end=\(String(describing: frame), privacy: .public) local=\(String(describing: self.barLocal(frame)), privacy: .public) undocked=\(String(describing: self.bar.undocked.frame(in: view)), privacy: .public)")
        let cover = KeyboardCover(bounds: view.bounds, safeBottom: view.safeAreaInsets.bottom, frame: barLocal(frame),
                                  undocked: bar.undocked.frame(in: view), undockedSeesBar: KeyboardFrames.shared.undockedSeesBar)
        let change = Change(transition: duration > 0 ? .keyboard(duration) : .immediate)
        notifiedMotionEnd = CACurrentMediaTime() + max(0, duration)
        // How far this notification's keyboard covers the view, for the
        // did-hide that a swipe back let go of undoes.
        notifiedHeight = cover.map { view.bounds.maxY - $0.top } ?? 0
        guard cover != nil || !barUp else {
            // The minimized bar says it goes, which it also says as it
            // swaps for its word suggestions and back while the person
            // types, the new frame right behind: it goes only if nothing
            // has come up meanwhile and the guide doesn't cover the screen.
            settleBar(after: max(0, duration), hidden: frame, change)
            return true
        }
        bar.heardFrame = frame
        bar.holdsOnGuide = false
        notified(height: notifiedHeight, change)
        return true
    }

    /// Before `keyboardDidHide`'s guard.
    func barDidHide() {
        if isActive { rereadBar(after: 0) }
    }

    /// `keyboardDidHide` past its guard: the minimized bar hides as it
    /// swaps for its suggestions too. A frame heard since, coming up, has
    /// it; a going already held lands in the keyboard's own time. True
    /// when this took the notification.
    func barHandlesHide(_ notification: Notification) -> Bool {
        guard barUp else { return false }
        if latestCovers || bar.settling == generation { return true }
        let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        settleBar(after: 0, hidden: frame, Change(transition: .immediate))
        return true
    }

    /// What the keyboard covers of `view` now: the frame heard, else the
    /// app's last, the guide, and the guide that sees the minimized bar.
    /// `barOnly` leaves out the guide and all but a bar remembered.
    private func measure(in view: UIView, guideTop: CGFloat, barOnly: Bool = false) -> KeyboardCover? {
        KeyboardCover(
            bounds: view.bounds, safeBottom: view.safeAreaInsets.bottom,
            frame: barOnly ? nil : bar.heardFrame.map(barLocal),
            remembered: barOnly || bar.heardFrame == nil ? KeyboardFrames.shared.screenFrame.map(barLocal) : nil,
            guideTop: barOnly ? nil : guideTop,
            undocked: bar.undocked.frame(in: view),
            undockedSeesBar: KeyboardFrames.shared.undockedSeesBar
        )
    }

    /// The guide that sees the minimized bar moved. The bar coming,
    /// changing or going moves the screen at once, a going only once
    /// nothing has replaced it (its swap for its suggestions while the
    /// person types). A docked keyboard is left to its notifications.
    @objc private func undockedMoved() {
        guard isActive, !isDriving, let view, view.window != nil else { return }
        let cover = measure(in: view, guideTop: view.keyboardLayoutGuide.layoutFrame.minY)
        let height = cover.map { view.bounds.maxY - $0.top } ?? 0
        keyboardLog.debug("chat undocked moved height=\(height, privacy: .public) was=\(self.height, privacy: .public)")
        let barCover = KeyboardCover.Metrics.barMaxCover
        guard abs(height - self.height) > 0.5, height <= barCover else { return }
        // Still on the docked keyboard, whose going hasn't landed: the
        // bar it collapsed into is read once it has.
        guard self.height <= barCover else { return rereadBar(after: 0.35) }
        if height > 0.5 {
            bar.holdsOnGuide = false
            notified(height: height, Change(transition: .immediate))
            return
        }
        generation &+= 1
        let generation = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.barSwapWait) { [weak self] in
            guard let self, self.isActive, self.generation == generation, !self.isDriving,
                  let view = self.view, view.window != nil,
                  self.measure(in: view, guideTop: view.keyboardLayoutGuide.layoutFrame.minY) == nil else { return }
            self.notified(height: 0, Change(transition: .immediate, finishes: true))
        }
    }

    /// The keyboard may have collapsed into the minimized bar (its
    /// minimize control), the bar's frame coming only after the docked
    /// keyboard's going: read the bar on the next turn of the run loop and
    /// again once `delay` has played, rising to it if it is up. Only the
    /// bar is taken; a docked keyboard is left to its notifications.
    private func rereadBar(after delay: TimeInterval) {
        let read: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.isActive, !self.isDriving, let view = self.view, view.window != nil else { return }
            let height = self.measure(in: view, guideTop: view.keyboardLayoutGuide.layoutFrame.minY)
                .map { view.bounds.maxY - $0.top } ?? 0
            let barCover = KeyboardCover.Metrics.barMaxCover
            guard height > 0.5, height <= barCover, self.height <= barCover, abs(height - self.height) > 0.5 else { return }
            keyboardLog.debug("chat bar reread height=\(height, privacy: .public) was=\(self.height, privacy: .public)")
            self.bar.holdsOnGuide = false
            self.notified(height: height, Change(transition: .immediate))
        }
        DispatchQueue.main.async(execute: read)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay) + 0.1, execute: read)
    }

    /// A frame in the screen's coordinates, in `view`: as UltraView's
    /// controller resolves it while it has the window, else through the
    /// window's screen.
    private func barLocal(_ screenFrame: CGRect) -> CGRect {
        dismissal?.resolvedKeyboardFrame(screenFrame) ?? view?.keyboardFrame(fromScreen: screenFrame) ?? screenFrame
    }

    /// The keyboard is the minimized bar, or a strip no taller.
    private var barUp: Bool {
        height > 0.5 && height <= KeyboardCover.Metrics.barMaxCover
    }

    /// The layout guide covers the screen: a keyboard is still up there,
    /// whatever its last notification said.
    private var guideCovers: Bool {
        guard let view else { return false }
        return view.bounds.maxY - view.keyboardLayoutGuide.layoutFrame.minY > view.safeAreaInsets.bottom + 0.5
    }

    /// The app's last keyboard frame covers the screen.
    private var latestCovers: Bool {
        guard let view, let frame = KeyboardFrames.shared.screenFrame else { return false }
        return KeyboardCover(bounds: view.bounds, safeBottom: view.safeAreaInsets.bottom, frame: barLocal(frame)) != nil
    }

    /// The bar goes, unless a notification brings a keyboard up first
    /// (it moves `generation`). While the guide still covers the screen,
    /// the guide has it, read on every layout until it lets go.
    private func settleBar(after delay: TimeInterval, hidden: CGRect?, _ change: Change) {
        generation &+= 1
        let generation = generation
        bar.settling = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + Self.barSwapWait) { [weak self] in
            guard let self, self.isActive, self.generation == generation, !self.isDriving,
                  let view = self.view, view.window != nil, !self.latestCovers else { return }
            if let hidden { self.bar.heardFrame = hidden }
            guard !self.guideCovers else {
                self.bar.holdsOnGuide = true
                self.resync = true
                view.setNeedsLayout()
                return
            }
            self.notified(height: 0, Change(transition: change.transition, finishes: true))
        }
    }

    /// The minimized bar's motion has played: the next layout reads it
    /// again, guide and all. A docked keyboard is left to its will.
    @objc private func keyboardDidChangeFrame(_ notification: Notification) {
        guard isActive, !isDriving, let view, view.window != nil,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let cover = KeyboardCover(bounds: view.bounds, safeBottom: view.safeAreaInsets.bottom, frame: barLocal(frame),
                                  undocked: bar.undocked.frame(in: view), undockedSeesBar: KeyboardFrames.shared.undockedSeesBar)
        let isBar = cover.map { view.bounds.maxY - $0.top <= KeyboardCover.Metrics.barMaxCover } ?? false
        // A docked keyboard is where its will said; the bar's going is
        // settled on its own (`settleBar`).
        guard isBar || (barUp && cover != nil) else { return }
        bar.heardFrame = frame
        resync = true
        view.setNeedsLayout()
    }
}
#endif
