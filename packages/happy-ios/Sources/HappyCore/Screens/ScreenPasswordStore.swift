import Foundation

/// The VNC password of each machine's display, as the person typed it once:
/// service `happy-ios:screen-vnc`, account `<machineId>/<screenId>`, on this
/// device only. The value is never logged, and nothing but the viewer reads it.
public struct ScreenPasswordStore: Sendable {
    public static let service = "happy-ios:screen-vnc"
    private let backend: any KeychainBackend

    public init(backend: any KeychainBackend) { self.backend = backend }

    private func query(_ machineId: String, _ screenId: String) -> KeychainItemQuery {
        let data = Data("\(machineId)/\(screenId)".utf8)
        return KeychainItemQuery(service: Self.service, account: data, generic: data)
    }

    /// The display's password; nil when none is kept or the Keychain can't
    /// be read (locked), which only means the person is asked again.
    public func password(machineId: String, screenId: String) -> String? {
        guard let data = try? backend.copyData(query(machineId, screenId)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The display's password, else one kept for another display of the
    /// same machine on the same server (one VNC server, one password).
    public func password(machineId: String, screen: Screen, among screens: [Screen]) -> String? {
        if let own = password(machineId: machineId, screenId: screen.id) { return own }
        for other in screens where other.id != screen.id && other.host.lowercased() == screen.host.lowercased() && other.port == screen.port {
            if let shared = password(machineId: machineId, screenId: other.id) { return shared }
        }
        return nil
    }

    public func save(_ password: String, machineId: String, screenId: String) throws {
        let data = Data(password.utf8)
        let item = query(machineId, screenId)
        if try backend.add(item, data: data, accessibility: .afterFirstUnlockThisDeviceOnly) == .duplicate {
            try backend.update(item, data: data, accessibility: .afterFirstUnlockThisDeviceOnly)
        }
    }

    /// Forgets the display's password, and any other display's on the same
    /// server, so the shared fallback doesn't bring it straight back.
    public func forget(machineId: String, screen: Screen, among screens: [Screen] = []) {
        backend.delete(query(machineId, screen.id))
        for other in screens where other.id != screen.id && other.host.lowercased() == screen.host.lowercased() && other.port == screen.port {
            backend.delete(query(machineId, other.id))
        }
    }
}
