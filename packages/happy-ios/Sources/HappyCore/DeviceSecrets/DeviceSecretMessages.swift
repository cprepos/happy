import Foundation

// Session messages from the agent about screens and device secrets.
// Mirror happy-cli's `src/addons/screens/messages.ts`. They never carry a
// secret value: the agent can only ask, and gets no reply.

/// What the agent says the credential is for. Untrusted text: shown to the
/// user as the agent's words, never used to pick a vault item.
public struct DeviceSecretHint: Decodable, Hashable, Sendable {
    public var host: String?
    public var label: String?

    public init(host: String? = nil, label: String? = nil) {
        self.host = host
        self.label = label
    }
}

/// Where the credential goes: a machine's display, or a live browser.
public enum DeviceSecretTarget: Decodable, Hashable, Sendable {
    case screen(machineId: String, screenId: String)
    case browser(linkId: String)

    private enum CodingKeys: String, CodingKey { case kind, machineId, screenId, linkId }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "screen":
            self = .screen(machineId: try c.decode(String.self, forKey: .machineId), screenId: try c.decode(String.self, forKey: .screenId))
        case "browser":
            self = .browser(linkId: try c.decode(String.self, forKey: .linkId))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown device secret target kind \(other)")
        }
    }
}

/// `{type: "device-secret-request", requestId, hint, target}`: the agent asks
/// the user for a credential from their own password manager.
public struct DeviceSecretRequest: Decodable, Hashable, Sendable {
    public static let messageType = "device-secret-request"

    public var requestId: String
    public var hint: DeviceSecretHint
    public var target: DeviceSecretTarget

    public init(requestId: String, hint: DeviceSecretHint, target: DeviceSecretTarget) {
        self.requestId = requestId
        self.hint = hint
        self.target = target
    }

    private enum CodingKeys: String, CodingKey { case type, requestId, hint, target }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        guard type == Self.messageType else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Not a \(Self.messageType): \(type)")
        }
        requestId = try c.decode(String.self, forKey: .requestId)
        hint = try c.decode(DeviceSecretHint.self, forKey: .hint)
        target = try c.decode(DeviceSecretTarget.self, forKey: .target)
    }
}

/// `{type: "screen-request-human", requestId, reason, machineId?, screenId?}`:
/// the agent asks the user to watch, or take control of, a desktop.
public struct ScreenRequestHuman: Decodable, Hashable, Sendable {
    public static let messageType = "screen-request-human"

    public var requestId: String
    /// The agent's words; untrusted text.
    public var reason: String
    public var machineId: String?
    public var screenId: String?

    public init(requestId: String, reason: String, machineId: String? = nil, screenId: String? = nil) {
        self.requestId = requestId
        self.reason = reason
        self.machineId = machineId
        self.screenId = screenId
    }

    private enum CodingKeys: String, CodingKey { case type, requestId, reason, machineId, screenId }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        guard type == Self.messageType else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Not a \(Self.messageType): \(type)")
        }
        requestId = try c.decode(String.self, forKey: .requestId)
        reason = try c.decode(String.self, forKey: .reason)
        machineId = try c.decodeIfPresent(String.self, forKey: .machineId)
        screenId = try c.decodeIfPresent(String.self, forKey: .screenId)
    }
}
