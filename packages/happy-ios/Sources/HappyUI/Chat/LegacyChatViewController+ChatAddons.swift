#if canImport(UIKit)
import HappyCore
import HappyStore
import UIKit

// Our additions to `LegacyChatViewController` other than the live browser
// (which is in LegacyChatViewController+Addons.swift), kept out of the
// upstream file so upstream merges don't conflict there; the upstream file
// only calls in, one line per call site marked `// addons`.

/// What the screen's addons keep between calls. An extension can't hold
/// stored properties, so the screen keeps this one object
/// (`LegacyChatViewController.chatAddons`).
@MainActor
final class LegacyChatAddons {
    // Desktop history

    /// A Claude Desktop chat's own `desktop-load-history` call
    /// (`DesktopHistoryButtonState`): one at a time.
    var desktopHistoryLoad: DesktopHistoryButtonState.Load = .idle
    /// Counts the chats the screen has ended (`resetDesktopHistory`): a
    /// load that answers for one left is dropped.
    var desktopHistoryGeneration = 0
    /// The older end and the placeholder show the load again.
    var desktopHistoryChanged: (@MainActor () -> Void)?

    // Refresh

    /// The list's pull, which Command-R and the header's tap run too.
    weak var pull: PullToRefresh?

    // Questions

    /// The question tools still waiting for their data, and the one pull of
    /// the sessions that goes after it if they go on waiting.
    var questionsAwaiting: Set<String> = []
    let questionRefetch = LegacyChatTaskHolder()

    // Resume

    /// One Resume, from the tap until the agent is back.
    var resumeProgress = ResumeProgress()
    var resumeWait: Task<Void, Never>?
    /// The dock's bars show the resume again.
    var resumeChanged: (@MainActor () -> Void)?
}

/// A task cancelled when its holder goes, with the screen.
final class LegacyChatTaskHolder {
    var task: Task<Void, Never>?

    deinit {
        task?.cancel()
    }
}

extension LegacyChatViewController {
    /// Where the screen keeps its `LegacyChatAddons`.
    private static var chatAddonsKey: UInt8 = 0

    /// Made on first use, as a lazy property would be.
    var chatAddons: LegacyChatAddons {
        if let kept = objc_getAssociatedObject(self, &Self.chatAddonsKey) as? LegacyChatAddons { return kept }
        let made = LegacyChatAddons()
        objc_setAssociatedObject(self, &Self.chatAddonsKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    // MARK: Desktop history

    /// Load previous history, from the older end and from the empty chat's
    /// placeholder; `changed` shows the load on both again.
    func installDesktopHistory(_ olderEnd: ChatOlderEndView, _ placeholder: ChatPlaceholderView, changed: @escaping @MainActor () -> Void) {
        chatAddons.desktopHistoryChanged = changed
        olderEnd.onHistoryAction = { [weak self] in self?.loadDesktopHistory() }
        placeholder.onHistoryAction = { [weak self] in self?.loadDesktopHistory() }
    }

    /// What the older end offers of a Claude Desktop chat's history.
    func desktopHistory(reachedOldest: Bool) -> DesktopHistoryButtonState {
        DesktopHistoryButtonState.resolve(metadata: session.metadata, reachedOldest: reachedOldest, load: chatAddons.desktopHistoryLoad)
    }

    /// The empty chat's placeholder with Load previous history in it.
    /// Nothing in the store: the oldest page is reached once the server has
    /// nothing either (`ChatEmptyContent`).
    func withDesktopHistory(_ content: ChatPlaceholderView.Content) -> ChatPlaceholderView.Content {
        guard case .empty(let state, let paging, _) = content else { return content }
        return .empty(state, paging, history: DesktopHistoryButtonState.resolve(metadata: session.record?.metadata, reachedOldest: true, load: chatAddons.desktopHistoryLoad))
    }

    /// The chat ended: a load still running is for the chat left.
    func resetDesktopHistory(_ olderEnd: ChatOlderEndView) {
        chatAddons.desktopHistoryGeneration += 1
        chatAddons.desktopHistoryLoad = .idle
        olderEnd.history = .hidden
    }

    /// Load previous history: `desktop-load-history` with no params. A
    /// spinner while it runs and Retry if it fails; on success the messages
    /// and the lower `before` arrive by sync, so nothing else is done. The
    /// same call from the older end and from the empty chat's placeholder.
    func loadDesktopHistory() {
        let state = chatAddons
        guard state.desktopHistoryLoad != .running else { return }
        let generation = state.desktopHistoryGeneration
        let sessionId = chatId
        let load = services.loadDesktopHistory
        state.desktopHistoryLoad = .running
        state.desktopHistoryChanged?()
        Task { [weak self] in
            let failed: Bool
            do { try await load(sessionId); failed = false } catch { failed = true }
            guard let self, self.chatAddons.desktopHistoryGeneration == generation else { return }
            self.chatAddons.desktopHistoryLoad = failed ? .failed : .idle
            self.chatAddons.desktopHistoryChanged?()
        }
    }

    // MARK: Refresh

    /// Pull-to-refresh on the transcript: armed only at its true top.
    func installPullToRefresh(_ ultra: ChatUltraListAdapter) {
        let pull = PullToRefresh(list: ultra.list) { [weak self] in
            await self?.refreshChat() ?? .offline
        }
        pull.isEnabled = { [weak self] in self?.pullMayRefresh ?? false }
        ultra.pull = pull
        chatAddons.pull = pull
    }

    /// A pull may arm only at the true top: no older page on its way and
    /// no grown window still to render, so it never fights the paging.
    var pullMayRefresh: Bool {
        guard !ComposeChat.isComposeId(chatId), !PendingChats.isPendingChatId(chatId) else { return false }
        return historyPager?.olderStatus(windowReachesOldest: reachesOldest) != .loading
            && windowRequests.grows == appliedGrows
    }

    /// Pull-to-refresh's work: the account's link and this chat's messages
    /// asked again, and an older page that failed asked for again once the
    /// link is back.
    func refreshChat() async -> RefreshOutcome {
        let outcome = await account.refresh(scope: .chat(chatId))
        if outcome == .refreshed, let historyPager,
           historyPager.olderStatus(windowReachesOldest: reachesOldest) == .error {
            historyPager.olderAction()
        }
        return outcome
    }

    /// The pull's refresh without the pull: Command-R, or the header's
    /// status tapped while it is not online.
    func refresh() {
        guard pullMayRefresh else { return }
        chatAddons.pull?.refresh()
    }

    /// Command-R (`keyCommands`).
    @objc func refreshFromKeyboard() { refresh() }

    /// While the header's status says the link is down a tap refreshes
    /// instead of opening the chat's info.
    func refreshOnHeaderTap(_ header: ChatHeaderView) {
        let open = header.onOpen
        header.onOpen = { [weak self] in
            guard let self else { return }
            if link != .online { refresh() } else { open?() }
        }
    }

    // MARK: Questions

    /// A question form's written answer and its X (`ChatRowAction`).
    func questionTapped(_ action: ChatRowAction) {
        switch action {
        case .questionCustom(let toolId, let questionId, let text):
            guard let form = questionForms[toolId]?.form else { return }
            var state = questionDrafts[toolId] ?? ChatQuestionState(form: form)
            state.form = form
            guard state.canInteract, !state.submitting else { return }
            state.selections.custom[questionId] = text
            questionDrafts[toolId] = state
            scheduleMeasure()
        case .questionDismiss(let toolId):
            dismissQuestion(toolId)
        default:
            break
        }
    }

    /// Sends a question form's answers. The summary shows at once; if the
    /// answer fails, the form comes back as it was and an alert says why.
    /// In place of upstream's `submitQuestion`, which sends no written
    /// answers and shows no alert: check that one on each upstream merge.
    func submitQuestionAnswers(_ toolId: String) {
        guard let entry = questionForms[toolId], let reply = entry.form.reply else { return }
        let (tool, form) = (entry.tool, entry.form)
        var state = questionDrafts[toolId] ?? ChatQuestionState(form: form)
        state.form = form
        guard state.canInteract, !state.submitting, state.selections.allAnswered(form.questions) else { return }
        let answers = state.selections.answers(form.questions)
        let written = state.selections.written(form.questions)
        state.sent = state.selections.shown(form.questions)
        state.submitting = true
        questionDrafts[toolId] = state
        scheduleMeasure()
        let controls = services.controls
        let sessionId = self.chatId
        Task { [weak self] in
            var failure: (any Error)?
            do {
                switch reply {
                case .permission(let id):
                    let input = InlineQuestionForm.askUserQuestionInput(tool, answers: answers)
                    try await controls.allow(sessionId: sessionId, permissionId: id, mode: nil, allowedTools: nil, decision: .approved, updatedInput: input)
                case .communication(let id, let kind):
                    try await controls.answerQuestion(sessionId: sessionId, id: id, answers: InlineQuestionForm.communicationAnswers(form.questions, answers: answers, written: written), kind: kind)
                }
            } catch {
                failure = error
            }
            guard let self, var state = self.questionDrafts[toolId] else { return }
            state.submitting = false
            if failure != nil { state.sent = nil }
            self.questionDrafts[toolId] = state
            self.scheduleMeasure()
            if let failure {
                var front: UIViewController = self
                while let presented = front.presentedViewController { front = presented }
                Alerts.show(Strings.AgentQuestion.submitFailed, QuestionAnswerFailure.reason(failure), on: front)
            }
        }
    }

    /// The X on a question form: closes it without an answer, telling the
    /// agent to carry on rather than the default refusal's stop. If that
    /// fails, the form stays as it was, and can still be answered.
    func dismissQuestion(_ toolId: String) {
        guard let entry = questionForms[toolId], let reply = entry.form.reply else { return }
        var state = questionDrafts[toolId] ?? ChatQuestionState(form: entry.form)
        state.form = entry.form
        guard state.canInteract, !state.submitting else { return }
        state.submitting = true
        questionDrafts[toolId] = state
        scheduleMeasure()
        let controls = services.controls
        let sessionId = self.chatId
        Task { [weak self] in
            var failed = false
            do {
                switch reply {
                case .permission(let id):
                    try await controls.deny(sessionId: sessionId, permissionId: id, mode: nil, allowedTools: nil, decision: nil, reason: InlineQuestionForm.dismissReason)
                case .communication(let id, let kind):
                    try await controls.cancelQuestion(sessionId: sessionId, id: id, kind: kind)
                }
            } catch {
                failed = true
            }
            guard let self, var state = self.questionDrafts[toolId] else { return }
            state.submitting = false
            if !failed { state.dismissedHere = true }
            self.questionDrafts[toolId] = state
            self.scheduleMeasure()
        }
    }

    /// Two seconds after a question starts waiting for its data, pulls the
    /// sessions once: on a live socket nothing else brings back an agent state
    /// update that went missing. Only a newly waiting question asks again, so
    /// this can't loop.
    func scheduleQuestionRefetch(_ awaiting: Set<String>) {
        let state = chatAddons
        let added = !awaiting.subtracting(state.questionsAwaiting).isEmpty
        state.questionsAwaiting = awaiting
        if awaiting.isEmpty {
            state.questionRefetch.task?.cancel()
            return
        }
        guard added else { return }
        state.questionRefetch.task?.cancel()
        let refresh = services.refreshSessions
        state.questionRefetch.task = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    /// The chat switched: no question of the one left waits any more.
    func resetQuestionRefetch() {
        chatAddons.questionsAwaiting = []
        chatAddons.questionRefetch.task?.cancel()
    }

    // MARK: Resume

    /// The hint's Resume runs `resumeUntilAgentBack` in place of upstream's
    /// `resume`, which stops spinning once the machine answers: check that
    /// one on each upstream merge. `changed` updates the dock's bars.
    func installResumeProgress(_ hint: ChatInactiveHintView, changed: @escaping @MainActor () -> Void) {
        chatAddons.resumeChanged = changed
        hint.onResume = { [weak self] in self?.resumeUntilAgentBack() }
    }

    /// The hint's spinner.
    var resumeSpinning: Bool { chatAddons.resumeProgress.isSpinning }

    /// The dock's bars are updated: a hint gone ends the wait for the agent.
    func resumeHintChanged(_ hint: InactiveSessionHint?) {
        if hint == nil, chatAddons.resumeProgress.agentCameBack() { chatAddons.resumeWait?.cancel() }
    }

    /// The chat switched: the resume of the one left is forgotten.
    func resetResumeProgress() {
        chatAddons.resumeWait?.cancel()
        chatAddons.resumeProgress = ResumeProgress()
    }

    /// useSessionQuickActions' performResume: one at a time, spinning until
    /// it is done; a failure is an alert. The session reconnects under its
    /// own id, so the hint just goes once it is back. The machine answers
    /// before the agent's first heartbeat, so it keeps spinning until then
    /// rather than offering Resume again.
    func resumeUntilAgentBack() {
        let state = chatAddons
        guard let record = session.record, state.resumeProgress.begin() else { return }
        let resume = services.resume
        let machine = session.machine
        state.resumeChanged?()
        Task { [weak self] in
            do {
                let opened = try await resume(record, machine)
                guard let self else { return }
                if opened == self.chatId {
                    self.chatAddons.resumeProgress.machineAnswered()
                    self.waitForAgent()
                } else {
                    self.chatAddons.resumeProgress.finished()
                    if let opened { self.push(.session(id: opened), context: self.context) }
                }
            } catch {
                self?.chatAddons.resumeProgress.finished()
                if let self { DetailActionAlert.show(error, on: self) }
            }
            self?.chatAddons.resumeChanged?()
        }
    }

    /// An agent that never shows up gets its Resume back.
    func waitForAgent() {
        let state = chatAddons
        state.resumeWait?.cancel()
        state.resumeWait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ResumeProgress.agentWaitSeconds))
            guard !Task.isCancelled, let self else { return }
            self.chatAddons.resumeProgress.finished()
            self.chatAddons.resumeChanged?()
        }
    }

    // MARK: Rig activity

    /// The rig's activity bar with the running agents in it, in place of
    /// upstream's indicators alone. With `hides`, the bar goes when it has
    /// nothing to show. Returns whether what it draws changed.
    @discardableResult
    func showRigActivity(_ bar: ChatRigActivityView, running: [SubagentInfo], hides: Bool = true) -> Bool {
        let changed = bar.show(RigActivityIndicator.indicators(session.metadata), running: running)
        if hides { bar.isHidden = bar.content.isEmpty }
        return changed
    }

    // MARK: Compose mode

    /// A new chat's Mode row (`LegacyComposeMode`): its name, and a menu
    /// only once the computers are known.
    func updateComposeMode(_ target: NewWorkPanel, _ compose: LegacyComposeStart) {
        target.modeTitle = compose.modeName
        target.modeRow.accessibilityLabel = compose.modeLabel
        // While the computers arrive the row shows the default, not a menu.
        target.modeRow.isEnabled = !compose.isStarting && compose.modeChip != nil
    }
}
#endif
