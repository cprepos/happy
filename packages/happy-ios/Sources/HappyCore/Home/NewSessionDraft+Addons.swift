import Foundation

/// Our addons' writes to the new-session draft, kept out of
/// NewSessionDraft.swift so upstream merges do not conflict there.
extension NewSessionDraftStore {
    /// A model with the effort it starts on, none being its own default.
    public func setModel(_ mode: String, effort: String?) {
        update {
            $0.modelMode = mode
            $0.effortLevel = effort.flatMap { $0.isEmpty ? nil : $0 }
        }
    }
}
