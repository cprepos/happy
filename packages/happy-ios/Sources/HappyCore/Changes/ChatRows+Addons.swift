import Foundation

// Our additions to `ChatSnapshotFacts`, kept out of `ChatRows.swift` so
// upstream merges don't conflict there; the upstream file keeps the stored
// fields (an extension can't add them) and one call in its init.

extension ChatSnapshotFacts {
    /// The chat's one live view and its newest navigate, in the messages
    /// loaded (oldest first): the newest live browser the agent linked
    /// (`LiveBrowserLink.latest`), from a browser tool's result or the
    /// agent's words, and the newest navigate (`LiveBrowserNavigate`), a
    /// new one bringing the red line up. A later message wins a tie. The
    /// link carries the computer the newest browser tool result names
    /// (`LiveBrowserBox`), so it opens through that computer.
    static func liveBrowserFacts(in messages: [ChatMessage]) -> (LiveBrowserLink?, LiveBrowserNavigate?) {
        var live: LiveBrowserLink?
        var newestLive = Int64.min
        var navigate: LiveBrowserNavigate?
        var newestNavigate = Int64.min
        var box: LiveBrowserBox?
        var newestBox = Int64.min
        for message in messages {
            switch message {
            case .toolCall(let call):
                // The bridge puts a session's live link in every browser tool's result.
                let at = call.tool.completedAt ?? call.tool.createdAt
                if at >= newestBox, let named = LiveBrowserBox.latest(inResult: call.tool.result) {
                    newestBox = at
                    box = named
                }
                if at >= newestLive, let link = LiveBrowserLink.latest(inResult: call.tool.result) {
                    newestLive = at
                    live = link
                }
                if at >= newestNavigate, let found = LiveBrowserNavigate(id: call.tool.callId ?? call.id, tool: call.tool.name, input: call.tool.input, result: call.tool.result) {
                    newestNavigate = at
                    navigate = found
                }
            case .agentText(let text) where !text.isThinking:
                if text.createdAt >= newestLive, LiveBrowserLink.mayContainLink(text.text), let link = LiveBrowserLink.latest(in: [text.text]) {
                    newestLive = text.createdAt
                    live = link
                }
            default:
                break
            }
        }
        if live != nil, let box { live?.box = box }
        return (live, navigate)
    }
}
