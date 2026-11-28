#if canImport(UIKit)
import HappyCore
import UIKit

/// The call bar across the window's top (upstream's `CallBarView`) while
/// the relay voice is connecting or live. Its options button (after mute,
/// `CallBarView+Addons.swift`) opens the voice sheet, as the blue line
/// over the composer does; its mute and end buttons are the sheet's.
/// Elsewhere a tap scrolls to the top, as the status bar over most of it
/// does: that part's taps go to the system, never to the bar. It draws
/// only: `CallController` and its
/// engine stay idle, and while one of its calls shows the bar this leaves
/// the bar alone.
@MainActor
final class RelayCallBar {
    static let shared = RelayCallBar()

    /// The shell whose bar this shows; nil while it shows none.
    private weak var shell: ShellViewController?
    /// When the voice went live, for the bar's clock.
    private var since: Double?
    private var clock: Timer?
    private var observer: NSObjectProtocol?
    private var callObserver: NSObjectProtocol?

    private init() {}

    /// From `VoiceCoordinator`'s init, before its first state change.
    func install() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .voiceStateChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { RelayCallBar.shared.update() }
        }
        // An upstream call starting or ending: give the bar up or take it
        // back, once its own change is done.
        callObserver = NotificationCenter.default.addObserver(forName: CallController.stateDidChange, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { RelayCallBar.shared.update() } }
        }
    }

    private func update() {
        let voice = VoiceCoordinator.shared.state
        if case .active = voice {
            if since == nil { since = Date().timeIntervalSince1970 }
        } else {
            since = nil
        }
        let state = CallState.relay(voice, since: since ?? 0)
        // An upstream call holds the bar: not ours to draw or hide.
        guard !CallController.shared.state.isShown else {
            release()
            return
        }
        guard state.isShown else { return hide() }
        guard let shell = shell ?? Self.findShell() else { return }
        self.shell = shell
        let bar = shell.callBar
        bar.onTap = { RelayCallBar.shared.scrollToTop() }
        bar.onOptions = { RelayCallBar.shared.openOptions() }
        bar.onMute = { VoiceCoordinator.shared.toggleMute() }
        bar.onEnd = { VoiceCoordinator.shared.stop() }
        bar.apply(state, clock: clockText, animated: shell.callBarShown)
        if case .active(let activity, let muted, _) = state {
            bar.update(level: CallLevel.level(activity: activity, vad: 0.6, muted: muted))
        } else {
            bar.update(level: 0)
        }
        shell.setCallBarShown(true, animated: true)
        updateClock()
    }

    /// The voice sheet, as the blue line opens it, up from its strip.
    private func openOptions() {
        guard let shell else { return }
        var top: UIViewController = shell
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        VoiceCoordinator.shared.show(from: top)
        VoiceCoordinator.shared.expandSheet()
    }

    /// What a status bar tap does, for the bar's strip below the status
    /// bar: the largest scroll view showing on the top screen that scrolls
    /// to the top goes there.
    private func scrollToTop() {
        guard let shell, let window = shell.view.window else { return }
        var top: UIViewController = shell
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        var best: (view: UIScrollView, area: CGFloat)?
        func visit(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if let scroll = view as? UIScrollView, scroll.scrollsToTop {
                let shown = window.bounds.intersection(scroll.convert(scroll.bounds, to: window))
                let area = shown.isNull ? 0 : shown.width * shown.height
                if area > 0, area > (best?.area ?? 0) { best = (scroll, area) }
            }
            view.subviews.forEach(visit)
        }
        visit(top.view)
        guard let scroll = best?.view, scroll.delegate?.scrollViewShouldScrollToTop?(scroll) ?? true else { return }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: true)
    }

    private func hide() {
        guard let shell else { return release() }
        release()
        shell.setCallBarShown(false, animated: true)
    }

    /// Lets go of the bar without touching how it shows; an upstream
    /// call's own handlers stay.
    private func release() {
        shell?.callBar.onOptions = nil
        if let bar = shell?.callBar, !CallController.shared.state.isShown {
            bar.onTap = nil
            bar.onMute = nil
            bar.onEnd = nil
        }
        shell = nil
        clock?.invalidate()
        clock = nil
    }

    private var clockText: String? {
        guard let since else { return nil }
        return CallController.clock(seconds: Int(max(0, Date().timeIntervalSince1970 - since)))
    }

    private func updateClock() {
        guard since != nil else {
            clock?.invalidate()
            clock = nil
            return
        }
        guard clock == nil else { return }
        clock = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { RelayCallBar.shared.tick() }
        }
    }

    private func tick() {
        guard let shell, !CallController.shared.state.isShown else { return release() }
        let state = CallState.relay(VoiceCoordinator.shared.state, since: since ?? 0)
        guard case .active = state else { return }
        shell.callBar.apply(state, clock: clockText, animated: false)
    }

    /// The app's shell, the key window's root first; nil where the shell
    /// isn't the root.
    private static func findShell() -> ShellViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .sorted { ($0.activationState == .foregroundActive ? 0 : 1) < ($1.activationState == .foregroundActive ? 0 : 1) }
            .flatMap(\.windows)
        let ordered = windows.filter(\.isKeyWindow) + windows.filter { !$0.isKeyWindow }
        return ordered.lazy.compactMap { $0.rootViewController as? ShellViewController }.first
    }
}
#endif
