import Foundation
import HappyWire

// Our additions to `ChatNormalizer`, kept out of `ChatNormalizer.swift` so
// upstream merges don't conflict there; `normalize` calls in, one line
// marked `// addons`.

/// What an agent asked the person for, from a session event
/// (`{role: "agent", content: {type: "event", data}}`, happy-cli's
/// `src/addons/screens/messages.ts`): to watch or take a desktop, or to fill
/// a credential from their own password manager. It never carries a secret,
/// and the app sends nothing back.
///
/// It reaches the chat as a finished tool row named for it, so the reducer
/// keeps one row per request (the call id is the request id) and the chat
/// draws it as a card (`ChatRowRenderer.agentRequestCard`).
public enum AgentRequest: Hashable, Sendable {
    case screen(ScreenRequestHuman)
    case deviceSecret(DeviceSecretRequest)

    public static let screenToolName = "addons:screen-request-human"
    public static let deviceSecretToolName = "addons:device-secret-request"
    /// Longer ids are not the CLI's (it makes UUIDs).
    static let maxRequestIdLength = 128

    public var requestId: String {
        switch self {
        case .screen(let request): request.requestId
        case .deviceSecret(let request): request.requestId
        }
    }

    /// A row that is one of these cards.
    public static func isRequestTool(_ name: String) -> Bool {
        name == screenToolName || name == deviceSecretToolName
    }

    /// The request a row carries, read again from its input; nil for any
    /// other tool, or an input that no longer decodes.
    public static func from(_ tool: ToolCall) -> AgentRequest? {
        switch tool.name {
        case screenToolName: (try? tool.input.decode(as: ScreenRequestHuman.self)).map(AgentRequest.screen)
        case deviceSecretToolName: (try? tool.input.decode(as: DeviceSecretRequest.self)).map(AgentRequest.deviceSecret)
        default: nil
        }
    }

    /// An event's data as a request: nil for any other event, or one of
    /// ours that doesn't decode or has no usable id.
    static func decode(_ data: JSONValue) -> AgentRequest? {
        let request: AgentRequest
        switch data["type"]?.stringValue ?? "" {
        case ScreenRequestHuman.messageType:
            guard let screen = try? data.decode(as: ScreenRequestHuman.self) else { return nil }
            request = .screen(screen)
        case DeviceSecretRequest.messageType:
            guard let secret = try? data.decode(as: DeviceSecretRequest.self) else { return nil }
            request = .deviceSecret(secret)
        default:
            return nil
        }
        let id = request.requestId
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id.count <= maxRequestIdLength else { return nil }
        return request
    }
}

extension ChatNormalizer {
    /// An agent request event as a finished tool call: the call names the
    /// request (its type and id), so the same request sent twice is one
    /// row; the result settles it, so it never reads as running. The
    /// description is ours, never the agent's words. Nil for every other
    /// event, which `agentEvent` reads as before.
    static func agentRequestBlocks(_ data: JSONValue) -> [NormalizedChatRecord.Block]? {
        guard let request = AgentRequest.decode(data) else { return nil }
        let name: String
        let description: String
        switch request {
        case .screen:
            name = AgentRequest.screenToolName
            description = "The agent asked for you on a desktop"
        case .deviceSecret:
            name = AgentRequest.deviceSecretToolName
            description = "The agent asked for a credential from your password manager"
        }
        let call = "\(name):\(request.requestId)"
        return [
            .call(id: call, name: name, title: nil, input: data, description: description),
            .result(id: call, value: .null, error: false),
        ]
    }
}
