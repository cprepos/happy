import Foundation

/// Our addons' harness label on the new-session screen, kept out of
/// NewSessionScreenModel.swift so upstream merges do not conflict there.
extension NewSessionScreenModel {
    /// The harness as picked, never Claude's in its place: one without a
    /// label here goes by its own name.
    static func addonsAgentShown(_ agent: String, _ choices: NewSessionChoices) -> (key: String, label: String) {
        (agent, agentLabels[agent] ?? choices.resolvedAgent.name)
    }
}
