import Foundation

// Our additions to `WebSocketTunnel`, kept out of `WebSocketTunnel.swift`
// so upstream merges don't conflict there; `open` and the keepalive call in.

extension WebSocketTunnel {
    /// The longest a ping's write is waited for.
    static let pingDeadline: Duration = .seconds(15)

    /// The keepalive's ping. A ping stuck behind a write that never
    /// finishes would stop the silence check too: past the deadline the
    /// tunnel is dead, `base` is closed and this says false.
    static func ping(_ writer: Writer, closing base: any BrowserStream) async -> Bool {
        do { try await LiveBrowserFeed.within(pingDeadline) { try await writer.send(opcode: 0x9, payload: Data()) } }
        catch BrowserError.timeout { await base.close(); return false }
        catch {}
        return true
    }

    /// The upgrade request's head, its values checked first: none may carry
    /// CR or LF (by unicode scalar), the path no space either, and a refused
    /// value throws `protocolViolation` before anything is written.
    ///
    /// `credential` nil sends no `Authorization` (the live browser's VNC
    /// socket is authorised by its link, not a bearer); `host` replaces the
    /// stream's authority in `Host`; `protocols` go in
    /// `Sec-WebSocket-Protocol`, which websockify wants as `binary`.
    static func upgradeHead(path: String, authority: String, credential: String?, host: String?, protocols: [String], key encodedKey: String) throws -> String {
        let unsafe: (String) -> Bool = { $0.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) }
        guard path.hasPrefix("/"), !path.contains(where: { $0 == "\r" || $0 == "\n" || $0 == " " }),
              !(credential.map(unsafe) ?? false), !(host.map(unsafe) ?? false), host?.isEmpty != true,
              !protocols.contains(where: { $0.isEmpty || unsafe($0) || $0.contains(",") || $0.contains(" ") })
        else { throw WebSocketTunnelError.protocolViolation }
        var head = "GET \(path) HTTP/1.1\r\nHost: \(host ?? authority)\r\n"
        if let credential { head += "Authorization: Bearer \(credential)\r\n" }
        head += "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: \(encodedKey)\r\nSec-WebSocket-Version: 13\r\n"
        if !protocols.isEmpty { head += "Sec-WebSocket-Protocol: \(protocols.joined(separator: ", "))\r\n" }
        head += "\r\n"
        return head
    }
}
