#if canImport(UIKit)
import HappyCore
import HappyLayout
import HappyStore
import ImageIO
import UIKit
import WebKit

/// A chat screen that floats a live browser: its transcript's chips find
/// the dock through the responder chain.
@MainActor
protocol LiveBrowserDockHosting: AnyObject {
    var liveBrowserDock: LiveBrowserDock? { get }
}

/// How a chat reaches its live browser: the computer's connection and the
/// workspace whose network holds the bridge.
struct LiveBrowserConnection: Sendable {
    let client: AgentClient
    let workspace: @Sendable () async throws -> String
}

/// One chat's live browser, built once for every kind of chat:
///
/// - the feed (`LiveBrowserFeed`) of the chat's own newest link, and no
///   other chat's;
/// - the red line on the composer's status row (`indicator`), whenever
///   that link hasn't ended;
/// - the floating player over the composer, opened from the line or a
///   chip, or on its own when the agent needs the person;
/// - the full screen, with Take control and Release control;
/// - the voice sheet, taken down to its strip while the player shows.
///
/// A Happy CLI chat also asks the bridge for its link by the session
/// (`lookUp(key:)`, `LiveBrowserChatWatch`) while it shows: what that
/// answers wins over the transcript's link, and its `live` decides the
/// red line. A browser asleep shows no line, and nothing reads its state
/// until something opens it.
///
/// A chat screen hands it its link (`update(link:)`), places the line
/// where its layout says (`indicator.place`), tells it where the card and
/// the status line are (`layoutPlayer`), carries `riders` on the keyboard
/// and says when it shows (`setOnScreen`). Nothing else.
@MainActor
final class LiveBrowserDock: NSObject {
    /// Posted (object: the dock) when its link, phase or frame changed.
    static let didChange = Notification.Name("happy.liveBrowserDock.didChange")

    private weak var host: UIViewController?
    /// The chat this dock is for: where the player was left is kept by it.
    let chatKey: String
    /// The chat's computer, read each time it is needed; a test hands in
    /// one of its own.
    var connect: @MainActor () -> LiveBrowserConnection?
    /// The chat's computer and workspace as `route` decided them.
    var routedConnection: LiveBrowserConnection?
    /// The keys `route` asks the bridge by, in order (tests, and the log).
    var routedKeys: [String] = []
    /// What `route` was last asked for, and its work while it decides.
    var routedFor: String?
    var routing: Task<Void, Never>?
    /// The last routing found no computer or no keys: decided again.
    var routedEmpty = false
    /// Since when the bridge has answered no link for the chat.
    var noLinkSince: ContinuousClock.Instant?
    /// Made to decide its own computer (`route(_:through:)`): no link is
    /// shown before it has.
    private(set) var routesItself = false
    /// The line came, went or changed its words, or the voice strip moved:
    /// the host lays out again (and measures the composer again).
    var onLayoutChange: (() -> Void)?

    private(set) var feed: LiveBrowserFeed?
    var link: LiveBrowserLink? { feed?.link }
    /// The newest link the chat's transcript holds.
    private var transcriptLink: LiveBrowserLink?
    /// The id of the chat's newest navigate as last seen, in memory only.
    /// The first, as the chat opens, is history: it changes nothing.
    private var seenNavigate: String?
    private var navigateKnown = false
    /// A new navigate's link, until the bridge next answers for the chat:
    /// its browser runs, as far as the line goes, so it shows as soon as
    /// the feed reads rather than after the lookup's next turn.
    private var navigated: LiveBrowserLink?
    /// The bridge's answer for this chat, asked while it shows.
    private(set) var chatWatch: LiveBrowserChatWatch?
    let indicator = LiveBrowserIndicatorView()
    private(set) var player: LiveBrowserPlayerView?
    private(set) var isOnScreen = false
    private var shownStatus: String?
    /// Yolo's words on the line as it last showed.
    private var shownYolo = false
    private var lastStatus: LiveBrowserState.Status?
    /// The approval the haptic last played for, so each plays once.
    private var askedApproval: String?
    /// The approval alert while it shows (the Review button where no bar
    /// can show): it goes once the approval does.
    private weak var approvalAlert: UIAlertController?
    private var approvalShown: String?
    /// The approval bar over the composer: the action the agent waits on,
    /// never a modal.
    let approvalBar = LiveBrowserApprovalBar()
    /// The bar's top while it shows over the composer: a bottom-corner
    /// player keeps above it.
    private var approvalBarTop: CGFloat?
    /// The approval a decision is on its way for: the bars hide it.
    private var deciding: String?
    /// What the chat's agent waits on the person for outside the browser
    /// (a question, a harness permission prompt, a timed wait), set by the
    /// chat as it changes: the full screen's wait bar says it.
    var chatWait: ChatWait? {
        didSet { if chatWait != oldValue { refresh() } }
    }
    /// The chat wait Dismiss hid: that one only, so the next shows.
    /// Nothing is answered by it.
    private var dismissedWait: String?
    /// What the full screen's wait bar was minimized for
    /// (`LiveBrowserWaitBar.Content.minimizeKey`): that content stays a
    /// pill; anything new shows the whole bar. Kept in memory only, and
    /// cleared as control is taken or handed back.
    private(set) var minimizedWait: String?
    /// The chat's wait unless Dismiss hid it.
    var shownChatWait: ChatWait? { chatWait.flatMap { $0.id == dismissedWait ? nil : $0 } }
    /// What Dismiss acts on now: the takeover, else the chat's wait; none
    /// while an approval waits (its own Deny answers it).
    var dismissable: LiveBrowserWaitBar.Content? {
        LiveBrowserWaitBar.content(state: feed?.phase.state, held: holdsControl, chatWait: shownChatWait, approvalBar: barApproval != nil)
    }
    /// The line's Dismiss as it last showed.
    private var shownDismiss = false
    /// The wait bar's Show: the chat shows what waits (its question, its
    /// permission prompt), once the full screen has gone.
    var onShowWait: (() -> Void)?
    var onPlayerOpens: (() -> Void)? // addons: the chat's one mini player slot (`DesktopDock`)
    var onPlayerMayAutoOpen: (() -> Bool)? // addons: false, a new browser shows only the chooser
    var chooser: UIMenu? { didSet { player?.chooser = chooser } } // addons: Browser or Desktop in the mini
    /// What yolo mode approved by itself that this dock has seen; nil
    /// before the first state, whose list is history and never shown.
    private var seenAutoApproved: Set<String>?
    private var corner: LiveBrowserDockLayout.Corner
    /// Big, across the chat's top; else small, at `corner`.
    private var big: Bool
    /// The picture width a grip was dragged to; nil is the preset.
    private var width: CGFloat?
    /// A grip's drag: the player's width as it began.
    private var gripStart: CGFloat?
    /// The limit the last width asked for was held at: its tick plays once.
    private var atLimit: CGFloat?
    private var placed: (card: CGRect, anchor: CGFloat)?
    /// The frame's aspect the player and full screen were last fitted to.
    private var fittedAspect: CGFloat?
    private weak var fullScreen: UINavigationController?
    private var busy = false
    /// This app took control (`POST /take`) and hasn't handed it back:
    /// Release stays offered while the bridge says user or takeover.
    private(set) var controlTaken = false
    private var takenAt: ContinuousClock.Instant?
    /// Release control is on its way (the button): leaving noVNC then
    /// sends no second one.
    private var releasing = false
    /// Control was handed back as noVNC went, once for each take.
    private var releasedOnLeave = false
    /// In the background a few seconds, noVNC goes and control with it.
    private var backgroundRelease: Task<Void, Never>?
    static let backgroundGrace: Duration = .seconds(5)

    init(host: UIViewController, chatKey: String, connect: @escaping @MainActor () -> LiveBrowserConnection?) {
        self.host = host
        self.chatKey = chatKey
        self.connect = connect
        let kept = Self.kept(chatKey, phone: Self.isPhone)
        corner = kept.corner
        big = kept.big
        width = kept.width
        super.init()
        DeviceSecretFlow.installRouter() // addons: device secret requests
        indicator.isHidden = true
        indicator.addAction(UIAction { [weak self] _ in self?.openPlayer() }, for: .touchUpInside)
        indicator.onDismiss = { [weak self] in self?.dismissWait() }
        approvalBar.onDecide = { [weak self] approval, approve in self?.decide(approval, approve: approve) }
        NotificationCenter.default.addObserver(self, selector: #selector(voiceSheetChanged), name: .voiceSheetChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appBackgrounded), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appForegrounded), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// A dock whose computer is what `route(_:through:)` decides.
    convenience init(host: UIViewController, chatKey: String) {
        self.init(host: host, chatKey: chatKey) { nil }
        connect = { [weak self] in self?.routedConnection }
        routesItself = true
    }

    // MARK: The host's part

    /// The chat's newest live link in its transcript, or nil. The bridge's
    /// answer by chat, when there is one, goes first.
    func update(link: LiveBrowserLink?) {
        transcriptLink = link
        // Its computer not yet decided: shown once it is, so the feed never
        // reads through another, or reads through none and stays unavailable.
        guard routing == nil, !(routesItself && routedFor == nil) else { return }
        follow()
    }

    /// Asks the bridge for the chat's link by `key` (`LiveBrowserLink.chatKey`)
    /// while the chat shows; nil stops asking. Called again once a computer
    /// to ask through is known.
    func lookUp(key: String?) {
        lookUp(keys: key.map { [$0] } ?? [])
    }

    /// `update(link:)`, with the chat's newest navigate once its transcript
    /// has loaded (`LiveBrowserNavigate`). One not seen before brings the
    /// red line up, never the player: its link is followed, and the bridge
    /// and the feed are asked now, not at their next turn.
    func update(link: LiveBrowserLink?, navigate: LiveBrowserNavigate?) {
        let fresh = navigateKnown && navigate != nil && navigate?.id != seenNavigate
        navigateKnown = true
        if let navigate { seenNavigate = navigate.id }
        // Only while a bridge lookup is, or will be, there to answer it.
        if fresh, chatWatch != nil || routing != nil || (routesItself && routedFor == nil) { navigated = navigate?.link }
        update(link: link)
        guard fresh else { return }
        LiveBrowserLog.info("live browser: the agent navigated; the line comes up")
        wake()
    }

    /// After a navigate: a feed that gave up on its browser is made anew,
    /// a resting one reads again, and the bridge is asked for the chat.
    private func wake() {
        guard routing == nil, !(routesItself && routedFor == nil) else { return }
        if let feed, feed.link.id == navigated?.id, feed.phase.isOver, feed.phase != .unavailable, !holdsControl {
            rebuildFeed(feed.link)
        }
        reconsiderFeed()
        retryBrowser()
    }

    /// `lookUp(key:)` by the first of `keys` that names a link, in order;
    /// none stops asking.
    func lookUp(keys: [String]) {
        if let watch = chatWatch, watch.keys == keys {
            watch.reconsider()
            return
        }
        chatWatch?.close()
        chatWatch = keys.isEmpty ? nil : LiveBrowserChatWatch(keys: keys) { [weak self] in self?.lookupTransport() }
        // No bridge to answer for the chat: no navigate waits on it.
        if chatWatch == nil { navigated = nil }
        chatWatch?.onChange = { [weak self] _ in self?.lookupChanged() }
        chatWatch?.onAnswer = { [weak self] _ in self?.answered() }
        chatWatch?.eager = player != nil
        chatWatch?.setVisible(isOnScreen)
        lookupChanged()
    }

    private func lookupChanged() {
        if chatWatch?.answer == .noLink { noLinkSince = noLinkSince ?? .now } else { noLinkSince = nil }
        follow()
        reconsiderFeed()
        refresh()
        openForNewBrowser()
    }

    /// The browser each chat's player last opened for on its own, by chat
    /// key, for this run of the app only (never stored): each new browser
    /// opens it once, and one the person closed stays closed.
    private static var shownStarts: [String: LiveBrowserStart] = [:]

    /// Tests: every chat as if no browser had been shown.
    static func forgetShownBrowsers() { shownStarts = [:] }

    /// A browser started for the chat (its first, a restart in the same
    /// link, one started while the chat was away) that this chat hasn't
    /// shown: the player opens, once for it, while the chat shows.
    private func openForNewBrowser() {
        guard isOnScreen, host?.viewIfLoaded != nil,
              let chat = chatWatch?.answer.chat, chat.running, chat.link == feed?.link,
              let start = chat.browserStart, start.isNewer(than: Self.shownStarts[chatKey]) else { return }
        Self.shownStarts[chatKey] = start
        guard onPlayerMayAutoOpen?() ?? true else { return } // addons: the desktop has the mini player
        LiveBrowserLog.info("live browser: a new browser for the chat; opening the player")
        openPlayer()
    }

    /// Each answer of the bridge's for the chat: a navigate waits on it no
    /// longer, and the bridge's word goes again.
    private func answered() {
        if navigated != nil {
            navigated = nil
            follow()
            reconsiderFeed()
            refresh()
        }
        checkInStep()
    }

    /// The bridge's answers in a row that disagreed with the line.
    private var outOfStep = 0

    /// After each answer: the bridge says a browser runs and the line
    /// doesn't show (or the other way round), twice in a row, so the
    /// feed reads again, or is made anew when it gave up on its link.
    private func checkInStep() {
        guard let feed, let chat = chatWatch?.answer.chat, chat.link == feed.link,
              chat.running != browserRuns else {
            outOfStep = 0
            return
        }
        outOfStep += 1
        guard outOfStep >= 2 else { return }
        outOfStep = 0
        LiveBrowserLog.info("live browser: indicator out of step, re-reading")
        if chat.running, !feed.phase.isResting, !holdsControl,
           feed.phase.isOver || feed.phase.state != nil {
            rebuildFeed(feed.link)
        } else {
            retryBrowser()
        }
    }

    /// The bridge's word on the feed's link wins over what the feed read:
    /// not running, it rests as asleep with its last page; running again,
    /// a resting feed reads again.
    private func settleFeed() {
        guard let feed, let chat = chatWatch?.answer.chat, chat.link == feed.link else { return }
        if !chat.running {
            // Navigated since that answer: it runs until the bridge says.
            guard navigated == nil else { return }
            var state = chat.state
            // Done or dead at the bridge is asleep here: the agent's next
            // browser call resumes it from the saved cookies and page.
            if state.ended { state.status = .watching }
            state.live = false
            if !holdsControl { feed.rest(state) }
        } else if feed.phase.isResting {
            feed.retry()
        } else if feed.phase.isOver, !holdsControl {
            // Done, then revived under the same id (a controller came
            // back): a feed that gave up on it never reads again.
            rebuildFeed(feed.link)
        }
    }

    /// Retry or Check again, from the player: reads again, and asks the
    /// bridge for the chat now.
    func retryBrowser() {
        // Asleep at the bridge: only the bridge can say otherwise.
        if !lookupSaysIdle { feed?.retry() }
        chatWatch?.checkNow()
        refresh()
    }

    /// The link to show: a navigate's the bridge hasn't answered since,
    /// else the bridge's for this chat, else the transcript's. The same
    /// browser at another origin is the one already shown.
    private func follow() {
        var link = chatWatch?.answer.chat?.link ?? transcriptLink
        if let navigated, navigated.id != link?.id {
            link = navigated.id == self.link?.id ? self.link : navigated
        }
        show(link: link)
        settleFeed()
    }

    /// The bridge says no browser runs for this link now (`live` false):
    /// no line, and the dock reads nothing, so the browser can sleep.
    private var lookupSaysIdle: Bool {
        guard navigated == nil, let chat = chatWatch?.answer.chat, chat.link == feed?.link else { return false }
        return !chat.running
    }

    private func reconsiderFeed() {
        feed?.set(self, visible: isOnScreen && !lookupSaysIdle)
    }

    /// A new link replaces the old one's feed, player and full screen.
    private func show(link: LiveBrowserLink?) {
        guard link != self.link else { return }
        rebuildFeed(link)
    }

    /// A fresh feed for `link`, the same one or not: the player, full
    /// screen and approvals go with the old feed.
    private func rebuildFeed(_ link: LiveBrowserLink?) {
        outOfStep = 0
        if let feed { releaseHeld(feed) }
        feed?.close()
        closePlayer(animated: false)
        dismissFullScreen(animated: false)
        lastStatus = nil
        askedApproval = nil
        deciding = nil
        seenAutoApproved = nil
        dismissApproval()
        controlTaken = false
        if let link {
            let feed = LiveBrowserFeed(link: link) { [weak self] in self?.makeTransport() }
            self.feed = feed
            feed.attach(self, visible: isOnScreen && !lookupSaysIdle) { [weak self] feed in self?.feedChanged(feed) }
        } else {
            feed = nil
        }
        refresh()
    }

    /// The chat shows, or not: nothing is read while it doesn't.
    func setOnScreen(_ onScreen: Bool) {
        guard onScreen != isOnScreen else { return }
        isOnScreen = onScreen
        chatWatch?.setVisible(onScreen)
        reconsiderFeed()
        if let player { feed?.set(player, visible: onScreen) }
        // Back on screen: a browser that started while the chat was away.
        if onScreen { openForNewBrowser() }
    }

    /// What rides the keyboard with the composer: the small player, at a
    /// bottom corner.
    var riders: [UIView] {
        let bar: [UIView] = approvalBarTop != nil ? [approvalBar] : []
        guard let player, !corner.isTop, !big else { return bar }
        return bar + [player]
    }

    /// How far the chat's content starts below the safe area's top: the
    /// big player's height and a gap while it shows, else 0.
    func topInset(in view: UIView) -> CGFloat {
        guard player != nil, big else { return 0 }
        let placed = placed ?? (view.bounds, view.bounds.height)
        return playerLayout(in: view, card: placed.card, anchor: placed.anchor).topInset
    }

    /// The line's words for the status row, nil while it doesn't show.
    /// "Live browser · Yolo mode enabled · Click to watch" while yolo is on.
    var indicatorText: String? { shownStatus.map { Strings.LiveBrowser.indicator($0, yolo: shownYolo) } }

    /// Where the player goes, in the host view's coordinates: the card's
    /// frame and the highest of the status line's top, the keyboard's.
    /// The voice strip's top is added here.
    func layoutPlayer(card: CGRect, anchor: CGFloat) {
        placed = (card, anchor)
        layoutApprovalBar(card: card, anchor: anchor)
        guard let player, let view = host?.viewIfLoaded, !player.isDragging else { return }
        if player.superview !== view { view.addSubview(player) }
        view.bringSubviewToFront(player)
        let layout = playerLayout(in: view, card: card, anchor: anchor)
        player.apply(layout)
    }

    /// The approval bar over the composer, on the status line (and the
    /// voice strip), while an approval waits or yolo's words show.
    private func layoutApprovalBar(card: CGRect, anchor: CGFloat) {
        guard let view = host?.viewIfLoaded else { return }
        guard approvalBar.hasContent else {
            approvalBarTop = nil
            return
        }
        if approvalBar.superview !== view { view.addSubview(approvalBar) }
        let strip = VoiceCoordinator.shared.sheetTop(in: view)
        let layout = LiveBrowserApprovalBarLayout(size: view.bounds.size, safeArea: LayoutInsets(view.safeAreaInsets),
                                                  place: .chat(card: card, anchor: LiveBrowserDockLayout.anchor(anchor, strip)))
        approvalBar.place(layout)
        approvalBarTop = layout.anchor(height: approvalBar.bounds.height, expanded: approvalBar.expanded)
    }

    private func playerLayout(in view: UIView, card: CGRect, anchor: CGFloat) -> LiveBrowserDockLayout {
        let strip = VoiceCoordinator.shared.sheetTop(in: view)
        return LiveBrowserDockLayout(.init(
            size: view.bounds.size, safeArea: LayoutInsets(view.safeAreaInsets), card: card,
            anchor: LiveBrowserDockLayout.anchor(anchor, strip, approvalBarTop), corner: corner, big: big, idiom: isPhone ? .phone : .pad,
            width: width, aspect: frameAspect
        ))
    }

    /// An iPhone, not an iPad and not the app on a Mac: full screen's
    /// strip and picture-only page, and big the whole width. Read from
    /// the device, never a view's traits: those are unspecified until the
    /// view is in a window, which read as an iPad's.
    static var isPhone: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && !ProcessInfo.processInfo.isiOSAppOnMac
    }

    var isPhone: Bool { Self.isPhone }

    /// The live picture's width over its height, read from the newest
    /// frame's header; nil before the first.
    var frameAspect: CGFloat? {
        guard let bytes = feed?.frame else { return nil }
        if let aspectOf, aspectOf.count == bytes.count, aspectOf.prefix == bytes.prefix(64) { return aspectOf.aspect }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let aspect = CGFloat(width / height)
        aspectOf = (bytes.count, bytes.prefix(64), aspect)
        return aspect
    }
    private var aspectOf: (count: Int, prefix: Data, aspect: CGFloat)?

    // MARK: The feed

    private func makeTransport() -> LiveBrowserTransport? {
        guard let connection = connect() else { return RefusedLiveBrowserTransport() }
        return BrowserFetcher(client: connection.client, workspace: connection.workspace)
    }

    /// The lookup waits for a computer rather than be refused.
    private func lookupTransport() -> LiveBrowserTransport? {
        guard let connection = connect() else { return nil }
        return BrowserFetcher(client: connection.client, workspace: connection.workspace)
    }

    private func feedChanged(_ feed: LiveBrowserFeed) {
        guard feed === self.feed else { return }
        let status = feed.phase.state?.status
        // Asked for: the player comes up on its own, once each time.
        if status == .takeover, lastStatus != .takeover, isOnScreen { openPlayer() }
        lastStatus = status
        // An action waits on the person's yes: the bar asks, with no
        // modal and no player opened; a light tap, once each.
        let approval = feed.phase.state?.pendingApproval
        if approval?.id != approvalShown { dismissApproval() }
        if approval?.id != deciding { deciding = nil }
        if let approval, approval.id != askedApproval, isOnScreen || fullScreen != nil {
            askedApproval = approval.id
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        if let state = feed.phase.state { noticeAutoApproved(state) }
        // The bridge let the person go (the agent took it back, or the link
        // ended): a noVNC page still up is driving nothing.
        // A read sent before `/take` can still answer watching: not for a
        // moment after it.
        let settled = takenAt.map { ContinuousClock.now - $0 > .seconds(2) } ?? true
        if (status == .watching && settled) || feed.phase.isOver {
            controlTaken = false
            dropNoVNC()
        }
        // Connecting too long: the bridge is asked whether it sleeps.
        if feed.phase == .notResponding { chatWatch?.checkNow() }
        refresh()
        refit()
    }

    /// A frame of another shape (the bridge's geometry changed): the
    /// player, kept size and all, and a phone's full-screen picture
    /// re-fit to it, so the picture shows whole with no bars.
    private func refit() {
        guard let aspect = frameAspect, aspect != fittedAspect else { return }
        fittedAspect = aspect
        if let placed { layoutPlayer(card: placed.card, anchor: placed.anchor) }
        // Big's height moves the chat's content under it.
        if player != nil, big { onLayoutChange?() }
        fullScreen?.viewControllers.forEach { $0.viewIfLoaded?.setNeedsLayout() }
    }

    /// The line's status, nil while it hides: the link ended or expired.
    static func status(_ phase: LiveBrowserFeed.Phase) -> String? {
        switch phase {
        case .connecting, .unreachable: Strings.LiveBrowser.connecting
        case .dormant: Strings.LiveBrowser.asleepStatus
        case .notResponding: Strings.LiveBrowser.notRespondingStatus
        case .live(let state):
            if state.ended { nil }
            else if state.pendingApproval != nil { Strings.LiveBrowser.needsApproval }
            else if state.asleep { Strings.LiveBrowser.asleepStatus }
            else if state.starting, state.status == .watching { Strings.LiveBrowser.starting }
            else { Strings.LiveBrowser.status(state.status) }
        case .unavailable: Strings.LiveBrowser.unavailableStatus
        case .ended, .expired: nil
        }
    }

    /// Whether the red line may show: only once the bridge answered that a
    /// browser runs for the link (its state, and its lookup when asked),
    /// never while connecting, asleep, dead, done or not responding.
    private var lineShows: Bool { browserRuns }

    /// The bridge says a browser runs for the chat's link: the red line,
    /// and the chip's red dot.
    var browserRuns: Bool {
        !lookupSaysIdle && feed?.phase.isRunning == true
    }

    /// The line's status: Watching only while the picture shows (the
    /// player or full screen), else Click to watch.
    private func lineStatus(_ phase: LiveBrowserFeed.Phase) -> String? {
        let status = Self.status(phase)
        // A full screen pulled down is gone before `fullScreen` lets go.
        let fullScreenShows = fullScreen.map { $0.presentingViewController != nil || $0.isBeingPresented } ?? false
        guard status == Strings.LiveBrowser.watching, player == nil, !fullScreenShows else { return status }
        return Strings.LiveBrowser.clickToWatch
    }

    private func refresh() {
        let status = lineShows ? feed.flatMap { lineStatus($0.phase) } : nil
        let yolo = status != nil && yoloOn
        let dismiss = status != nil && dismissable != nil
        let changed = status != shownStatus || yolo != shownYolo || dismiss != shownDismiss
        shownStatus = status
        shownYolo = yolo
        shownDismiss = dismiss
        indicator.showsDismiss = dismiss
        indicator.text = indicatorText
        indicator.isHidden = status == nil
        if let feed { player?.show(feed) }
        if status == nil, feed?.phase.isOver == true, player != nil, feed?.phase != .unavailable { closePlayer(animated: true) }
        let barShowed = approvalBar.hasContent
        approvalBar.show(barApproval)
        if approvalBar.hasContent != barShowed { changedBar() }
        updateFullScreen()
        NotificationCenter.default.post(name: Self.didChange, object: self)
        if changed { onLayoutChange?() }
    }

    /// Each full-screen page shows the state, and what waits, again.
    private func updateFullScreen() {
        for controller in fullScreen?.viewControllers ?? [] { (controller as? LiveBrowserFullScreenItems)?.update(feed?.phase.state, held: holdsControl) }
    }

    @objc private func voiceSheetChanged() {
        guard player != nil else { return }
        onLayoutChange?()
    }

    // MARK: The player

    /// From the line, a chip, or the agent asking: the player over the
    /// composer, the voice sheet down to its strip.
    func openPlayer() {
        guard let feed, host?.viewIfLoaded != nil else { return }
        VoiceCoordinator.shared.minimizeSheet()
        onPlayerOpens?() // addons
        chatWatch?.eager = true
        if let player {
            player.pulse()
            freshen(feed)
            return
        }
        let player = LiveBrowserPlayerView()
        self.player = player
        player.big = big
        player.chooser = chooser // addons
        player.onClose = { [weak self] in self?.closePlayer(animated: true) }
        player.onFullScreen = { [weak self] in self?.presentFullScreen(taking: false) }
        player.onResize = { [weak self] in self?.resize() }
        player.onAction = { [weak self] in self?.playerAction() }
        player.holdsControl = { [weak self] in self?.holdsControl ?? false }
        player.onEnd = { [weak self, weak player] in self?.confirmEnd(from: player?.menuButton) }
        player.onSleep = { [weak self] in self?.sleep() }
        player.yoloOn = { [weak self] in self?.yoloOn ?? false }
        player.onYolo = { [weak self] in
            guard let self else { return }
            self.setYolo(!self.yoloOn)
        }
        player.onTap = { [weak self] in self?.tappedPicture() }
        player.onDrop = { [weak self] center in self?.drop(at: center) }
        player.onGrip = { [weak self] corner, state, translation in self?.grip(corner, state, translation) }
        player.onGripStep = { [weak self] step in self?.step(step) }
        feed.attach(player, visible: isOnScreen, frames: true, fast: true) { [weak player] feed in player?.show(feed) }
        // Shown again after X: a poll that stalled starts over.
        freshen(feed)
        player.show(feed)
        if let view = host?.viewIfLoaded { view.addSubview(player) }
        if let placed { layoutPlayer(card: placed.card, anchor: placed.anchor) }
        player.appear()
        onLayoutChange?()
        refresh()
    }

    /// The player opened, or was asked for again: the bridge is asked for
    /// the chat now, rather than its last answer (asleep, maybe 30 s old)
    /// kept; a feed that stopped responding reads again; and a poll with
    /// no picture yet starts over.
    private func freshen(_ feed: LiveBrowserFeed) {
        chatWatch?.checkNow()
        if feed.phase == .notResponding, !lookupSaysIdle { feed.retry() } else { feed.pollNow() }
    }

    /// The player goes; the line stays while the link is live.
    func closePlayer(animated: Bool) {
        guard let player else { return }
        self.player = nil
        chatWatch?.eager = false
        feed?.detach(player)
        player.disappear(animated: animated)
        onLayoutChange?()
        refresh()
    }

    /// A chip's tap: its link's player, if it is still the chat's.
    func open(_ link: LiveBrowserLink) {
        // The same browser at another origin is the same browser.
        guard link.id == self.link?.id else { return }
        openPlayer()
    }

    /// The picture tapped: as ⇲ (small to big in the chat, big back to
    /// small). A player too narrow to show the full-screen button opens
    /// full screen instead.
    private func tappedPicture() {
        if player != nil, let placed, let view = host?.viewIfLoaded,
           playerLayout(in: view, card: placed.card, anchor: placed.anchor).fullScreen == nil {
            presentFullScreen(taking: false)
        } else {
            resize()
        }
    }

    /// ⇲ and the picture's tap snap to the other preset, the dragged size
    /// dropped.
    private func resize() {
        big.toggle()
        width = nil
        keep()
        player?.big = big
        if let player { feed?.set(player, fast: true) }
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
            if let placed = self.placed { self.layoutPlayer(card: placed.card, anchor: placed.anchor) }
            self.player?.layoutIfNeeded()
        }
        // The big player moves the chat's content under it.
        onLayoutChange?()
    }

    /// A grip dragged: the size follows the hand along the frame's
    /// aspect, held to the limits (a tick on reaching one), laid out as it
    /// goes with the chat following big's height. The feed is left alone;
    /// the size is kept for the chat when the hand lets go.
    private func grip(_ grip: LiveBrowserDockLayout.Corner, _ state: UIGestureRecognizer.State, _ translation: CGPoint) {
        guard let player, let placed, let view = host?.viewIfLoaded else { return }
        let layout = playerLayout(in: view, card: placed.card, anchor: placed.anchor)
        switch state {
        case .began:
            gripStart = layout.frame.width
            atLimit = nil
            Haptics.prepare(.limit)
            player.isResizing = true
        case .changed:
            guard let start = gripStart else { return }
            resize(to: layout.width(dragging: grip, from: start, by: translation), in: layout)
        case .ended, .cancelled, .failed:
            guard gripStart != nil else { return }
            gripStart = nil
            player.isResizing = false
            keep()
            layoutPlayer(card: placed.card, anchor: placed.anchor)
        default: break
        }
    }

    /// VoiceOver's increment or decrement of the grip: a step wider or
    /// narrower, kept at once.
    private func step(_ step: Int) {
        guard player != nil, let placed, let view = host?.viewIfLoaded else { return }
        let layout = playerLayout(in: view, card: placed.card, anchor: placed.anchor)
        atLimit = nil
        resize(to: layout.frame.width + CGFloat(step) * LiveBrowserDockLayout.Metrics.resizeStep, in: layout)
        keep()
    }

    private func resize(to wanted: CGFloat, in layout: LiveBrowserDockLayout) {
        guard let placed else { return }
        let limited = layout.clamp(wanted)
        let limits = layout.limits
        let hit: CGFloat? = wanted <= limits.lowerBound ? limits.lowerBound : wanted >= limits.upperBound ? limits.upperBound : nil
        if let hit, hit != atLimit { Haptics.play(.limit) }
        atLimit = hit
        guard limited.rounded() != layout.frame.width else { return }
        width = limited.rounded()
        UIView.performWithoutAnimation { layoutPlayer(card: placed.card, anchor: placed.anchor) }
        // Big's height moves the chat's content under it.
        if big { onLayoutChange?() }
    }

    private func drop(at center: CGPoint) {
        guard let view = host?.viewIfLoaded else { return }
        corner = LiveBrowserDockLayout.corner(nearest: center, in: view.bounds.size)
        keep()
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.4) {
            if let placed = self.placed { self.layoutPlayer(card: placed.card, anchor: placed.anchor) }
        }
        onLayoutChange?()
    }

    /// The footer's button: Release while the person has the browser,
    /// else Take over, which takes it and opens it full screen.
    private func playerAction() {
        if let approval = feed?.phase.state?.pendingApproval {
            // The bar over the composer asks; where none shows, the alert.
            if approvalBar.window != nil, approvalBarTop != nil, approval == approvalBar.approval { approvalBar.pulse() }
            else { askApproval(approval) }
        }
        else if feed?.phase.isResting == true { retryBrowser() }
        else if holdsControl { release() }
        else { presentFullScreen(taking: true) }
    }

    /// The noVNC page's bar: moves the page (`POST /nav`).
    func navigate(_ action: LiveBrowserNavigation) async -> Result<LiveBrowserNavResult, LiveBrowserNavFailure> {
        guard let feed else { return .failure(LiveBrowserNavFailure(BrowserError.unavailable)) }
        do {
            return .success(try await feed.navigate(action))
        } catch {
            return .failure(LiveBrowserNavFailure(error))
        }
    }

    /// Whether Release is what's offered: the person has the browser, or
    /// the agent asks for them while this app still holds it.
    var holdsControl: Bool {
        switch feed?.phase.state?.status {
        case .user: true
        case .takeover: controlTaken
        default: false
        }
    }

    // MARK: Full screen

    /// The live page full screen over everything, the voice sheet
    /// included; `taking`, control taken first and noVNC opened.
    func presentFullScreen(taking: Bool) {
        guard let feed, !busy else { return }
        guard let connection = connect() else { return alert(Strings.LiveBrowser.title, Strings.LiveBrowser.unavailable) }
        busy = true
        player?.isBusy = true
        // At the origin the feed reads it from: the one the chat's computer reaches.
        let link = feed.activeLink
        Task { [weak self] in
            do {
                let workspace = try await connection.workspace()
                let page = try await BrowserPage.workspace(client: connection.client, url: link.url, workspaceID: workspace)
                guard let self else { return }
                self.busy = false
                self.player?.isBusy = false
                guard self.feed === feed else { return }
                let browser = BrowserViewController(url: link.url, page: page, extraItems: [])
                // The page's own footer (Take control, Release, Sleep)
                // goes everywhere: the header has them. A phone's page
                // header goes too, and the picture has the page; an iPad's
                // and the Mac's keep it, the page's title and address.
                if self.isPhone { browser.configure = { Self.pictureOnly(in: $0) } }
                else { browser.configure = { Self.withoutFooter(in: $0) } }
                let live = LiveBrowserFullScreenItems(dock: self, browser: browser, noVNC: false)
                self.present(live.browser, items: live)
                if taking { self.take(connection: connection, workspace: workspace) }
            } catch {
                guard let self else { return }
                self.busy = false
                self.player?.isBusy = false
                self.alert(Strings.LiveBrowser.title, Strings.LiveBrowser.unreachable)
            }
        }
    }

    private func present(_ browser: BrowserViewController, items: LiveBrowserFullScreenItems) {
        guard let host, host.viewIfLoaded?.window != nil else { return }
        let navigation = UINavigationController(rootViewController: items)
        HeaderBar.apply(to: navigation.navigationBar)
        navigation.modalPresentationStyle = .fullScreen
        if let player {
            // Never pulled down or pinched closed while noVNC has the
            // touches: a two-finger drag there is the page's.
            let options = UIViewController.Transition.ZoomOptions()
            options.interactiveDismissShouldBegin = { [weak self] _ in self?.allowsInteractiveDismiss ?? true }
            navigation.preferredTransition = .zoom(options: options) { [weak player] _ in player }
        }
        fullScreen = navigation
        // The chat under it disappears, and with it the dock's reading: the
        // full screen reads the state itself, so a change under noVNC shows.
        feed?.attach(navigation, visible: true) { _ in }
        var presenter: UIViewController = host
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        presenter.present(navigation, animated: true)
        items.update(feed?.phase.state, held: holdsControl)
        refresh()
    }

    private func dismissFullScreen(animated: Bool) {
        guard let fullScreen else { return }
        // Minimize, End, the chat closing: noVNC goes with the full
        // screen, and control with it, said here rather than left to the
        // page's disappearing.
        if noVNCPage != nil { releaseHeld() }
        self.fullScreen = nil
        feed?.detach(fullScreen)
        // The chat shows again: said here too, not only by its
        // appearance, which a zoom back to the player can leave unsaid,
        // and the player's reading with it.
        fullScreen.dismiss(animated: animated) { [weak self] in self?.hostShows() }
        refresh()
    }

    /// The full screen went, however it went (pulled down, pinched
    /// closed): the line says Click to watch again.
    func fullScreenLeft() {
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// The chat is on screen when its view is in a window again.
    private func hostShows() {
        guard let view = host?.viewIfLoaded, view.window != nil else { return }
        setOnScreen(true)
        feed?.kick()
    }

    /// The full screen may be pulled down or pinched closed: not while
    /// noVNC is on it.
    var allowsInteractiveDismiss: Bool { noVNCPage == nil }

    /// The noVNC page on top of the full screen, while there is one.
    var noVNCPage: LiveBrowserFullScreenItems? {
        (fullScreen?.viewControllers.last as? LiveBrowserFullScreenItems).flatMap { $0.isNoVNC ? $0 : nil }
    }

    /// noVNC went away (released, disconnected, failed, or the bridge
    /// moved on): its page and tunnel go, and the live frame view shows
    /// again with the controls for the state now.
    func dropNoVNC() {
        guard let fullScreen, let noVNC = noVNCPage else { return }
        noVNC.browser?.close()
        noVNC.viewer?.stop()
        guard let frame = fullScreen.viewControllers.first(where: { ($0 as? LiveBrowserFullScreenItems)?.isNoVNC == false }) else {
            return minimize()
        }
        fullScreen.popToViewController(frame, animated: true)
        (frame as? LiveBrowserFullScreenItems)?.update(feed?.phase.state, held: holdsControl)
    }

    // MARK: Control only while noVNC shows

    /// The noVNC screen went, whatever took it (Minimize, the full screen
    /// dismissed, popped, dropped): control works only there, so it is
    /// handed back.
    func noVNCLeft() {
        releaseHeld()
    }

    /// The chat closed: control held through it goes back, and its full
    /// screen with it.
    func hostClosed() {
        releaseHeld()
        dismissFullScreen(animated: false)
    }

    /// `POST /release` for `feed`'s link, through its own transport, once
    /// for each take, and not while Release control is already on its way.
    private func releaseHeld(_ feed: LiveBrowserFeed? = nil) {
        guard let feed = feed ?? self.feed, feed === self.feed, !releasedOnLeave, !releasing,
              controlTaken || feed.phase.state?.status == .user else { return }
        releasedOnLeave = true
        controlTaken = false
        Task { [weak self] in
            try? await feed.release()
            guard let self, self.feed === feed else { return }
            self.refresh()
        }
        refresh()
    }

    @objc private func appBackgrounded() {
        backgroundRelease?.cancel()
        guard noVNCPage != nil, holdsControl else { return }
        backgroundRelease = Task { [weak self] in
            try? await Task.sleep(for: Self.backgroundGrace)
            guard !Task.isCancelled, let self, UIApplication.shared.applicationState == .background else { return }
            self.releaseHeld()
            self.dropNoVNC()
        }
    }

    @objc private func appForegrounded() {
        backgroundRelease?.cancel()
        backgroundRelease = nil
        // Back from the background: the bridge is asked now, and a feed
        // that gave up while it says running reads again.
        chatWatch?.checkNow()
        guard let feed, let chat = chatWatch?.answer.chat, chat.link == feed.link, chat.running, !holdsControl else { return }
        if feed.phase.isOver { rebuildFeed(feed.link) }
        else if feed.phase == .notResponding { feed.retry() }
    }

    /// Take control (`POST /take`), then drive the browser in noVNC, at
    /// the address the bridge answered with.
    func take(connection: LiveBrowserConnection? = nil, workspace: String? = nil) {
        guard let feed, !busy else { return }
        guard let connection = connection ?? connect() else { return alert(Strings.LiveBrowser.takeFailed, Strings.LiveBrowser.unavailable) }
        busy = true
        // An asleep browser takes a few seconds to wake (`/take` 202): the
        // feed says starting meanwhile.
        player?.isBusy = true
        Task { [weak self] in
            do {
                let take = try await feed.take()
                guard let self else { return }
                self.player?.isBusy = false
                defer { self.busy = false }
                guard self.feed === feed else { return }
                self.controlTaken = true
                self.minimizedWait = nil
                self.takenAt = .now
                self.releasedOnLeave = false
                // Left before `/take` answered: control is no good without
                // noVNC, so it goes straight back.
                guard self.fullScreen != nil else { self.releaseHeld(feed); return self.refresh() }
                if let url = take.novncURL, self.fullScreen != nil, self.noVNCPage == nil {
                    let id: String
                    if let workspace { id = workspace } else { id = try await connection.workspace() }
                    let place = ControlPlace(url: url, client: connection.client, workspaceID: id)
                    self.controlPlace = place
                    let items = try await self.controlPage(place, native: !LiveBrowserViewerSetting.usesWebViewer)
                    if self.fullScreen != nil, self.noVNCPage == nil {
                        self.fullScreen?.pushViewController(items, animated: true)
                        items.update(feed.phase.state, held: self.holdsControl)
                    }
                }
                self.refresh()
            } catch {
                guard let self else { return }
                self.busy = false
                self.player?.isBusy = false
                self.alert(Strings.LiveBrowser.takeFailed, Strings.LiveBrowser.unreachable)
            }
        }
    }

    /// Where control's page connects: the address `/take` answered, and
    /// the computer and workspace it goes through.
    struct ControlPlace {
        let url: URL
        let client: AgentClient
        let workspaceID: String
    }
    /// The last take's, for switching viewers while it is held.
    private var controlPlace: ControlPlace?

    /// Control's page: the native viewer when asked for and the address
    /// is one it can reach, noVNC's web page else.
    private func controlPage(_ place: ControlPlace, native: Bool) async throws -> LiveBrowserFullScreenItems {
        if native, let target = LiveBrowserVNCTarget(novncURL: place.url) {
            let client = place.client, workspaceID = place.workspaceID
            let viewer = LiveBrowserVNCController(target: target) {
                try await client.liveBrowserVNC(target, workspaceID: workspaceID)
            }
            viewer.onGiveUp = { [weak self] in self?.dropNoVNC() }
            viewer.onUseWebViewer = { [weak self] in self?.switchViewer(native: false) }
            // Just after a tap: did the click put the page's focus in a field?
            viewer.readFocus = { [weak self] in
                guard let feed = self?.feed, let state = try? await feed.readState() else { return nil }
                return state.editableFocused
            }
            installSecrets(on: viewer) // addons: device secret key button, taint and paste guard
            return LiveBrowserFullScreenItems(dock: self, viewer: viewer)
        }
        let url = isPhone ? Self.scaledNoVNC(place.url) : place.url
        let page = try await BrowserPage.workspace(client: place.client, url: url, workspaceID: place.workspaceID)
        let browser = BrowserViewController(url: url, page: page, extraItems: [])
        browser.isRemoteScreen = true
        let watch = LiveBrowserNoVNCWatch()
        watch.disconnected = { [weak self] in self?.dropNoVNC() }
        browser.configure = { watch.install(in: $0) }
        browser.onFailure = { [weak self] _ in self?.dropNoVNC() }
        return LiveBrowserFullScreenItems(dock: self, browser: browser, noVNC: true)
    }

    /// The live page as its picture alone, edge to edge: no header, no
    /// footer, no margins. Set through the CSS object model, which the
    /// page's nonce-only `style-src` leaves alone (a `<style>` added here
    /// would be refused). The page's own approval card and its "needs
    /// you" note go too: the native bar asks, under the picture, and the
    /// header says the status; in the page they pushed the picture out of
    /// sight.
    nonisolated static let pictureOnlySource = """
    (function () {
      var set = function (selector, styles) {
        var element = document.querySelector(selector);
        if (!element) { return; }
        for (var name in styles) { element.style.setProperty(name, styles[name], 'important'); }
      };
      set('header', { display: 'none' });
      set('footer', { display: 'none' });
      set('main', { padding: '0' });
      set('#box', { border: '0', 'border-radius': '0', 'max-width': 'none', 'min-height': '0',
                    'max-height': '100dvh' });
      set('#approval', { display: 'none' });
      set('#reason', { display: 'none' });
      set('#yolo-row', { display: 'none' });
    })();
    """

    static func pictureOnly(in configuration: WKWebViewConfiguration) {
        configuration.userContentController.addUserScript(
            WKUserScript(source: pictureOnlySource, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    /// The live page without its footer (Take control, Release, Sleep)
    /// or its yolo row, which the full screen's header has, nor its approval card and
    /// "needs you" note (the native bar asks); the rest as the page lays
    /// it out. Set as `pictureOnlySource` sets it.
    nonisolated static let withoutFooterSource = """
    (function () {
      ['footer', '#approval', '#reason', '#yolo-row'].forEach(function (selector) {
        var element = document.querySelector(selector);
        if (element) { element.style.setProperty('display', 'none', 'important'); }
      });
    })();
    """

    static func withoutFooter(in configuration: WKWebViewConfiguration) {
        configuration.userContentController.addUserScript(
            WKUserScript(source: withoutFooterSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    /// noVNC's page scaling the remote screen to fit, never asking it to
    /// take the phone's size: `resize=remote` becomes `resize=scale`. The
    /// bridge already sends `scale`; an older pod's `remote` would leave
    /// x11vnc's fixed 1920x1200 unscaled and cut off.
    static func scaledNoVNC(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, items.contains(where: { $0.name == "resize" && $0.value == "remote" }) else { return url }
        parts.queryItems = items.map { $0.name == "resize" ? URLQueryItem(name: "resize", value: "scale") : $0 }
        return parts.url ?? url
    }

    /// The other viewer in place of the one showing, control kept: the
    /// choice is remembered on this device.
    func switchViewer(native: Bool) {
        guard let place = controlPlace, let old = noVNCPage, holdsControl else { return }
        LiveBrowserViewerSetting.usesWebViewer = !native
        Task { [weak self] in
            guard let self, let items = try? await self.controlPage(place, native: native),
                  let fullScreen = self.fullScreen, self.noVNCPage === old else { return }
            old.swappedOut = true
            old.browser?.close()
            old.viewer?.stop()
            var stack = fullScreen.viewControllers
            stack.removeLast()
            stack.append(items)
            fullScreen.setViewControllers(stack, animated: false)
            items.update(self.feed?.phase.state, held: self.holdsControl)
        }
    }

    /// Release control (`POST /release`): the agent drives again, and a
    /// noVNC page goes, back to the live frame view.
    func release() {
        guard let feed, !busy else { return }
        busy = true
        releasing = true
        player?.isBusy = true
        Task { [weak self] in
            do {
                try await feed.release()
                guard let self else { return }
                self.busy = false
                self.releasing = false
                self.player?.isBusy = false
                guard self.feed === feed else { return }
                self.controlTaken = false
                self.minimizedWait = nil
                self.dropNoVNC()
                self.refresh()
            } catch {
                guard let self else { return }
                self.busy = false
                self.releasing = false
                self.player?.isBusy = false
                self.alert(Strings.LiveBrowser.releaseFailed, Strings.LiveBrowser.unreachable)
            }
        }
    }

    /// End browser, asked about first: an action sheet from `source` (a
    /// bar button item or a view).
    func confirmEnd(from source: AnyObject?) {
        guard let host, feed?.phase.isOver == false else { return }
        var presenter: UIViewController = host
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        let sheet = UIAlertController(title: Strings.LiveBrowser.endConfirm, message: Strings.LiveBrowser.endConfirmDetail, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: Strings.LiveBrowser.endBrowser, style: .destructive) { [weak self] _ in self?.end() })
        sheet.addAction(UIAlertAction(title: Strings.LiveBrowser.cancel, style: .cancel))
        if let popover = sheet.popoverPresentationController {
            if let item = source as? UIBarButtonItem {
                popover.sourceItem = item
            } else if let view = source as? UIView, view.window != nil {
                popover.sourceView = view
                popover.sourceRect = view.bounds
            } else {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
        }
        presenter.present(sheet, animated: true)
    }

    /// Ends the browser (`POST /end`): its session closes and the agent is
    /// told the person ended it. The full screen goes; the line and the
    /// player fade as they do for any ended browser.
    func end() {
        guard let feed, !busy else { return }
        busy = true
        player?.isBusy = true
        Task { [weak self] in
            do {
                try await feed.end()
                guard let self else { return }
                self.busy = false
                self.player?.isBusy = false
                guard self.feed === feed else { return }
                self.controlTaken = false
                self.dismissFullScreen(animated: true)
                self.refresh()
            } catch {
                guard let self else { return }
                self.busy = false
                self.player?.isBusy = false
                self.alert(Strings.LiveBrowser.endFailed, Strings.LiveBrowser.unreachable)
            }
        }
    }

    /// Puts the browser to sleep (`POST /sleep`), with no question: the
    /// logins and the page are kept, and the agent's next call or Take
    /// control wakes it where it was. Control goes back to the agent; the
    /// full screen goes, and the player shows it asleep.
    func sleep() {
        guard let feed, !busy, !feed.phase.isOver else { return }
        busy = true
        player?.isBusy = true
        Task { [weak self] in
            do {
                try await feed.sleep()
                guard let self else { return }
                self.busy = false
                self.player?.isBusy = false
                guard self.feed === feed else { return }
                self.controlTaken = false
                self.dismissFullScreen(animated: true)
                self.refresh()
            } catch {
                guard let self else { return }
                self.busy = false
                self.player?.isBusy = false
                let refused = error as? BrowserError == .upstream(404) || error as? BrowserError == .upstream(409)
                self.alert(Strings.LiveBrowser.sleepFailed, refused ? Strings.LiveBrowser.sleepRefused : Strings.LiveBrowser.unreachable)
            }
        }
    }

    /// Back to the player.
    func minimize() {
        if player == nil { openPlayer() }
        dismissFullScreen(animated: true)
    }

    /// The wait bar's button: Take or Release control for the browser's
    /// own wait; for the chat's, the full screen goes and the chat shows
    /// where it is answered.
    func waitAction(_ content: LiveBrowserWaitBar.Content) {
        switch content {
        case .takeover(_, let held): if held { release() } else { take() }
        case .chat(let wait):
            guard wait.answeredInChat else { return }
            if player == nil { openPlayer() }
            dismissFullScreen(animated: true)
            DispatchQueue.main.async { [weak self] in self?.onShowWait?() }
        }
    }

    /// The wait bar's chevron: this content folds to the pill. Nothing is
    /// answered, and control is never handed back by it.
    func minimizeWait(_ content: LiveBrowserWaitBar.Content) {
        minimizedWait = content.minimizeKey
        updateFullScreen()
    }

    /// The full screen's wait bar now shows `key` (nil, nothing): a
    /// minimize is for one content only, so it goes once the bar moves on,
    /// and a takeover that comes back shows the whole bar.
    func waitShown(_ key: String?) {
        if minimizedWait != nil, key != minimizedWait { minimizedWait = nil }
    }

    /// The pill tapped: the whole bar again.
    func expandWait() {
        guard minimizedWait != nil else { return }
        minimizedWait = nil
        updateFullScreen()
    }

    /// Dismiss, under browser yolo's button and on the line. A takeover
    /// is handed back (`POST /release`, as Release control): the agent's
    /// wait for the person ends and it carries on. A chat wait (a
    /// question, a harness permission prompt) is only hidden here, that
    /// one; it still waits in the chat, and nothing is answered.
    func dismissWait() {
        switch dismissable {
        case .takeover?: release()
        case .chat(let wait)?:
            dismissedWait = wait.id
            refresh()
        case nil: break
        }
    }

    // MARK: Approvals

    /// Approve, Deny, or Not now for the action the agent waits on. The
    /// words lead with what the agent says it will do, then the bridge's
    /// scrubbed lines, the page among them: never what was typed. The
    /// script stays the bar's, under Details.
    private func askApproval(_ approval: LiveBrowserState.Approval) {
        guard let host, approvalAlert == nil else { return }
        var presenter: UIViewController = host
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        let alert = UIAlertController(title: Strings.LiveBrowser.approvalTitle, message: Strings.LiveBrowser.approvalMessage(approval), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.LiveBrowser.deny, style: .destructive) { [weak self] _ in self?.decide(approval, approve: false) })
        let approve = UIAlertAction(title: Strings.LiveBrowser.approve, style: .default) { [weak self] _ in self?.decide(approval, approve: true) }
        alert.addAction(approve)
        alert.addAction(UIAlertAction(title: Strings.LiveBrowser.notNow, style: .cancel))
        alert.preferredAction = approve
        alert.view.accessibilityIdentifier = "live-browser-approval"
        approvalAlert = alert
        approvalShown = approval.id
        presenter.present(alert, animated: true)
    }

    /// The approval went (decided, elsewhere or here; the browser closed).
    private func dismissApproval() {
        approvalShown = nil
        guard let alert = approvalAlert else { return }
        approvalAlert = nil
        if alert.presentingViewController != nil, !alert.isBeingDismissed { alert.dismiss(animated: true) }
    }

    /// The approval the bars show: the pending one, not while its
    /// decision is on its way.
    var barApproval: LiveBrowserState.Approval? {
        guard let approval = feed?.phase.state?.pendingApproval, approval.id != deciding else { return nil }
        return approval
    }

    /// The chat's bar came or went: the host lays out again, the player
    /// above it.
    private func changedBar() {
        if let placed { layoutPlayer(card: placed.card, anchor: placed.anchor) }
        onLayoutChange?()
    }

    func decide(_ approval: LiveBrowserState.Approval, approve: Bool) {
        if let alert = approvalAlert, alert.presentingViewController != nil, !alert.isBeingDismissed { alert.dismiss(animated: true) }
        approvalAlert = nil
        approvalShown = nil
        guard let feed else { return }
        deciding = approval.id
        refresh()
        Task { [weak self] in
            do {
                try await feed.decide(approval, approve: approve)
            } catch BrowserError.upstream(409) {
                self?.alert(Strings.LiveBrowser.approvalFailed, Strings.LiveBrowser.approvalGone)
            } catch {
                guard let self else { return }
                // Not sent: the bar asks again.
                if self.deciding == approval.id { self.deciding = nil }
                self.refresh()
                self.alert(Strings.LiveBrowser.approvalFailed, Strings.LiveBrowser.unreachable)
            }
        }
    }

    /// Yolo approved something since the last state: its words for a
    /// moment, where the bar goes. What it approved before this dock
    /// first read the state is history, never shown.
    private func noticeAutoApproved(_ state: LiveBrowserState) {
        let ids = Set(state.autoApproved.map(\.id))
        guard let seen = seenAutoApproved else {
            seenAutoApproved = ids
            return
        }
        let fresh = state.autoApproved.filter { !seen.contains($0.id) }
        seenAutoApproved = seen.union(ids)
        // Newest first, as the bridge lists them.
        guard let newest = fresh.first, isOnScreen || fullScreen != nil else { return }
        let summary = newest.summary.isEmpty ? Strings.LiveBrowser.needsApproval : newest.summary
        let text = Strings.LiveBrowser.yoloApproved(summary)
        let barShowed = approvalBar.hasContent
        approvalBar.flash(text)
        if approvalBar.hasContent != barShowed { changedBar() }
        for controller in fullScreen?.viewControllers ?? [] { (controller as? LiveBrowserFullScreenItems)?.approvalBar.flash(text) }
    }

    // MARK: Yolo

    /// The browser's yolo mode, as the bridge says it: never kept here.
    var yoloOn: Bool { feed?.phase.state?.autoApprove ?? false }

    /// Whether yolo can be switched now: a live state to switch it on.
    var yoloAvailable: Bool { feed?.phase.state.map { !$0.ended } ?? false }

    /// Turns the browser's yolo mode on or off (`POST /auto`).
    func setYolo(_ on: Bool) {
        guard let feed, yoloAvailable else { return }
        Task { [weak self] in
            do {
                try await feed.setAutoApprove(on)
                // Turned on, it approves what waits now: the next state
                // says so, and the bar goes.
                feed.pollNow()
            } catch BrowserError.upstream(404) {
                self?.alert(Strings.LiveBrowser.yoloFailed, Strings.LiveBrowser.yoloUnsupported)
            } catch {
                self?.alert(Strings.LiveBrowser.yoloFailed, Strings.LiveBrowser.unreachable)
            }
            self?.refresh()
        }
    }

    private func alert(_ title: String, _ message: String) {
        guard let host else { return }
        var presenter: UIViewController = host
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
        presenter.present(alert, animated: true)
    }

    // MARK: Where it was left

    private static func key(_ chat: String) -> String { "liveBrowserDock.\(chat)" }

    /// The corner, small or big, and a dragged width, per chat
    /// (`LiveBrowserDockLayout.Kept`: an older "large" was a phone's big,
    /// so reads as big there; on an iPad or a Mac it was the bigger corner
    /// player, now small).
    static func kept(_ chat: String, phone: Bool = isPhone) -> LiveBrowserDockLayout.Kept {
        LiveBrowserDockLayout.Kept(stored: UserDefaults.standard.string(forKey: key(chat)), phone: phone)
    }

    private func keep() {
        let kept = LiveBrowserDockLayout.Kept(corner: corner, big: big, width: width)
        UserDefaults.standard.set(kept.stored, forKey: Self.key(chatKey))
    }
}

/// The full screen's page: the browser, its header's glyphs all at the
/// left (Minimize, End, Sleep, yolo, Take or Release control, and Reload
/// on the frame view), each saying what it does while held (`HoldTip`).
@MainActor
final class LiveBrowserFullScreenItems: UIViewController {
    /// The web page shown: the live frame view, or noVNC's page.
    let browser: BrowserViewController!
    /// The native viewer of a held browser, in noVNC's place.
    let viewer: LiveBrowserVNCController?
    private weak var dock: LiveBrowserDock?
    /// Control's page (noVNC or the native viewer), not the frame view.
    let isNoVNC: Bool
    /// Replaced by the other viewer: leaving hands nothing back.
    var swappedOut = false
    /// Take control or Release control: the hand's glyph, tinted and
    /// filled while held. Its item's title says which, for VoiceOver
    /// and tests; the glyph is what shows.
    let controlButton = LiveBrowserFullScreenItems.headerButton("hand.tap", Strings.LiveBrowser.takeControl, "live-browser-control")
    private(set) lazy var control = LiveBrowserFullScreenItems.item(controlButton)
    /// End browser: at the left by Minimize, far from Take control.
    let endButton = LiveBrowserFullScreenItems.headerButton("xmark.octagon", Strings.LiveBrowser.endBrowser, "live-browser-end")
    private(set) lazy var endItem = LiveBrowserFullScreenItems.item(endButton)
    /// Sleep browser: beside End, not destructive.
    let sleepButton = LiveBrowserFullScreenItems.headerButton("moon.zzz", Strings.LiveBrowser.sleepBrowser, "live-browser-sleep")
    private(set) lazy var sleepItem = LiveBrowserFullScreenItems.item(sleepButton)
    /// The browser's yolo switch, and its "Yolo" while on.
    let yoloButton = LiveBrowserFullScreenItems.makeYoloButton()
    private(set) lazy var yoloItem = LiveBrowserFullScreenItems.item(yoloButton)
    /// "Yolo mode enabled" under the header while the bridge approves by
    /// itself: clear, as the minimized line is.
    let yoloLine = LiveBrowserYoloLine()
    /// The action the agent waits on: under a phone's upright picture,
    /// else over the bottom, compact. Never over the header, never moves
    /// the picture.
    let approvalBar = LiveBrowserApprovalBar()
    /// What else the agent waits on the person for, in the approval bar's
    /// place while no approval holds it (`LiveBrowserWaitBar`).
    let waitBar = LiveBrowserWaitBar()
    /// Dismiss, right under browser yolo's button while the wait bar has
    /// something (`LiveBrowserDock.dismissWait`).
    let dismissButton = LiveBrowserFullScreenItems.makeDismissButton()
    private var state: LiveBrowserState?
    private var held = false

    init(dock: LiveBrowserDock, browser: BrowserViewController, noVNC: Bool) {
        self.dock = dock
        self.browser = browser
        self.viewer = nil
        self.isNoVNC = noVNC
        super.init(nibName: nil, bundle: nil)
    }

    /// Control's page with the native viewer.
    init(dock: LiveBrowserDock, viewer: LiveBrowserVNCController) {
        self.dock = dock
        self.browser = nil
        self.viewer = viewer
        self.isNoVNC = true
        super.init(nibName: nil, bundle: nil)
    }

    /// What fills the page under the header.
    private var content: UIViewController { viewer ?? browser }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = isNoVNC ? "live-browser-novnc" : "live-browser-full-screen"
        let content = self.content
        addChild(content)
        view.addSubview(content.view)
        var placed: [NSLayoutConstraint] = []
        if viewer != nil {
            // The native viewer: no bar of ours under the header. The
            // picture is Chrome's window, address bar and all, so it
            // has the whole page below the header.
            content.view.translatesAutoresizingMaskIntoConstraints = false
            view.backgroundColor = .systemBackground
            placed = [
                content.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                content.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                content.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                content.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ]
        } else if isNoVNC {
            // The bar under the header, clear of the keyboard pill at the
            // bottom and of Minimize: noVNC below it.
            let bar = navBar
            bar.translatesAutoresizingMaskIntoConstraints = false
            content.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(bar)
            view.backgroundColor = .systemBackground
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            ])
            placed = [
                content.view.topAnchor.constraint(equalTo: bar.bottomAnchor),
                content.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                content.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                content.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ]
        } else {
            // The live frame view: placed by `LiveBrowserFullScreenLayout`
            // (the whole screen, or a phone's picture edge to edge).
            content.view.frame = view.bounds
            if isPhone { view.backgroundColor = UIColor(Palette.surface) }
        }
        if placesByLayout {
            // noVNC's page on a phone: placed by the layout, as the frame view.
            content.view.translatesAutoresizingMaskIntoConstraints = true
        } else {
            NSLayoutConstraint.activate(placed)
            constrained = placed
        }
        content.didMove(toParent: self)
        // The bars over the bottom follow the viewer's own bar, which the
        // keyboard moves: at once, so they ride its animation.
        viewer?.onControlsMoved = { [weak self] in
            guard let self, !placingBars else { return }
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
        let minimizeButton = Self.headerButton("chevron.down", Strings.LiveBrowser.minimize, "live-browser-minimize")
        minimizeButton.addAction(UIAction { [weak self] _ in self?.dock?.minimize() }, for: .touchUpInside)
        HoldTip.attach(to: minimizeButton, title: Strings.LiveBrowser.minimize, detail: Strings.LiveBrowser.Tip.minimize)
        let minimize = Self.item(minimizeButton)
        // Minimize is the way back: noVNC's page has no back to go to,
        // and a back button there would leave control held.
        navigationItem.hidesBackButton = true
        endButton.configuration?.baseForegroundColor = .systemRed
        endButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.dock?.confirmEnd(from: self.endItem)
        }, for: .touchUpInside)
        HoldTip.attach(to: endButton, title: Strings.LiveBrowser.endBrowser, detail: Strings.LiveBrowser.Tip.endBrowser)
        sleepButton.addAction(UIAction { [weak self] _ in self?.dock?.sleep() }, for: .touchUpInside)
        HoldTip.attach(to: sleepButton, title: Strings.LiveBrowser.sleepBrowser, detail: Strings.LiveBrowser.Tip.sleep)
        yoloButton.addAction(UIAction { [weak self] _ in
            guard let dock = self?.dock else { return }
            dock.setYolo(!dock.yoloOn)
        }, for: .touchUpInside)
        HoldTip.attach(to: yoloButton, title: Strings.LiveBrowser.yoloMenu, detail: Strings.LiveBrowser.yoloHint)
        controlButton.addAction(UIAction { [weak self] _ in
            guard let self, let dock = self.dock else { return }
            if self.held { dock.release() } else { dock.take() }
        }, for: .touchUpInside)
        HoldTip.attach(to: controlButton, title: Strings.LiveBrowser.takeControl, detail: Strings.LiveBrowser.Tip.takeControl)
        // Every glyph at the left, none at the right: a wide Take control,
        // or anything the bar can't fit, went into the header's overflow
        // "…" on a phone, out of sight. Six 44-point glyphs fit the
        // narrowest iPhone. The browser's back, forward and share stay
        // off it; noVNC's are on the bar under the header, with its More
        // (Use the native viewer), as Use the web viewer is in the
        // native viewer's.
        var items = [minimize, endItem, sleepItem, yoloItem, control]
        if viewer == nil, !isNoVNC, let browser {
            let reload = Self.headerButton("arrow.clockwise", Strings.Browser.reload, "browser-reload")
            reload.addAction(UIAction { [weak browser] _ in browser?.reloadOrStop() }, for: .touchUpInside)
            HoldTip.attach(to: reload, title: Strings.LiveBrowser.reload, detail: Strings.LiveBrowser.Tip.reload)
            items.append(Self.item(reload))
        }
        // "?": every button's tip at once.
        let help = Self.headerButton("questionmark.circle", Strings.LiveBrowser.help, "live-browser-help")
        help.addAction(UIAction { [weak self] _ in self?.showHelp() }, for: .touchUpInside)
        HoldTip.attach(to: help, title: Strings.LiveBrowser.help, detail: Strings.LiveBrowser.Tip.help)
        items.append(Self.item(help))
        headerWidths = items.compactMap { item in
            item.customView?.constraints.first { $0.firstAttribute == .width && $0.secondItem == nil }
        }
        navigationItem.leftBarButtonItems = items
        navigationItem.rightBarButtonItems = []
        if isPhone { buildStrip() }
        approvalBar.onDecide = { [weak self] approval, approve in self?.dock?.decide(approval, approve: approve) }
        view.addSubview(approvalBar)
        approvalBar.onShownChange = { [weak self] in self?.showWait() }
        waitBar.onAction = { [weak self] content in self?.dock?.waitAction(content) }
        waitBar.onMinimize = { [weak self] content in self?.dock?.minimizeWait(content); self?.showWait() }
        waitBar.onExpand = { [weak self] in self?.dock?.expandWait(); self?.showWait() }
        view.addSubview(waitBar)
        dismissButton.addAction(UIAction { [weak self] _ in self?.dock?.dismissWait() }, for: .touchUpInside)
        dismissButton.isHidden = true
        view.addSubview(dismissButton)
        yoloLine.isHidden = true
        view.addSubview(yoloLine)
        update(state, held: held)
    }

    /// A header glyph on a 44-point target, in the header's tint: a
    /// button of its own (`item`) so a hold can show its tip.
    private static func headerButton(_ symbol: String, _ label: String, _ id: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        configuration.baseForegroundColor = UIColor(Palette.headerTint)
        configuration.contentInsets = .zero
        configuration.background.cornerRadius = 22
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        button.accessibilityIdentifier = id
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        return button
    }

    /// The header's item for one of its buttons, named as the button.
    private static func item(_ button: UIButton) -> UIBarButtonItem {
        let item = UIBarButtonItem(customView: button)
        item.accessibilityIdentifier = button.accessibilityIdentifier
        item.accessibilityLabel = button.accessibilityLabel
        return item
    }

    /// Take control's glyph, or Release control's, tinted and filled
    /// while held.
    private func showControl(_ button: UIButton, held: Bool, size: CGFloat = 17) {
        let symbol = UIImage.SymbolConfiguration(pointSize: size, weight: .medium)
        button.configuration?.image = UIImage(systemName: held ? "hand.raised.slash.fill" : "hand.tap", withConfiguration: symbol)
        // Held: the hand in a disc of the header's ink, never the tint
        // (the header's white in dark mode) under a white hand.
        button.configuration?.baseForegroundColor = held ? .liveBrowserOnFill : UIColor(Palette.headerTint)
        button.configuration?.background.backgroundColor = held ? .liveBrowserFill : .clear
        button.isSelected = held
        let title = held ? Strings.LiveBrowser.releaseControl : Strings.LiveBrowser.takeControl
        button.accessibilityLabel = title
        HoldTip.update(button, title: title, detail: held ? Strings.LiveBrowser.Tip.releaseControl : Strings.LiveBrowser.Tip.takeControl)
    }

    /// The yolo switch: a shield with a bolt, filled and saying "Yolo"
    /// while on.
    private static func makeYoloButton() -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "bolt.shield")
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        configuration.imagePadding = 3
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
        let font = Fonts.ui(.semiBold, size: 12)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = font
            return attributes
        }
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "live-browser-yolo"
        button.accessibilityLabel = Strings.LiveBrowser.yoloMenu
        button.accessibilityHint = Strings.LiveBrowser.yoloHint
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    /// The switch as the bridge says it: off, the outline; on, filled and
    /// orange with its word.
    private func showYolo(_ button: UIButton, on: Bool, enabled: Bool, word: Bool) {
        let size: CGFloat = word ? 15 : 17
        button.configuration?.image = UIImage(systemName: on ? "bolt.shield.fill" : "bolt.shield",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium))
        button.configuration?.title = on && word ? Strings.LiveBrowser.yoloBadge : nil
        button.configuration?.baseForegroundColor = on ? .liveBrowserYolo : UIColor(Palette.headerTint)
        button.isEnabled = enabled
        button.isSelected = on
        button.accessibilityValue = on ? Strings.LiveBrowser.yoloOn : Strings.LiveBrowser.yoloOff
        button.accessibilityTraits.insert(.button)
    }

    // MARK: A phone turned sideways

    /// An iPhone (not an iPad, not the app on a Mac).
    private var isPhone: Bool { LiveBrowserDock.isPhone }
    /// The content's constraints where it has them, off while the strip shows.
    private var constrained: [NSLayoutConstraint] = []
    /// The header's controls in a column at the trailing edge, on a phone
    /// turned sideways; the header and noVNC's address row hide meanwhile.
    let strip = UIView()
    private(set) var stripShown = false
    /// The header buttons' widths: narrowed together where the bar is
    /// too narrow for all at 44, never pushed into the overflow "…".
    private var headerWidths: [NSLayoutConstraint] = []
    private let stripHelp = LiveBrowserFullScreenItems.stripButton("questionmark.circle", Strings.LiveBrowser.help, "live-browser-strip-help")

    /// Each header button's width on a bar `width` wide holding `count`:
    /// 44, or narrower alike (at least 32) where they wouldn't all fit
    /// between the bar's margins and the gaps between them.
    nonisolated static func headerButtonWidth(barWidth width: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return 44 }
        let margins: CGFloat = 16 * 2 + 16
        let gaps = CGFloat(count - 1) * 8
        return max(32, min(44, floor((width - margins - gaps) / CGFloat(count))))
    }

    /// The header's buttons, or the strip's while it shows, each tip at once.
    func showHelp() {
        let views: [UIView]
        let placement: HoldTip.Placement
        if stripShown {
            func buttons(_ view: UIView) -> [UIView] {
                (view is UIButton ? [view] : []) + view.subviews.flatMap(buttons)
            }
            views = buttons(strip)
            placement = .leading
        } else {
            views = navigationItem.leftBarButtonItems?.compactMap(\.customView) ?? []
            placement = .below
        }
        HoldTip.showAll(for: views, placement: placement)
    }
    private let stripControl = UIButton(configuration: .prominentGlass())
    private let stripEnd = LiveBrowserFullScreenItems.stripButton("xmark.octagon", Strings.LiveBrowser.endBrowser, "live-browser-end")
    private let stripSleep = LiveBrowserFullScreenItems.stripButton("moon.zzz", Strings.LiveBrowser.sleepBrowser, "live-browser-sleep")
    private let stripYolo = LiveBrowserFullScreenItems.stripButton("bolt.shield", Strings.LiveBrowser.yoloMenu, "live-browser-strip-yolo")
    /// Dismiss in the column, under browser yolo's: hidden while nothing
    /// waits, so the column has room for it then.
    let stripDismiss = LiveBrowserFullScreenItems.stripButton("xmark.circle", Strings.LiveBrowser.Wait.dismiss, "live-browser-dismiss-wait")

    /// The web pages (the frame view, and noVNC's on a phone) are placed
    /// by `LiveBrowserFullScreenLayout` always; the native viewer, which
    /// fits the picture itself over its own bar and the keyboard, only
    /// while the strip shows.
    /// Laying out the viewer for its bar's place: its move is this pass's.
    private var placingBars = false
    private var placesByLayout: Bool { viewer == nil && (!isNoVNC || isPhone) }

    private func fullScreenLayout() -> LiveBrowserFullScreenLayout {
        // Under the header, and under noVNC's address row while it shows.
        let top = isNoVNC && viewer == nil && !navBar.isHidden ? navBar.frame.maxY : view.safeAreaInsets.top
        return LiveBrowserFullScreenLayout(size: view.bounds.size, safeArea: LayoutInsets(view.safeAreaInsets),
                                           top: top, phone: isPhone, aspect: dock?.frameAspect)
    }

    /// A button in the column: the glyph alone on a 44-point target, in
    /// the header's tint; a little less where the column is full (all
    /// its buttons alike, `buildStrip`).
    private static func stripButton(_ symbol: String, _ label: String, _ id: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        configuration.baseForegroundColor = UIColor(Palette.headerTint)
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        button.accessibilityIdentifier = id
        sizeStripButton(button)
        return button
    }

    private static func sizeStripButton(_ button: UIButton) {
        typealias M = LiveBrowserFullScreenLayout.Metrics
        let height = button.heightAnchor.constraint(equalToConstant: M.button)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: M.button),
            height,
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
        ])
    }

    /// Minimize, End and Sleep at the top; the page's own (back, forward,
    /// reload, More) and yolo in the middle; Take or Release control at
    /// the bottom. Each says what it does while held, beside the column.
    private func buildStrip() {
        let minimize = Self.stripButton("chevron.down", Strings.LiveBrowser.minimize, "live-browser-minimize")
        minimize.addAction(UIAction { [weak self] _ in self?.dock?.minimize() }, for: .touchUpInside)
        stripEnd.configuration?.baseForegroundColor = .systemRed
        stripEnd.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.dock?.confirmEnd(from: self.stripEnd)
        }, for: .touchUpInside)
        stripSleep.addAction(UIAction { [weak self] _ in self?.dock?.sleep() }, for: .touchUpInside)
        var page: [UIView] = []
        if viewer == nil, isNoVNC {
            func nav(_ symbol: String, _ label: String, _ id: String, _ action: LiveBrowserNavigation) -> UIButton {
                let button = Self.stripButton(symbol, label, id)
                button.addAction(UIAction { [weak self] _ in self?.navigate(action) }, for: .touchUpInside)
                return button
            }
            let more = Self.stripButton("ellipsis.circle", Strings.LiveBrowser.Viewer.more, "live-browser-viewer-menu")
            more.showsMenuAsPrimaryAction = true
            more.menu = viewerMenu.menu
            HoldTip.attach(to: more, title: Strings.LiveBrowser.Viewer.more, detail: Strings.LiveBrowser.Tip.more, placement: .leading)
            let reload = nav("arrow.clockwise", Strings.LiveBrowser.reload, "live-browser-reload", .reload)
            HoldTip.attach(to: reload, title: Strings.LiveBrowser.reload, detail: Strings.LiveBrowser.Tip.reload, placement: .leading)
            page = [
                nav("chevron.backward", Strings.LiveBrowser.back, "live-browser-back", .back),
                nav("chevron.forward", Strings.LiveBrowser.forward, "live-browser-forward", .forward),
                reload,
                more,
                stripYolo,
                stripDismiss,
            ]
        } else if viewer == nil, let browser {
            let reload = Self.stripButton("arrow.clockwise", Strings.Browser.reload, "browser-reload")
            reload.addAction(UIAction { [weak browser] _ in browser?.reloadOrStop() }, for: .touchUpInside)
            HoldTip.attach(to: reload, title: Strings.LiveBrowser.reload, detail: Strings.LiveBrowser.Tip.reload, placement: .leading)
            page = [reload, stripYolo, stripDismiss]
        } else {
            page = [stripYolo, stripDismiss]
        }
        stripDismiss.isHidden = true
        stripDismiss.addAction(UIAction { [weak self] _ in self?.dock?.dismissWait() }, for: .touchUpInside)
        stripYolo.addAction(UIAction { [weak self] _ in
            guard let dock = self?.dock else { return }
            dock.setYolo(!dock.yoloOn)
        }, for: .touchUpInside)
        stripControl.accessibilityIdentifier = "live-browser-control"
        stripControl.addAction(UIAction { [weak self] _ in
            guard let self, let dock = self.dock else { return }
            if self.held { dock.release() } else { dock.take() }
        }, for: .touchUpInside)
        Self.sizeStripButton(stripControl)
        HoldTip.attach(to: minimize, title: Strings.LiveBrowser.minimize, detail: Strings.LiveBrowser.Tip.minimize, placement: .leading)
        HoldTip.attach(to: stripEnd, title: Strings.LiveBrowser.endBrowser, detail: Strings.LiveBrowser.Tip.endBrowser, placement: .leading)
        HoldTip.attach(to: stripSleep, title: Strings.LiveBrowser.sleepBrowser, detail: Strings.LiveBrowser.Tip.sleep, placement: .leading)
        HoldTip.attach(to: stripYolo, title: Strings.LiveBrowser.yoloMenu, detail: Strings.LiveBrowser.yoloHint, placement: .leading)
        HoldTip.attach(to: stripControl, title: Strings.LiveBrowser.takeControl, detail: Strings.LiveBrowser.Tip.takeControl, placement: .leading)
        func group(_ views: [UIView]) -> UIStackView {
            let stack = UIStackView(arrangedSubviews: views)
            stack.axis = .vertical
            stack.alignment = .center
            return stack
        }
        stripHelp.addAction(UIAction { [weak self] _ in self?.showHelp() }, for: .touchUpInside)
        HoldTip.attach(to: stripHelp, title: Strings.LiveBrowser.help, detail: Strings.LiveBrowser.Tip.help, placement: .leading)
        let column = UIStackView(arrangedSubviews: [group([minimize, stripEnd, stripSleep]), group(page), group([stripHelp, stripControl])])
        column.axis = .vertical
        column.alignment = .center
        column.distribution = .equalSpacing
        column.translatesAutoresizingMaskIntoConstraints = false
        strip.addSubview(column)
        // Nine on noVNC's page outgrow a short phone's column at 44: all
        // shrink alike, not one. Only once they share the column: a
        // constraint between views with no common ancestor throws.
        let buttons = [minimize, stripEnd, stripSleep] + page + [stripHelp, stripControl]
        NSLayoutConstraint.activate(buttons.dropFirst().map { $0.heightAnchor.constraint(equalTo: minimize.heightAnchor) })
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: strip.topAnchor),
            column.bottomAnchor.constraint(equalTo: strip.bottomAnchor),
            column.centerXAnchor.constraint(equalTo: strip.centerXAnchor),
        ])
        strip.backgroundColor = UIColor(Palette.surface)
        strip.accessibilityIdentifier = "live-browser-strip"
        strip.isHidden = true
        view.addSubview(strip)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let width = Self.headerButtonWidth(barWidth: navigationController?.navigationBar.bounds.width ?? view.bounds.width, count: headerWidths.count)
        for constraint in headerWidths where constraint.constant != width { constraint.constant = width }
        applyMode()
    }

    /// The header shown again after a turn moves the safe area's top
    /// once this pass has placed the page: place it again under it.
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        if stripShown || placesByLayout { view.setNeedsLayout() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let layout = fullScreenLayout()
        if let frame = layout.strip { strip.frame = frame }
        if stripShown || placesByLayout { content.view.frame = layout.content }
        layoutApprovalBar(layout)
        layoutWaitBar(layout)
        layoutYoloLine(layout)
        layoutDismiss()
    }

    /// Dismiss centred under browser yolo's button, under the header (and
    /// noVNC's address row, and the browser yolo line while it shows).
    private func layoutDismiss() {
        guard !dismissButton.isHidden else { return }
        let size = dismissButton.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        var top = isNoVNC && viewer == nil && !navBar.isHidden ? navBar.frame.maxY : view.safeAreaInsets.top
        if !yoloLine.isHidden { top = max(top, yoloLine.frame.maxY) }
        let yolo = yoloButton.window != nil ? yoloButton.convert(yoloButton.bounds, to: view) : CGRect(x: view.safeAreaInsets.left + 16, y: 0, width: 44, height: 0)
        let x = min(max(yolo.midX - size.width / 2, view.safeAreaInsets.left + 8), view.bounds.width - view.safeAreaInsets.right - 8 - size.width)
        dismissButton.frame = CGRect(x: x, y: top + 6, width: size.width, height: size.height)
        view.bringSubviewToFront(dismissButton)
    }

    /// A small capsule saying Dismiss, its shadow clear of the picture.
    private static func makeDismissButton() -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.title = Strings.LiveBrowser.Wait.dismiss
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = UIColor(Palette.cardFill)
        configuration.baseForegroundColor = UIColor(Palette.cardTitle)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = Fonts.ui(.semiBold, size: 13)
            return attributes
        }
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "live-browser-dismiss-wait"
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.2
        button.layer.shadowRadius = 6
        button.layer.shadowOffset = CGSize(width: 0, height: 2)
        return button
    }

    /// Yolo's line under the header (and noVNC's address row), over the
    /// page's top, clear of the strip; under the strip, the approval bar
    /// and the header's tips.
    private func layoutYoloLine(_ layout: LiveBrowserFullScreenLayout) {
        guard !yoloLine.isHidden else { return }
        let top = isNoVNC && viewer == nil && !navBar.isHidden ? navBar.frame.maxY : view.safeAreaInsets.top
        let frame = LiveBrowserApprovalBarLayout.yoloLine(size: view.bounds.size, safeArea: LayoutInsets(view.safeAreaInsets), top: top,
                                                          strip: stripShown ? layout.strip : nil, height: yoloLine.height)
        yoloLine.frame = frame
        view.insertSubview(yoloLine, belowSubview: approvalBar)
    }

    /// The bar under a phone's upright picture, else over the bottom; the
    /// picture's frame as placed, never changed for it.
    private func layoutApprovalBar(_ layout: LiveBrowserFullScreenLayout) {
        guard approvalBar.hasContent else { return }
        approvalBar.place(barLayout(layout))
    }

    /// The wait bar where the approval bar goes.
    private func layoutWaitBar(_ layout: LiveBrowserFullScreenLayout) {
        guard waitBar.hasContent else { return }
        waitBar.place(barLayout(layout))
    }

    private func barLayout(_ layout: LiveBrowserFullScreenLayout) -> LiveBrowserApprovalBarLayout {
        let picture = stripShown || placesByLayout ? layout.content : content.view.frame
        let size = view.bounds.size, safeArea = LayoutInsets(view.safeAreaInsets)
        // Over the held page's own controls at the bottom: the native
        // viewer's bar (and the key row over the keyboard), noVNC's
        // keyboard button.
        var floor: CGFloat?
        if let viewer, viewer.isViewLoaded {
            // Its bar placed first: its own pass comes after this one.
            placingBars = true
            viewer.view.layoutIfNeeded()
            placingBars = false
            floor = viewer.view.convert(CGPoint(x: 0, y: viewer.controlsTop), to: view).y
        } else if isNoVNC {
            floor = LiveBrowserApprovalBarLayout.noVNCFloor(size: size, safeArea: safeArea, page: picture)
        }
        return LiveBrowserApprovalBarLayout(size: size, safeArea: safeArea,
                                            place: .fullScreen(picture: picture, phone: isPhone, held: isNoVNC,
                                                               strip: stripShown ? layout.strip : nil, floor: floor))
    }

    /// Sideways on a phone, the strip; upright, the header. Follows the
    /// device's own turn: nothing here asks for an orientation.
    private func applyMode() {
        let wants = LiveBrowserFullScreenLayout.usesStrip(phone: isPhone, size: view.bounds.size)
        if wants != stripShown {
            stripShown = wants
            strip.isHidden = !wants
            if wants {
                NSLayoutConstraint.deactivate(constrained)
                content.view.translatesAutoresizingMaskIntoConstraints = true
            } else if !constrained.isEmpty {
                content.view.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate(constrained)
            }
            showNavRow()
            view.bringSubviewToFront(strip)
            showDismiss()
        }
        if let navigation = navigationController, navigation.topViewController === self, navigation.isNavigationBarHidden != wants {
            navigation.setNavigationBarHidden(wants, animated: false)
        }
    }

    /// noVNC's address row hides with the header; a failure's words
    /// still show.
    private func showNavRow() {
        guard isNoVNC, viewer == nil else { return }
        navRow?.isHidden = stripShown
        navBar.isHidden = stripShown && navMessage.isHidden
    }

    /// The gestures around noVNC that would take its touches, off while
    /// it shows and back as they were when it goes.
    private var heldGestures: [(UIGestureRecognizer, Bool)] = []
    private var heldSplit: (UISplitViewController, Bool)?
    private var heldModal: Bool?

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isNoVNC { holdGestures() }
        applyMode()
    }

    /// Going for good (popped, or its full screen dismissed), not covered
    /// for a moment or laid out again: control goes back. Asked before it
    /// goes, while the dismissal still says so.
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isNoVNC else { return }
        restoreGestures()
        let navigation = navigationController
        guard !swappedOut else { return }
        if isMovingFromParent || isBeingDismissed || navigation?.isBeingDismissed == true { dock?.noVNCLeft() }
    }

    /// Whatever the will-disappear missed: gone from its full screen.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        let gone = parent == nil || navigationController?.presentingViewController == nil
        if gone { dock?.fullScreenLeft() }
        guard isNoVNC else { return }
        // The native viewer's socket goes with its page, however it went.
        if gone { viewer?.stop() }
        guard !swappedOut else { return }
        if gone { dock?.noVNCLeft() }
    }

    /// noVNC has every touch: no swipe back, no pull to dismiss, no split
    /// view's sidebar swipe under it.
    func holdGestures() {
        guard heldGestures.isEmpty, heldSplit == nil, heldModal == nil, let navigation = navigationController else { return }
        var gestures = [navigation.interactivePopGestureRecognizer].compactMap { $0 }
        if #available(iOS 26.0, *), let content = navigation.interactiveContentPopGestureRecognizer { gestures.append(content) }
        heldGestures = gestures.map { ($0, $0.isEnabled) }
        for gesture in gestures { gesture.isEnabled = false }
        heldModal = navigation.isModalInPresentation
        navigation.isModalInPresentation = true
        if let split = navigation.presentingViewController.flatMap(Self.split) {
            heldSplit = (split, split.presentsWithGesture)
            split.presentsWithGesture = false
        }
    }

    func restoreGestures() {
        for (gesture, enabled) in heldGestures { gesture.isEnabled = enabled }
        heldGestures = []
        if let heldModal { navigationController?.isModalInPresentation = heldModal }
        heldModal = nil
        if let (split, gestured) = heldSplit { split.presentsWithGesture = gestured }
        heldSplit = nil
    }

    /// The split view the full screen was presented over, if any.
    private static func split(_ controller: UIViewController) -> UISplitViewController? {
        if let split = controller as? UISplitViewController { return split }
        if let split = controller.splitViewController { return split }
        for child in controller.children { if let split = split(child) { return split } }
        return nil
    }

    /// The gestures noVNC holds off now (tests).
    var holdsGestures: Bool { !heldGestures.isEmpty || heldModal != nil }

    // MARK: The noVNC page's bar

    /// Back, Forward, Reload and the address, over noVNC's web page
    /// (`POST /nav`); not over the native viewer, whose picture shows
    /// Chrome's own.
    /// The bridge knows no history, so Back and Forward are always on.
    let address = UITextField()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let navMessage = UILabel()
    /// More, at the end of the bar: Use the native viewer, a tap away
    /// from the fallback page, kept off the header where it crowded
    /// Release control into the overflow menu.
    let viewerMenu = UIButton(type: .system)
    /// Calls in flight.
    private(set) var navigating = 0
    private var messageClear: Task<Void, Never>?
    /// Back, Forward, Reload, the address and More: hidden while the strip has them.
    private var navRow: UIView?

    private lazy var navBar: UIView = {
        func button(_ symbol: String, _ label: String, _ id: String, _ action: LiveBrowserNavigation) -> UIButton {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: symbol), for: .normal)
            button.accessibilityLabel = label
            button.accessibilityIdentifier = id
            button.addAction(UIAction { [weak self] _ in self?.navigate(action) }, for: .touchUpInside)
            button.widthAnchor.constraint(equalToConstant: 36).isActive = true
            return button
        }
        address.borderStyle = .roundedRect
        address.font = .preferredFont(forTextStyle: .subheadline)
        address.placeholder = Strings.LiveBrowser.address
        address.accessibilityLabel = Strings.LiveBrowser.address
        address.accessibilityIdentifier = "live-browser-address"
        address.keyboardType = .URL
        address.autocorrectionType = .no
        address.autocapitalizationType = .none
        address.spellCheckingType = .no
        address.smartDashesType = .no
        address.smartQuotesType = .no
        address.returnKeyType = .go
        address.clearButtonMode = .whileEditing
        address.textContentType = .URL
        address.delegate = self
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spinner.hidesWhenStopped = true
        spinner.accessibilityIdentifier = "live-browser-nav-spinner"
        viewerMenu.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        viewerMenu.accessibilityLabel = Strings.LiveBrowser.Viewer.more
        viewerMenu.accessibilityIdentifier = "live-browser-viewer-menu"
        viewerMenu.showsMenuAsPrimaryAction = true
        viewerMenu.menu = UIMenu(children: [
            UIAction(title: Strings.LiveBrowser.Viewer.nativeViewer, image: UIImage(systemName: "rectangle.on.rectangle"),
                     identifier: UIAction.Identifier("live-browser-native-viewer")) { [weak self] _ in
                self?.dock?.switchViewer(native: true)
            },
        ])
        HoldTip.attach(to: viewerMenu, title: Strings.LiveBrowser.Viewer.more, detail: Strings.LiveBrowser.Tip.more)
        viewerMenu.widthAnchor.constraint(equalToConstant: 36).isActive = true
        let row = UIStackView(arrangedSubviews: [
            button("chevron.backward", Strings.LiveBrowser.back, "live-browser-back", .back),
            button("chevron.forward", Strings.LiveBrowser.forward, "live-browser-forward", .forward),
            button("arrow.clockwise", Strings.LiveBrowser.reload, "live-browser-reload", .reload),
            address,
            spinner,
            viewerMenu,
        ])
        row.axis = .horizontal
        row.spacing = 6
        row.alignment = .center
        navRow = row
        navMessage.font = .preferredFont(forTextStyle: .footnote)
        navMessage.textColor = .systemRed
        navMessage.numberOfLines = 2
        navMessage.isHidden = true
        navMessage.accessibilityIdentifier = "live-browser-nav-message"
        let stack = UIStackView(arrangedSubviews: [row, navMessage])
        stack.axis = .vertical
        stack.spacing = 4
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        stack.backgroundColor = .secondarySystemBackground
        stack.accessibilityIdentifier = "live-browser-nav-bar"
        return stack
    }()

    func navigate(_ action: LiveBrowserNavigation) {
        guard let dock else { return }
        navigating += 1
        spinner.startAnimating()
        show(navMessage: nil)
        Task { [weak self] in
            let result = await dock.navigate(action)
            guard let self else { return }
            self.navigating -= 1
            if self.navigating == 0 { self.spinner.stopAnimating() }
            switch result {
            case .success(let reply):
                if let url = reply.url, !url.isEmpty, !self.address.isEditing { self.address.text = url }
            case .failure(let failure):
                self.show(navMessage: failure.message)
            }
        }
    }

    private func show(navMessage text: String?) {
        messageClear?.cancel()
        navMessage.text = text
        navMessage.isHidden = text == nil
        showNavRow()
        guard text != nil else { return }
        messageClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.show(navMessage: nil)
        }
    }

    /// Before it loads too: it shows the state once it does. `held`,
    /// Release control; else Take control.
    func update(_ state: LiveBrowserState?, held: Bool) {
        self.state = state
        self.held = held
        guard isViewLoaded else { return }
        let live = state.map { !$0.ended } ?? false
        let controlTitle = held ? Strings.LiveBrowser.releaseControl : Strings.LiveBrowser.takeControl
        control.title = controlTitle
        control.accessibilityLabel = controlTitle
        showControl(controlButton, held: held)
        control.isEnabled = live
        controlButton.isEnabled = live
        endItem.isEnabled = live
        endButton.isEnabled = live
        sleepItem.isEnabled = state.map { !$0.ended && !$0.asleep } ?? false
        sleepButton.isEnabled = sleepItem.isEnabled
        stripControl.configuration?.image = UIImage(systemName: held ? "hand.raised.slash" : "hand.tap")
        stripControl.accessibilityLabel = controlTitle
        HoldTip.update(stripControl, title: controlTitle, detail: held ? Strings.LiveBrowser.Tip.releaseControl : Strings.LiveBrowser.Tip.takeControl)
        stripControl.isEnabled = live
        stripEnd.isEnabled = endItem.isEnabled
        stripSleep.isEnabled = sleepItem.isEnabled
        let yolo = state?.autoApprove ?? false
        showYolo(yoloButton, on: yolo, enabled: live, word: !isPhone)
        showYolo(stripYolo, on: yolo, enabled: live, word: false)
        yoloLine.isHidden = !(yolo && live)
        approvalBar.show(dock?.barApproval)
        showWait()
        view.setNeedsLayout()
        // The picture's height follows the frame's aspect once one came.
        if isPhone, viewer == nil { view.setNeedsLayout() }
        viewer?.pageFocusChanged(held ? state?.editableFocused : nil)
        if isNoVNC, viewer == nil, !address.isEditing, navigating == 0, let url = state?.url, !url.isEmpty { address.text = url }
        navigationItem.subtitle = Self.subtitle(state)
    }

    /// The wait bar, unless the approval bar shows (an approval, or what
    /// browser yolo approved): the two never stack.
    func showWait() {
        let content = LiveBrowserWaitBar.content(state: state, held: held, chatWait: dock?.shownChatWait, approvalBar: approvalBar.hasContent)
        waitBar.show(content)
        // Folded only for the content it was minimized for.
        dock?.waitShown(content?.minimizeKey)
        waitBar.setMinimized(content != nil && content?.minimizeKey == dock?.minimizedWait)
        showDismiss()
    }

    /// Dismiss while the wait bar has something: in the header's place
    /// under browser yolo's button, or the strip's while it shows.
    private func showDismiss() {
        let hint: String? = switch waitBar.content {
        case .takeover?: Strings.LiveBrowser.Wait.dismissTakeoverHint
        case .chat?: Strings.LiveBrowser.Wait.dismissChatHint
        case nil: nil
        }
        for button in [dismissButton, stripDismiss] { button.accessibilityHint = hint }
        let headerHidden = hint == nil || stripShown
        if dismissButton.isHidden != headerHidden {
            dismissButton.isHidden = headerHidden
            view.setNeedsLayout()
        }
        if stripDismiss.isHidden != (hint == nil) { stripDismiss.isHidden = hint == nil }
    }

    /// Under the title: asleep (why, when the bridge said), starting, the
    /// agent asking for the person (and why), what it did last, else the
    /// status. Needs you is never covered by a last action.
    static func subtitle(_ state: LiveBrowserState?) -> String? {
        guard let state else { return nil }
        if state.asleep { return Strings.LiveBrowser.notLive(state.liveReason) ?? Strings.LiveBrowser.asleep }
        if state.starting { return Strings.LiveBrowser.startingBrowser }
        if state.status == .takeover { return Strings.LiveBrowser.needsYou(state.reason) }
        return state.lastAction.map(Strings.LiveBrowser.lastAction) ?? Strings.LiveBrowser.status(state.status)
    }
}

extension LiveBrowserFullScreenItems: UITextFieldDelegate {
    /// Return goes to the address typed.
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let typed = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return false }
        textField.resignFirstResponder()
        navigate(.goto(typed))
        return true
    }
}

/// Why `/nav` failed, in the words the bar shows.
struct LiveBrowserNavFailure: Error, Equatable {
    let message: String

    init(_ error: Error) {
        message = switch error {
        case BrowserError.upstream(400): Strings.LiveBrowser.notAWebAddress
        case BrowserError.upstream(409): Strings.LiveBrowser.notInControl
        case BrowserError.upstream(503): Strings.LiveBrowser.navAsleep
        case BrowserError.upstream(404), BrowserError.upstream(410): Strings.LiveBrowser.navGone
        default: Strings.LiveBrowser.navFailed
        }
    }
}

/// Watches a noVNC page for its connection ending: the RFB socket
/// closing, or the page leaving its connected state (noVNC's
/// `noVNC_connected` class on the document).
@MainActor
final class LiveBrowserNoVNCWatch: NSObject {
    static let name = "liveBrowserNoVNC"
    static let source = """
    (function () {
      var post = function (s) { try { window.webkit.messageHandlers.liveBrowserNoVNC.postMessage(s); } catch (e) {} };
      var Socket = window.WebSocket;
      if (Socket) {
        var Watched = function (url, protocols) {
          var socket = protocols === undefined ? new Socket(url) : new Socket(url, protocols);
          socket.addEventListener('open', function () { post('connected'); });
          socket.addEventListener('close', function () { post('disconnected'); });
          return socket;
        };
        Watched.prototype = Socket.prototype;
        ['CONNECTING', 'OPEN', 'CLOSING', 'CLOSED'].forEach(function (k) { Watched[k] = Socket[k]; });
        window.WebSocket = Watched;
      }
      var connected = false;
      var check = function () {
        var c = document.documentElement.classList;
        if (c.contains('noVNC_connected')) { connected = true; }
        else if (connected && !c.contains('noVNC_connecting')) { connected = false; post('disconnected'); }
      };
      new MutationObserver(check).observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
    })();
    """

    /// The page as a remote screen: it never zooms or scrolls itself
    /// (a fixed viewport, `touch-action: none`), so every touch, two
    /// fingers too, goes to noVNC's own gesture handling; and its canvas
    /// has the focus from the start and again once connected, so the first
    /// drag needs no tap first.
    static let touch = """
    (function () {
      var head = document.head || document.documentElement;
      var meta = document.querySelector('meta[name=viewport]');
      if (!meta) { meta = document.createElement('meta'); meta.name = 'viewport'; head.appendChild(meta); }
      meta.content = 'width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no';
      var style = document.createElement('style');
      style.textContent = 'html, body, canvas, #noVNC_container { touch-action: none !important; overscroll-behavior: none !important; -webkit-user-select: none; }';
      head.appendChild(style);
      var focus = function () {
        var canvas = document.querySelector('#noVNC_container canvas') || document.querySelector('canvas');
        if (!canvas) { return false; }
        if (!canvas.hasAttribute('tabindex')) { canvas.setAttribute('tabindex', '-1'); }
        try { canvas.focus({ preventScroll: true }); } catch (e) { canvas.focus(); }
        return document.activeElement === canvas;
      };
      window.liveBrowserFocusCanvas = focus;
      focus();
      new MutationObserver(function () {
        if (document.documentElement.classList.contains('noVNC_connected')) { focus(); }
      }).observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
      // noVNC adds its canvas once it connects; until then, look again
      // a few times.
      var tries = 0;
      var look = setInterval(function () { if (focus() || ++tries > 40) { clearInterval(look); } }, 250);
    })();
    """

    var disconnected: (() -> Void)?

    func install(in configuration: WKWebViewConfiguration) {
        let content = configuration.userContentController
        content.removeScriptMessageHandler(forName: Self.name)
        content.add(Relay(self), name: Self.name)
        content.addUserScript(WKUserScript(source: Self.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: Self.touch, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    func received(_ body: Any) {
        if body as? String == "disconnected" { disconnected?() }
    }

    /// The content controller keeps its handler: this keeps the watch
    /// weakly.
    private final class Relay: NSObject, WKScriptMessageHandler {
        weak var watch: LiveBrowserNoVNCWatch?
        init(_ watch: LiveBrowserNoVNCWatch) { self.watch = watch }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { watch?.received(message.body) }
        }
    }
}

// MARK: Yolo's line

/// "⛨ Yolo mode enabled" under the full screen's header while the bridge
/// approves by itself: clear, in the minimized line's font, in yolo's
/// orange. Taps go through to the page; the shield switches it off.
final class LiveBrowserYoloLine: UIView {
    let label = UILabel()
    var style: TextStyle = TextStyles.composerStatus { didSet { render() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        label.textAlignment = .center
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityIdentifier = "live-browser-yolo-line"
        render()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The words with the filled shield before them, in `font` and `color`.
    static func text(_ words: String, font: UIFont, color: UIColor, attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        let shield = UIImage(systemName: "bolt.shield.fill", withConfiguration: UIImage.SymbolConfiguration(font: font))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
        let line = NSMutableAttributedString()
        if let shield {
            line.append(NSAttributedString(attachment: NSTextAttachment(image: shield)))
            line.append(NSAttributedString(string: " "))
        }
        line.append(NSAttributedString(string: words))
        var all = attributes
        all[.font] = font
        all[.foregroundColor] = color
        line.addAttributes(all, range: NSRange(location: 0, length: line.length))
        return line
    }

    private func render() {
        let attributes = style.attributes(color: .liveBrowserYolo, alignment: .center, lineBreakMode: .byTruncatingTail)
        label.attributedText = Self.text(Strings.LiveBrowser.yoloEnabled, font: style.font, color: .liveBrowserYolo, attributes: attributes)
        accessibilityLabel = Strings.LiveBrowser.yoloEnabled
        setNeedsLayout()
    }

    /// Its text's height.
    var height: CGFloat { ceil(max(label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).height, 20)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
    }
}

// MARK: The red line

/// "Live browser · Watching ●": the composer status row's right, its dot at
/// the card's edge, in the row's font. A tap opens the player. A small
/// Dismiss before the words while the agent waits on the person
/// (`LiveBrowserDock.dismissWait`).
final class LiveBrowserIndicatorView: UIControl {
    private let dot = StatusDotView()
    private let label = UILabel()
    let dismissButton = LiveBrowserIndicatorView.makeDismissButton()
    var showsDismiss = false {
        didSet {
            guard showsDismiss != oldValue else { return }
            dismissButton.isHidden = !showsDismiss
            accessibilityCustomActions = showsDismiss ? [UIAccessibilityCustomAction(name: Strings.LiveBrowser.Wait.dismiss) { [weak self] _ in
                self?.onDismiss?()
                return true
            }] : nil
            setNeedsLayout()
        }
    }
    var onDismiss: (() -> Void)?
    /// Dismiss's room before the words.
    private static let dismissGap: CGFloat = 8
    /// The status row's style, as the host scales it.
    var style: TextStyle = TextStyles.composerStatus { didSet { render() } }
    var text: String? { didSet { if text != oldValue { render() } } }
    private var row: AgentInputLayout.StatusRow?

    override init(frame: CGRect) {
        super.init(frame: frame)
        dot.backgroundColor = UIColor(Palette.statusError)
        dot.isUserInteractionEnabled = false
        label.isUserInteractionEnabled = false
        addSubview(label)
        addSubview(dot)
        dismissButton.isHidden = true
        dismissButton.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .touchUpInside)
        addSubview(dismissButton)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "live-browser-indicator"
    }

    /// A small capsule saying Dismiss, in the line's red.
    private static func makeDismissButton() -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = Strings.LiveBrowser.Wait.dismiss
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = UIColor(Palette.statusError)
        configuration.baseForegroundColor = UIColor(Palette.statusError)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = Fonts.ui(.semiBold, size: 12)
            return attributes
        }
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "live-browser-dismiss-wait"
        return button
    }

    /// Dismiss's size while it shows; zero while not.
    private var dismissSize: CGSize {
        guard showsDismiss else { return .zero }
        return dismissButton.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func render() {
        let color = UIColor(Palette.statusError)
        label.attributedText = text.map { text in
            let line = NSMutableAttributedString(attributedString: style.attributedString(text, color: color, lineBreakMode: .byTruncatingTail))
            // Yolo's words, while on, in yolo's orange.
            let yolo = (text as NSString).range(of: Strings.LiveBrowser.yoloEnabled)
            if yolo.location != NSNotFound { line.addAttribute(.foregroundColor, value: UIColor.liveBrowserYolo, range: yolo) }
            return line
        }
        accessibilityLabel = text
        dot.isPulsing = text != nil
        setNeedsLayout()
    }

    /// The text's size, measured; nil while hidden.
    var textSize: CGSize? {
        guard !isHidden, text != nil else { return nil }
        let size = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        guard showsDismiss else { return size }
        let dismiss = dismissSize
        return CGSize(width: size.width + dismiss.width + Self.dismissGap, height: max(size.height, dismiss.height))
    }

    /// At `row` (in the superview's coordinates); nil hides it.
    func place(_ row: AgentInputLayout.StatusRow?) {
        self.row = row
        guard let row else { return }
        setLayoutFrame(row.frame)
        var text = row.text.offsetBy(dx: -row.frame.minX, dy: -row.frame.minY)
        if showsDismiss {
            // Dismiss first, the words after it, cut short before it is.
            let dismiss = dismissSize
            dismissButton.frame = CGRect(x: text.minX, y: text.midY - dismiss.height / 2, width: dismiss.width, height: dismiss.height)
            let taken = dismiss.width + Self.dismissGap
            text = CGRect(x: text.minX + taken, y: text.minY, width: max(0, text.width - taken), height: text.height)
        }
        label.frame = text
        dot.frame = row.dot.offsetBy(dx: -row.frame.minX, dy: -row.frame.minY)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // The row is 20 tall: a finger gets 12 more above and below.
        bounds.insetBy(dx: -8, dy: -12).contains(point)
    }
}

// MARK: The player

/// The floating picture: ✕ and the menu at the bar's left, full screen and
/// bigger or smaller at its right, Take over or Release in its middle, the
/// status under the picture. Dragged, it lands in the nearest corner; a
/// grip flush in either bottom corner resizes it.
final class LiveBrowserPlayerView: UIView, UIGestureRecognizerDelegate {
    var onClose: (() -> Void)?
    var onFullScreen: (() -> Void)?
    var onResize: (() -> Void)?
    var onAction: (() -> Void)?
    /// The menu's End browser.
    var onEnd: (() -> Void)?
    /// The menu's Sleep browser.
    var onSleep: (() -> Void)?
    /// Yolo's shield: whether it is on, and turning it over.
    var yoloOn: (() -> Bool)?
    var onYolo: (() -> Void)?
    var onTap: (() -> Void)?
    var onDrop: ((CGPoint) -> Void)?
    /// A grip's pan: the grip's corner, the pan's state and how far it
    /// went, in the superview's points.
    var onGrip: ((LiveBrowserDockLayout.Corner, UIGestureRecognizer.State, CGPoint) -> Void)?
    /// VoiceOver's increment (+1) or decrement (-1) of the grip.
    var onGripStep: ((Int) -> Void)?
    var chooser: UIMenu? { didSet { setNeedsLayout() } } // addons: Browser or Desktop (`MiniChooser`)
    let chooseButton = MiniChooser.button() // addons
    /// A grip is being dragged: the size shows over the picture.
    var isResizing = false { didSet { if isResizing != oldValue { setNeedsLayout() } } }
    /// Whether Release is what's offered: the dock's word, which knows
    /// this app took control under the agent's asking (`takeover`).
    var holdsControl: (() -> Bool)?
    var big = false { didSet { resize.setImage(UIImage(systemName: big ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"), for: .normal); resize.accessibilityLabel = big ? Strings.LiveBrowser.smaller : Strings.LiveBrowser.bigger } }
    /// Taking or giving back control, ending: the spinner shows.
    var isBusy = false { didSet { updateSpinner() } }
    /// The feed waits for a frame (none yet, or the bridge slow to make
    /// the next): the spinner shows over the last one, small or big.
    private(set) var isWaiting = false { didSet { if isWaiting != oldValue { updateSpinner() } } }
    /// The spinner is showing (tests).
    var isSpinning: Bool { !spinner.isHidden }
    private(set) var isDragging = false

    private let bar = UIView()
    private let picture = UIImageView()
    private let message = UILabel()
    private let close = LiveBrowserPlayerView.overlayButton("xmark")
    /// A square with arrows out, apart at a glance from ⇲ beside it,
    /// which only makes the player big or small in the chat.
    private let full = LiveBrowserPlayerView.overlayButton("arrow.up.backward.and.arrow.down.forward.square", pointSize: 15)
    private let resize = LiveBrowserPlayerView.overlayButton("arrow.up.left.and.arrow.down.right")
    /// End browser, away from Take over and Release: behind a menu, and
    /// asked about again before anything ends.
    let menuButton = LiveBrowserPlayerView.overlayButton("ellipsis")
    /// The browser's yolo switch, beside the menu: the bar's own, as the
    /// player has no header.
    let yoloButton = LiveBrowserPlayerView.overlayButton("bolt.shield")
    /// "Yolo mode enabled" (or "Yolo", narrow) over the picture's corner
    /// while the bridge approves by itself: clear, in yolo's orange.
    let yoloBadge = UILabel()
    /// Whether the badge says it all (tests).
    private(set) var yoloBadgeWords = Strings.LiveBrowser.yoloEnabled
    private let footer = UIView()
    private let pillDot = UIView()
    private let pill = UILabel()
    private let action = UIButton(type: .system)
    /// What the action says (Take control, Release, Review, …), and its
    /// glyph on a bar too narrow for the words.
    private var actionTitle = ""
    private var actionSymbol = "hand.tap"
    /// Whether the glyph shows now; nil, not laid out since it changed.
    private var actionCompact: Bool?
    private let spinner = UIActivityIndicatorView(style: .medium)
    /// The grips, one per corner `layout.grips` names; the unused hidden.
    private(set) var gripViews: [LiveBrowserResizeGrip] = []
    /// The picture's size while a grip is dragged.
    private let badge = UILabel()
    private(set) var layout: LiveBrowserDockLayout?
    /// The browser ended: nothing left to end.
    private var isOver = false
    private var frameBytes: Data?
    /// The picture shown now (tests).
    var shownImage: UIImage? { picture.image }
    private var dragStart = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        typealias M = LiveBrowserDockLayout.Metrics
        accessibilityIdentifier = "live-browser-player"
        backgroundColor = UIColor(Palette.cardFill)
        layer.cornerRadius = M.radius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = UIColor(Palette.divider).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        // The whole frame, never cropped: the layout fits the picture to
        // the frame's aspect, so no bars show once a frame came.
        picture.contentMode = .scaleAspectFit
        picture.clipsToBounds = true
        picture.backgroundColor = UIColor(Palette.surfaceHigh)
        picture.isUserInteractionEnabled = true
        picture.accessibilityIdentifier = "live-browser-picture"
        // The bar takes the top corners: the picture is square under it.
        bar.layer.cornerRadius = M.radius
        bar.layer.cornerCurve = .continuous
        bar.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        bar.backgroundColor = UIColor(Palette.cardFill)
        bar.accessibilityIdentifier = "live-browser-player-bar"
        message.font = Fonts.ui(.medium, size: 11)
        message.textColor = UIColor(Palette.cardDetail)
        message.textAlignment = .center
        message.numberOfLines = 3
        pillDot.layer.cornerRadius = 3
        pill.font = Fonts.ui(.semiBold, size: 11)
        pill.textColor = UIColor(Palette.cardTitle)
        action.titleLabel?.font = Fonts.ui(.semiBold, size: 12)
        action.accessibilityIdentifier = "live-browser-player-action"
        action.addAction(UIAction { [weak self] _ in self?.onAction?() }, for: .touchUpInside)
        close.accessibilityLabel = Strings.LiveBrowser.close
        close.accessibilityIdentifier = "live-browser-player-close"
        close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        full.accessibilityLabel = Strings.LiveBrowser.fullScreen
        full.accessibilityIdentifier = "live-browser-player-full-screen"
        full.addAction(UIAction { [weak self] _ in self?.onFullScreen?() }, for: .touchUpInside)
        resize.accessibilityIdentifier = "live-browser-player-resize"
        resize.addAction(UIAction { [weak self] _ in self?.onResize?() }, for: .touchUpInside)
        menuButton.accessibilityLabel = Strings.LiveBrowser.more
        menuButton.accessibilityIdentifier = "live-browser-player-menu"
        menuButton.showsMenuAsPrimaryAction = true
        menuButton.menu = UIMenu(children: [
            UIMenu(options: .displayInline, children: [
                UIAction(title: Strings.LiveBrowser.showHelp, image: UIImage(systemName: "questionmark.circle"),
                         identifier: UIAction.Identifier("live-browser-player-help")) { [weak self] _ in self?.showHelp() },
            ]),
            UIAction(title: Strings.LiveBrowser.sleepBrowser, image: UIImage(systemName: "moon.zzz")) { [weak self] _ in self?.onSleep?() },
            UIAction(title: Strings.LiveBrowser.endBrowser, image: UIImage(systemName: "xmark.octagon"), attributes: .destructive) { [weak self] _ in self?.onEnd?() },
        ])
        yoloButton.accessibilityLabel = Strings.LiveBrowser.yoloMenu
        yoloButton.accessibilityIdentifier = "live-browser-player-yolo"
        yoloButton.addAction(UIAction { [weak self] _ in self?.onYolo?() }, for: .touchUpInside)
        // Held, each says what it does over the player, clear of the hand.
        HoldTip.attach(to: close, title: Strings.LiveBrowser.close, detail: Strings.LiveBrowser.Tip.close, placement: .above)
        // The bar has no room for a "?": the menu has "Show button help".
        HoldTip.attach(to: menuButton, title: Strings.LiveBrowser.more, detail: Strings.LiveBrowser.Tip.playerMore, placement: .above)
        HoldTip.attach(to: yoloButton, title: Strings.LiveBrowser.yoloMenu, detail: Strings.LiveBrowser.yoloHint, placement: .above)
        HoldTip.attach(to: full, title: Strings.LiveBrowser.fullScreen, detail: Strings.LiveBrowser.Tip.fullScreen, placement: .above)
        HoldTip.attach(to: resize, title: Strings.LiveBrowser.bigger, detail: Strings.LiveBrowser.Tip.resize, placement: .above)
        HoldTip.attach(to: action, title: Strings.LiveBrowser.takeControl, detail: Strings.LiveBrowser.Tip.takeControl, placement: .above)
        spinner.color = .white
        spinner.isHidden = true
        spinner.hidesWhenStopped = false
        // A dark disc: white alone is lost on a light page.
        spinner.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        spinner.bounds = CGRect(x: 0, y: 0, width: 36, height: 36)
        spinner.layer.cornerRadius = 18
        spinner.accessibilityIdentifier = "live-browser-player-spinner"
        badge.font = Fonts.ui(.semiBold, size: 12)
        badge.textColor = .white
        badge.textAlignment = .center
        badge.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        badge.layer.cornerRadius = 8
        badge.layer.masksToBounds = true
        badge.isHidden = true
        badge.accessibilityIdentifier = "live-browser-player-size"
        yoloBadge.textAlignment = .right
        yoloBadge.backgroundColor = .clear
        yoloBadge.isHidden = true
        yoloBadge.accessibilityIdentifier = "live-browser-player-yolo-badge"
        for view in [bar, picture, message, footer, close, full, resize, menuButton, yoloButton, action, spinner, badge, yoloBadge] as [UIView] { addSubview(view) }
        addSubview(chooseButton) // addons
        for view in [pillDot, pill] as [UIView] { footer.addSubview(view) }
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

    /// A button on the bar over the picture: the glyph alone, in the
    /// card's colours, on a 44-point target.
    private static func overlayButton(_ symbol: String, pointSize: CGFloat = 13) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold))
        configuration.baseForegroundColor = UIColor(Palette.cardTitle)
        configuration.contentInsets = .zero
        return UIButton(configuration: configuration)
    }

    /// Whether the menu (End browser) is on the bar: not on a narrow
    /// player, where full screen has it.
    var showsMenu: Bool { !menuButton.isHidden }

    /// Every bar button's tip at once, over the player.
    func showHelp() {
        HoldTip.showAll(for: [close, menuButton, yoloButton, action, full, resize], placement: .above)
    }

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
        bar.frame = layout.bar
        picture.frame = layout.picture
        message.frame = layout.picture.insetBy(dx: 8, dy: 8)
        close.frame = layout.close
        full.frame = layout.fullScreen ?? .zero
        full.isHidden = layout.fullScreen == nil
        resize.frame = layout.resize ?? .zero
        resize.isHidden = layout.resize == nil
        menuButton.frame = layout.menu ?? .zero
        menuButton.isHidden = layout.menu == nil || isOver
        yoloButton.frame = layout.yolo ?? .zero
        yoloButton.isHidden = layout.yolo == nil || isOver
        // The whole words where they fit the picture, else "Yolo".
        let yoloFont = Fonts.ui(.semiBold, size: 11)
        let whole = LiveBrowserYoloLine.text(Strings.LiveBrowser.yoloEnabled, font: yoloFont, color: .liveBrowserYolo)
        let words = ceil(whole.size().width) <= layout.picture.width - 24 ? Strings.LiveBrowser.yoloEnabled : Strings.LiveBrowser.yoloBadge
        if words != yoloBadgeWords || yoloBadge.attributedText == nil {
            yoloBadgeWords = words
            yoloBadge.attributedText = words == Strings.LiveBrowser.yoloEnabled ? whole : LiveBrowserYoloLine.text(words, font: yoloFont, color: .liveBrowserYolo)
        }
        let yoloWidth = ceil(yoloBadge.sizeThatFits(CGSize(width: layout.picture.width, height: 18)).width)
        yoloBadge.frame = CGRect(x: layout.picture.maxX - yoloWidth - 8, y: layout.picture.minY + 6, width: yoloWidth, height: 18)
        // Over the picture's middle; above the words when there are some.
        spinner.center = CGPoint(x: layout.picture.midX, y: layout.picture.midY - (message.isHidden ? 0 : 34))
        footer.frame = layout.footer
        MiniChooser.place(chooseButton, in: layout, menu: chooser) // addons
        let pad = M.footerPadding
        let height = layout.footer.height
        // Take control in the bar's middle, its words where they fit, else
        // its glyph; on a bar too narrow for it, the footer's middle.
        let font = action.titleLabel?.font ?? Fonts.ui(.semiBold, size: 12)
        let textWidth = ceil((actionTitle as NSString).size(withAttributes: [.font: font]).width) + 16
        if let slot = MiniChooser.room(layout.control, beside: chooseButton) { // addons: clear of the chooser
            let fits = textWidth <= slot.width
            showAction(compact: !fits)
            let width = fits ? textWidth : M.button
            action.frame = CGRect(x: (slot.midX - width / 2).rounded(), y: slot.minY, width: width, height: slot.height)
        } else {
            showAction(compact: false)
            let width = min(layout.footer.width - 2 * pad, textWidth)
            action.frame = CGRect(x: (layout.footer.midX - width / 2).rounded(), y: layout.footer.minY, width: width, height: height)
        }
        // The status at the footer's left, clear of the grips in its
        // corners.
        let pill = layout.showsPill && layout.control != nil
        self.pill.isHidden = !pill
        pillDot.isHidden = !pill
        let leading = layout.grips.contains { $0.corner.isLeft } ? M.grip : pad + 2
        pillDot.frame = CGRect(x: leading, y: (height - 6) / 2, width: 6, height: 6)
        self.pill.frame = CGRect(x: pillDot.frame.maxX + 6, y: 0, width: max(0, layout.footer.width - M.grip - pillDot.frame.maxX - 6), height: height)
        // The big player runs edge to edge: square, no side border.
        layer.cornerRadius = layout.radius
        bar.layer.cornerRadius = layout.radius
        layer.borderWidth = layout.isBig ? 0 : 1
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layout.radius).cgPath
        layoutGrips(layout)
    }

    /// A grip per corner the layout names, the first one VoiceOver's; and
    /// the size over the picture while one is dragged.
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

    /// The move pan leaves a grip's touch to the grip.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is LiveBrowserResizeGrip)
    }

    /// The feed as it is now: the latest picture, the status, the button.
    func show(_ feed: LiveBrowserFeed) {
        if feed.frame != frameBytes {
            frameBytes = feed.frame
            picture.image = feed.frame.flatMap(UIImage.init(data:))
        }
        let state = feed.phase.state
        let text: String? = switch feed.phase {
        case .unavailable: Strings.LiveBrowser.unavailable
        case .ended: Strings.LiveBrowser.ended
        case .expired: Strings.LiveBrowser.expired
        case .unreachable where picture.image == nil: Strings.LiveBrowser.unreachable
        case .live(let state) where state.asleep: Strings.LiveBrowser.asleep
        case .live(let state) where state.starting: Strings.LiveBrowser.startingBrowser
        case .dormant(let state): Strings.LiveBrowser.dormant(state.title ?? state.url)
        case .notResponding: Strings.LiveBrowser.notResponding
        default: nil
        }
        message.text = text
        message.isHidden = text == nil
        picture.alpha = text == nil ? 1 : 0.25
        isWaiting = feed.isWaiting
        let status = LiveBrowserDock.status(feed.phase) ?? Strings.LiveBrowser.endedStatus
        pill.text = status
        pillDot.backgroundColor = UIColor(state?.asleep == true || state == nil ? Palette.textSecondary : LiveBrowserPlayerView.color(state?.status))
        let held = holdsControl?() ?? (state?.status == .user)
        let title = switch feed.phase {
        case .dormant: Strings.LiveBrowser.checkAgain
        case .notResponding: Strings.LiveBrowser.retry
        default: state?.pendingApproval != nil ? Strings.LiveBrowser.review : held ? Strings.LiveBrowser.release : Strings.LiveBrowser.takeOver
        }
        actionTitle = title
        actionSymbol = switch feed.phase {
        case .dormant, .notResponding: "arrow.clockwise"
        default: state?.pendingApproval != nil ? "checkmark.shield" : held ? "hand.raised.slash" : "hand.tap"
        }
        actionCompact = nil
        action.accessibilityLabel = title
        action.isEnabled = !feed.phase.isOver
        isOver = feed.phase.isOver
        menuButton.isHidden = layout?.menu == nil || isOver
        let yolo = state?.autoApprove == true
        yoloBadge.isHidden = isOver || !yolo
        yoloButton.isHidden = layout?.yolo == nil || isOver
        yoloButton.configuration?.image = UIImage(systemName: yolo ? "bolt.shield.fill" : "bolt.shield",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        yoloButton.configuration?.baseForegroundColor = yolo ? .liveBrowserYolo : UIColor(Palette.cardTitle)
        yoloButton.isSelected = yolo
        yoloButton.accessibilityValue = yolo ? Strings.LiveBrowser.yoloOn : Strings.LiveBrowser.yoloOff
        let tip = switch feed.phase {
        case .dormant, .notResponding: Strings.LiveBrowser.Tip.retry
        default: state?.pendingApproval != nil ? Strings.LiveBrowser.Tip.review : held ? Strings.LiveBrowser.Tip.releaseControl : Strings.LiveBrowser.Tip.takeControl
        }
        HoldTip.update(action, title: title, detail: tip)
        accessibilityLabel = [Strings.LiveBrowser.title, status].joined(separator: ", ")
        accessibilityValue = state?.status.rawValue ?? "\(feed.phase)"
        setNeedsLayout()
    }

    /// Take control's words, or its glyph where the bar has no room for
    /// them; the words are its VoiceOver label either way.
    private func showAction(compact: Bool) {
        guard compact != actionCompact else { return }
        actionCompact = compact
        action.setTitle(compact ? nil : actionTitle, for: .normal)
        action.setImage(compact ? UIImage(systemName: actionSymbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)) : nil, for: .normal)
    }

    private func updateSpinner() {
        let spins = isBusy || isWaiting
        guard spins == spinner.isHidden else { return }
        spinner.isHidden = !spins
        if spins { spinner.startAnimating() } else { spinner.stopAnimating() }
        if spins { bringSubviewToFront(spinner) }
    }

    static func color(_ status: LiveBrowserState.Status?) -> ColorToken {
        switch status {
        case .watching?: Palette.success
        case .takeover?: Palette.warningText
        case .user?: Palette.iconBlue
        case .done?, nil: Palette.textSecondary
        }
    }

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

    /// Asked for again while it shows.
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
            // A flick carries it a little further than the finger let go.
            let landing = CGPoint(x: center.x + velocity.x * 0.15, y: center.y + velocity.y * 0.15)
            onDrop?(landing)
        default: break
        }
    }
}

/// A resize grip: a window's corner grip, flush inside one of the
/// player's bottom corners, three short diagonal lines in the label's secondary
/// colour on no chip, apart at a glance from ⤢'s arrows. A pan on it
/// resizes the player; for VoiceOver it is adjustable, a step wider or
/// narrower each swipe.
final class LiveBrowserResizeGrip: UIView {
    var corner: LiveBrowserDockLayout.Corner = .bottomRight { didSet { if corner != oldValue { setNeedsLayout() } } }
    var onPan: ((UIGestureRecognizer.State, CGPoint) -> Void)?
    var onStep: ((Int) -> Void)?
    private let lines = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "live-browser-player-grip"
        accessibilityLabel = Strings.LiveBrowser.resizePlayer
        accessibilityHint = Strings.LiveBrowser.resizeHint
        accessibilityTraits = .adjustable
        lines.fillColor = nil
        lines.lineWidth = 1.5
        lines.lineCap = .round
        layer.addSublayer(lines)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(panned(_:))))
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.colour() }
        colour()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func colour() {
        lines.strokeColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection).cgColor
    }

    /// The lines run across the corner, 5 in from its edges, clear of a
    /// floating player's rounded corner, mirrored at the left.
    override func layoutSubviews() {
        super.layoutSubviews()
        lines.frame = bounds
        let inset: CGFloat = 5
        let y = bounds.maxY - inset
        let x = corner.isLeft ? bounds.minX + inset : bounds.maxX - inset
        let out: CGFloat = corner.isLeft ? 1 : -1
        let path = UIBezierPath()
        for length in [4, 8, 12] as [CGFloat] {
            path.move(to: CGPoint(x: x + out * length, y: y))
            path.addLine(to: CGPoint(x: x, y: y - length))
        }
        lines.path = path.cgPath
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        onPan?(pan.state, pan.translation(in: superview?.superview))
    }

    override func accessibilityIncrement() { onStep?(1) }
    override func accessibilityDecrement() { onStep?(-1) }
}

// MARK: The transcript's chip

/// A live link in the transcript: a 44-point chip that opens the chat's
/// player, or says a newer browser replaced it.
final class LiveBrowserChipView: UIControl {
    nonisolated static let height: CGFloat = 44
    static let maxWidth: CGFloat = 320

    private(set) var link: LiveBrowserLink?
    private weak var dock: LiveBrowserDock?
    private let box = UIView()
    private let dot = UIView()
    private let title = UILabel()
    private let detail = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "pip.enter"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        box.backgroundColor = UIColor(Palette.cardFill)
        box.layer.cornerRadius = 12
        box.layer.cornerCurve = .continuous
        box.layer.borderWidth = 1
        box.layer.borderColor = UIColor(Palette.divider).cgColor
        box.isUserInteractionEnabled = false
        dot.layer.cornerRadius = 4
        title.font = Fonts.ui(.semiBold, size: 14)
        title.textColor = UIColor(Palette.cardTitle)
        title.text = Strings.LiveBrowser.indicator
        detail.font = Fonts.ui(.regular, size: 13)
        detail.textColor = UIColor(Palette.cardDetail)
        detail.lineBreakMode = .byTruncatingTail
        chevron.tintColor = UIColor(Palette.textSecondary)
        chevron.contentMode = .scaleAspectFit
        addSubview(box)
        for view in [dot, title, detail, chevron] as [UIView] { view.isUserInteractionEnabled = false; box.addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "live-browser-chip"
        addAction(UIAction { [weak self] _ in self?.tapped() }, for: .touchUpInside)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.box.layer.borderColor = UIColor(Palette.divider).cgColor
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func apply(_ link: LiveBrowserLink?) {
        guard link != self.link else { return }
        self.link = link
        render()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let dock = window == nil ? nil : findDock()
        guard dock !== self.dock else { return render() }
        if let old = self.dock { NotificationCenter.default.removeObserver(self, name: LiveBrowserDock.didChange, object: old) }
        self.dock = dock
        if let dock { NotificationCenter.default.addObserver(self, selector: #selector(dockChanged), name: LiveBrowserDock.didChange, object: dock) }
        render()
    }

    @objc private func dockChanged() { render() }

    /// Its link isn't the chat's newest any more.
    var isReplaced: Bool {
        guard let link, let current = dock?.link else { return false }
        // The same browser at another origin is the same browser.
        return current.id != link.id
    }

    private func render() {
        let status: String
        let color: ColorToken
        if isReplaced {
            status = Strings.LiveBrowser.replaced
            color = Palette.textSecondary
        } else if let feed = dock?.feed, feed.link.id == link?.id {
            status = LiveBrowserDock.status(feed.phase) ?? Strings.LiveBrowser.endedStatus
            // Red only while the bridge says it runs.
            color = dock?.browserRuns == true ? Palette.statusError : Palette.textSecondary
        } else {
            // A link in the text says nothing of whether it runs.
            status = Strings.LiveBrowser.open
            color = Palette.textSecondary
        }
        detail.text = status
        dot.backgroundColor = UIColor(color)
        alpha = isReplaced ? 0.6 : 1
        accessibilityLabel = "\(Strings.LiveBrowser.indicator), \(status)"
        accessibilityValue = isReplaced ? "replaced" : status
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = min(bounds.width, Self.maxWidth)
        box.frame = CGRect(x: 0, y: 0, width: width, height: min(bounds.height, Self.height))
        let h = box.bounds.height
        dot.frame = CGRect(x: 12, y: (h - 8) / 2, width: 8, height: 8)
        chevron.frame = CGRect(x: width - 12 - 18, y: (h - 18) / 2, width: 18, height: 18)
        let titleWidth = min(title.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: h)).width, chevron.frame.minX - dot.frame.maxX - 16)
        title.frame = CGRect(x: dot.frame.maxX + 8, y: 0, width: max(0, titleWidth), height: h)
        detail.frame = CGRect(x: title.frame.maxX + 6, y: 0, width: max(0, chevron.frame.minX - 8 - title.frame.maxX - 6), height: h)
    }

    private func tapped() {
        guard let link, let dock = dock ?? findDock() else { return }
        dock.open(link)
    }

    private func findDock() -> LiveBrowserDock? {
        var responder: UIResponder? = self
        while let current = responder {
            if let host = current as? LiveBrowserDockHosting { return host.liveBrowserDock }
            responder = current.next
        }
        return nil
    }
}
#endif
