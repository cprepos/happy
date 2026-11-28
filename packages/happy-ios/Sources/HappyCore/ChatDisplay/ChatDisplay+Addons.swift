import Foundation

// Our additions to `ChatDisplay`, kept out of `ChatDisplay.swift` so
// upstream merges don't conflict there; `workGroups` calls in, one line
// marked `// addons`.

extension ChatDisplay {
    /// An agent's request card (`AgentRequest`) is never folded into
    /// "Worked for …": the agent's turn ends as soon as it asks, and the
    /// card waits for the person after that.
    static func isAgentRequest(_ message: ChatMessage) -> Bool {
        if case .toolCall(let call) = message { return AgentRequest.isRequestTool(call.tool.name) }
        return false
    }
}
