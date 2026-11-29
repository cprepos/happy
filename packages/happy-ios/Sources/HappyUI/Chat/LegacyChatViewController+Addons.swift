#if canImport(UIKit)
import HappyCore
import HappyLayout
import HappyStore
import UIKit

// Our additions to `LegacyChatViewController`, kept out of the upstream file
// so upstream merges don't conflict there; the upstream file only calls in,
// one line per call site marked `// addons`.

/// A Happy CLI chat's live browser: the dock, and what the chat last told
/// it. An extension can't hold stored properties, so the screen keeps this
/// one object (`LegacyChatViewController.liveBrowser`).
@MainActor
final class LegacyChatLiveBrowser {
    /// The chat's live browser: its red line standing on the composer's
    /// card, as on an agent's chat, its player over the dock.
    let dock: LiveBrowserDock
    /// The transcript's newest live link.
    var transcriptLink: LiveBrowserLink?
    /// The transcript's newest navigate, as given the dock once loaded.
    var navigate: LiveBrowserNavigate?
    var navigateLoaded = false
    /// The paired computers, watched while the chat is shown: a chat routed
    /// before they were read at launch, or before one was paired, found no
    /// computer and asked nothing; it routes again when they change.
    var computersObservation: AccountsObservation?

    init(dock: LiveBrowserDock) {
        self.dock = dock
    }
}

extension LegacyChatViewController: LiveBrowserDockHosting {
    var liveBrowserDock: LiveBrowserDock? { liveDock }
}

extension LegacyChatViewController {
    // MARK: Live browser

    /// Where the screen keeps its `LegacyChatLiveBrowser`.
    private static var liveBrowserKey: UInt8 = 0

    /// Made on first use, as a lazy property would be: the dock takes the
    /// chat's id as it is then.
    var liveBrowser: LegacyChatLiveBrowser {
        if let kept = objc_getAssociatedObject(self, &Self.liveBrowserKey) as? LegacyChatLiveBrowser { return kept }
        let dock = LiveBrowserDock(host: self, chatKey: "session.\(chatId)")
        dock.onLayoutChange = { [weak self] in
            self?.measureLiveBrowserLine()
            self?.refreshMiniHeader()
            self?.view.setNeedsLayout()
        }
        // The full screen's wait bar shows the chat where it is answered.
        dock.onShowWait = { [weak self] in self?.scrollToNewest() }
        let made = LegacyChatLiveBrowser(dock: dock)
        objc_setAssociatedObject(self, &Self.liveBrowserKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        // One mini player at a time: the browser's or the desktop's.
        shareMiniSlot(with: dock)
        return made
    }

    var liveDock: LiveBrowserDock { liveBrowser.dock }

    /// The red line's words came, went or changed: measured in the status
    /// row's style, and the composer keeps room for them.
    func measureLiveBrowserLine() {
        guard let session = composer as? SessionComposerView else { return }
        liveDock.indicator.style = session.statusStyle
        session.liveBrowserText = liveDock.indicator.textSize
    }

    /// On screen: the dock follows the chat, and the paired computers are
    /// watched so the chat routes again when they change.
    func liveBrowserWillAppear() {
        liveDock.setOnScreen(true)
        desktopDock.setOnScreen(true)
        routeLiveBrowser()
        if liveBrowser.computersObservation == nil {
            liveBrowser.computersObservation = context.account.observeAccounts { [weak self] _ in
                guard let self, self.appeared else { return }
                self.routeLiveBrowser()
            }
        }
    }

    /// Off screen: the dock stops, and gives control back when closed. The
    /// desktop stays on while its full screen covers the chat, pauses
    /// otherwise, and disconnects when the chat closes.
    func liveBrowserDidDisappear() {
        liveDock.setOnScreen(false)
        desktopDock.setOnScreen(desktopDock.showsFullScreen)
        liveBrowser.computersObservation?.cancel()
        liveBrowser.computersObservation = nil
        // Closed, not covered: control taken here goes back.
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            liveDock.hostClosed()
            desktopDock.hostClosed()
        }
    }

    /// What the screen's layout gets of the red line: the composer's card it
    /// stands on, and its measured text. Only a session composer has one.
    func liveBrowserCard(_ shown: any ChatComposerView, width: CGFloat) -> CGRect? {
        (shown as? SessionComposerView)?.cardFrame(fitting: width)
    }

    func liveBrowserText(_ shown: any ChatComposerView) -> CGSize? {
        shown is SessionComposerView ? liveDock.indicator.textSize : nil
    }

    /// The red line where the screen's layout put it, and the player over
    /// the card of the composer shown.
    func layoutLiveBrowser(_ line: ChatStatusLineLayout.Row?, composer shown: any ChatComposerView) {
        liveDock.indicator.place(line)
        if let session = shown as? SessionComposerView {
            let anchor = session.liveBrowserAnchor
            let card = session.convert(anchor.card, to: view)
            let top = session.convert(CGPoint(x: 0, y: anchor.top), to: view).y
            liveDock.layoutPlayer(card: card, anchor: top)
            desktopDock.layoutPlayer(card: card, anchor: top)
        }
    }

    /// The chat's newest live link in its transcript, read through the
    /// computer the dock decides for the chat (`route(_:through:)`), and
    /// its newest navigate once the history has loaded: a navigate in what
    /// loads as the chat opens is none the dock is told of as new.
    func updateLiveBrowser(_ facts: ChatSnapshotFacts) {
        let state = liveBrowser
        let link = facts.liveBrowser
        // The box the link names counts too: it decides the computer.
        let linkChanged = link != state.transcriptLink || link?.box != state.transcriptLink?.box
        let navigateChanged = facts.isLoaded && (!state.navigateLoaded || facts.liveNavigate != state.navigate)
        guard linkChanged || navigateChanged else { return }
        state.transcriptLink = link
        if linkChanged { routeLiveBrowser() }
        if facts.isLoaded {
            state.navigateLoaded = true
            state.navigate = facts.liveNavigate
            liveDock.update(link: link, navigate: facts.liveNavigate)
        } else {
            liveDock.update(link: link)
        }
    }

    /// Names the chat to its live browser once its record is read: a bot's
    /// mirror goes by its bot's workspace, a CLI session by its folder's,
    /// both through the paired computer the chat's newest browser result
    /// names (`LiveBrowserBox`), else the one whose bridge has the chat;
    /// never by host name. Also called when a
    /// record is read after the screen appeared, or one now names another
    /// machine: the live browser is routed then, not left waiting for the
    /// transcript's next link.
    func routeLiveBrowser() {
        guard !isComposing, let record = session.record else { return }
        liveDock.route(.session(record), through: .machine(account, context: context, box: liveBrowser.transcriptLink?.box))
        refreshDesktopAvailability()
    }

    // MARK: Links

    /// A link in the transcript, through the paired computer the chat's
    /// newest browser result names, else the one named like its machine's
    /// host (`LegacyLinkRoute`); never one the person is asked for. The
    /// machine is read off the main thread; one the store doesn't have
    /// leaves the session's own recorded host to name it.
    func openChatLink(_ url: URL) {
        let record = session.record
        let machineId = record.flatMap(LegacyBrowserRoute.machineId)
        let store = account.store
        let box = liveBrowser.transcriptLink?.box
        Task { @MainActor [weak self] in
            let machine = await Task.detached(priority: .userInitiated) {
                machineId.flatMap { try? store.machine(id: $0) }
            }.value
            guard let self else { return }
            let owner = await Self.legacyLinkOwner(record, context: context)
            openLegacyLink(url, session: record, machine: machine, box: box, owner: owner, context: context)
        }
    }
}

// MARK: The header's phone

extension LegacyChatViewController {
    /// The header's phone, beside Compose: the relay voice on this chat,
    /// exactly as the blue voice line over the composer starts it. With no
    /// voice running a tap starts one on this chat; while one runs the tap
    /// opens its sheet (mute, close), as tapping the blue line does: both
    /// go through `VoiceCoordinator.start`. The phone is blue while the
    /// voice runs (`CallBarButtonItem.relayVoiceTint`).
    var voiceCallItem: UIBarButtonItem {
        HeaderBar.callItem { [weak self] in self?.startVoiceFromHeader() }
    }

    private func startVoiceFromHeader() {
        view.endEditing(true)
        VoiceCoordinator.shared.start(account: account, sessionId: chatId, presenting: self)
    }
}
#endif
