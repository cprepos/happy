import Foundation

/// The default model per computer: a bot or a task starts on its
/// computer's default model, never on one the draft remembers from an
/// earlier compose, unless the person picked one in this compose.
struct NewSessionComposerAddonsState {
    /// The person picked a model in this compose.
    var pickedHere = false
    /// A bot or task the draft kept from an earlier compose has been put on
    /// its computer's default model, once, as this compose opened.
    var startedOnDefaults = false
}

/// Our addons' default model per computer for `NewSessionComposer`, kept
/// out of NewSessionComposer.swift so upstream merges do not conflict
/// there. The state is the one marked stored field there.
extension NewSessionComposer {
    /// Picking Bot or Task on a draft already Happy Agent's: the model is
    /// the computer's default unless one was picked in this compose.
    func addonsStartOnDefaultModel(_ defaults: AgentDefaults.Config?) {
        guard let defaults else { return }
        addonsModelState.startedOnDefaults = true
        guard !addonsModelState.pickedHere, !defaults.modelMode.isEmpty else { return }
        let effort = defaults.effortLevel.flatMap { $0.isEmpty ? nil : $0 }
        guard drafts.draft.modelMode != defaults.modelMode || drafts.draft.effortLevel != effort else { return }
        drafts.setModel(defaults.modelMode, effort: effort)
    }

    /// A bot or a task kept from an earlier compose starts on its
    /// computer's default model, as picking Bot or Task does.
    func addonsStartKeptOnDefaultModel(_ kind: HomeDockKind) {
        guard !addonsModelState.startedOnDefaults, kind != .session, drafts.draft.agentType == .rig,
              let current = choices.currentTarget, current.makes(kind) else { return }
        addonsStartOnDefaultModel(current.happyAgentDefaults)
    }
}
