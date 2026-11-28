import Foundation

/// One part of a credential a sink can deliver.
public enum CredentialField: String, CaseIterable, Hashable, Sendable {
    case username, password, totp
}

/// A credential the user approved in their own password manager, on its
/// way to one sink. Deliberately not Codable, and it prints, debug-prints
/// and reflects (`dump`, `Mirror`) as redacted. Each field is a byte buffer
/// of its own that `wipe()` zeroes; `deinit` wipes too.
///
/// Never log it, put it in a session message, analytics, a crash report,
/// disk or the Keychain. Read a field only inside `withBytes`.
public final class Credential: @unchecked Sendable {
    private let lock = NSLock()
    private var username: UnsafeMutableRawBufferPointer?
    private var password: UnsafeMutableRawBufferPointer?
    private var totp: UnsafeMutableRawBufferPointer?

    /// Copies each field's UTF-8 into a buffer of its own. The strings
    /// passed in can't be zeroed: let them go as soon as this returns.
    public init(username: String?, password: String?, totp: String?) {
        self.username = username.map(Self.copy)
        self.password = password.map(Self.copy)
        self.totp = totp.map(Self.copy)
    }

    deinit { wipe() }

    /// Whether the field is held (present and not wiped).
    public func has(_ field: CredentialField) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return buffer(field) != nil
    }

    /// Whether every field has been wiped (or was never there).
    public var isWiped: Bool {
        lock.lock(); defer { lock.unlock() }
        return username == nil && password == nil && totp == nil
    }

    /// The field's UTF-8 bytes for the length of `body`, nil when it isn't
    /// held. Don't keep the pointer or copy the bytes into anything that
    /// outlives `body`, and don't call back into this credential from it.
    public func withBytes<R>(_ field: CredentialField, _ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R? {
        lock.lock(); defer { lock.unlock() }
        guard let held = buffer(field) else { return nil }
        return try body(UnsafeRawBufferPointer(held))
    }

    /// Zeroes and frees every field. Safe to call more than once.
    public func wipe() {
        lock.lock(); defer { lock.unlock() }
        for held in [username, password, totp] {
            guard let held else { continue }
            Self.zero(held)
            held.deallocate()
        }
        username = nil
        password = nil
        totp = nil
    }

    private func buffer(_ field: CredentialField) -> UnsafeMutableRawBufferPointer? {
        switch field {
        case .username: return username
        case .password: return password
        case .totp: return totp
        }
    }

    private static func copy(_ text: String) -> UnsafeMutableRawBufferPointer {
        var text = text
        return text.withUTF8 { utf8 in
            // At least one byte, so an empty field still has an address to free.
            let base = UnsafeMutableRawPointer.allocate(byteCount: max(utf8.count, 1), alignment: 1)
            base.initializeMemory(as: UInt8.self, repeating: 0, count: max(utf8.count, 1))
            if let source = utf8.baseAddress, utf8.count > 0 {
                base.copyMemory(from: source, byteCount: utf8.count)
            }
            return UnsafeMutableRawBufferPointer(start: base, count: utf8.count)
        }
    }

    private static func zero(_ buffer: UnsafeMutableRawBufferPointer) {
        guard let base = buffer.baseAddress, buffer.count > 0 else { return }
        #if canImport(Darwin)
        _ = memset_s(base, buffer.count, 0, buffer.count)
        #else
        buffer.initializeMemory(as: UInt8.self, repeating: 0)
        #endif
    }
}

extension Credential: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "Credential(redacted)" }
    public var debugDescription: String { "Credential(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child](), displayStyle: .class) }
}
