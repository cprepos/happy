import Foundation

// Our additions to `HomeListModel`, kept out of HomeDerivation.swift so
// upstream merges don't conflict there; the upstream file only calls in, one
// line per call site marked `// addons`.

extension HomeListModel {
    /// A chat grouped by host draws what the flat list's row draws: its
    /// line changes and harness name, no time, and its draft mark.
    static func hostChat(_ session: SessionRow, draftSessionIds: Set<String>) -> SessionRow {
        var session = session
        session.lastActivityAt = 0
        session.hasDraft = draftSessionIds.contains(session.id)
        return session
    }
}
