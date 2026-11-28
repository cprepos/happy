import Foundation
import HappyStore
import HappyWire

// Our additions to `ProjectHomeData`, kept out of ProjectHomeList.swift so
// upstream merges don't conflict there; the upstream file only calls in, one
// line per call site marked `// addons`.
//
// Grouped by host (`sessionListGrouping: 'machine'`) there is one more cut:
// under each computer come its bots and tasks as above, then its chats as
// flat rows, with no cards and no tree. The archive is the same.

extension ProjectHomeData {
    /// The chats grouped by host, in place of the projects: live first,
    /// then by the last meaningful message (the init's `sortLive`).
    static func hostChats(_ sessions: [SessionRecord]) -> [SessionRecord] {
        sessions.sorted { a, b in
            if a.active != b.active { return a.active }
            if a.lastActivityAt != b.lastActivityAt { return a.lastActivityAt > b.lastActivityAt }
            return a.id < b.id
        }
    }

    /// A section's chats grouped by host. No heading of their own: the gap
    /// parts their card from the bots' and tasks' above, and is dropped when
    /// there are none.
    static func hostChatRows(_ section: MachineSection, key: String) -> [ProjectHomeRow] {
        guard !section.chats.isEmpty else { return [] }
        return [.section(id: "chats:\(key)", label: .projects)] + section.chats.map(ProjectHomeRow.chat)
    }
}

extension ProjectHomeData.MachineSection {
    /// A chat grouped by host joins its computer's section.
    mutating func addChat(_ row: SessionRow) {
        chats.append(row)
        lastActivityAt = max(lastActivityAt, row.lastActivityAt)
    }

    /// The section's last chat closes it without a hairline.
    mutating func closeChats() {
        for chat in chats.indices {
            chats[chat].showsDivider = chat < chats.count - 1
        }
    }
}
