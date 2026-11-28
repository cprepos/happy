import Foundation

extension Screen {
    /// The VNC server as a tunnel destination; nil for a host or port the
    /// proxy could never carry.
    public var authority: BrowserPolicy.Authority? {
        guard (1...65535).contains(port) else { return nil }
        let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        guard !bare.isEmpty, !bare.contains("/"), !bare.contains("@") else { return nil }
        let literal = bare.contains(":") ? "[\(bare)]" : bare
        return URL(string: "http://\(literal):\(port)").flatMap(BrowserPolicy.Authority.init(url:))
    }

    /// Whether the display is served on the computer's own loopback.
    public var isLoopback: Bool {
        authority.map(BrowserDestinations.isLoopback) ?? false
    }
}

extension AgentClient {
    /// A raw TCP tunnel to `target` through `network`'s proxy: no
    /// websockify, the bytes are the server's own. Unlike `browserTunnel`,
    /// whatever arrives with the CONNECT answer is kept, since an RFB
    /// server speaks first and its greeting can share that read.
    public func screenTunnel(_ network: BrowserNetwork, target: BrowserPolicy.Authority) async throws -> any BrowserStream {
        guard let path = network.path else { throw BrowserError.forbidden }
        let stream: any BrowserStream
        do { stream = try await transport.proxyTunnel(path, credential: token) } catch {
            if error is CancellationError || error is BrowserError || error is AgentClientError { throw error }
            throw BrowserError.unavailable
        }
        do {
            let head = "CONNECT \(target.text) HTTP/1.1\r\nHost: \(target.text)\r\n\r\n"
            try await stream.write(Data(head.utf8))
            let (response, rest) = try await BrowserRelay.head(stream)
            let status = Int(response.line.split(separator: " ").dropFirst().first ?? "") ?? 502
            guard status == 200 else {
                var body = Data(rest)
                if let length = response.value("content-length").flatMap(Int.init), length <= 65536 {
                    while body.count < length, let bytes = try? await stream.read(maximumBytes: length - body.count), !bytes.isEmpty { body.append(bytes) }
                }
                if BrowserCompute.gone(status: status, body: body) { throw BrowserError.computeGone }
                if status == 403, BrowserTunnel.code(body) == "destination_not_allowed" { throw BrowserError.outsideNetwork }
                throw BrowserError.upstream(status)
            }
            return rest.isEmpty ? stream : PrefixedBrowserStream(stream, prefix: Data(rest))
        } catch {
            await stream.close()
            throw error
        }
    }
}

/// A stream that first hands back bytes already read off it.
actor PrefixedBrowserStream: BrowserStream {
    nonisolated let authority: String
    private let base: any BrowserStream
    private var prefix: Data

    init(_ base: any BrowserStream, prefix: Data) {
        self.base = base
        self.authority = base.authority
        self.prefix = prefix
    }

    func read(maximumBytes: Int) async throws -> Data {
        guard prefix.isEmpty else {
            let count = min(max(maximumBytes, 1), prefix.count)
            let head = Data(prefix.prefix(count))
            prefix = Data(prefix.dropFirst(count))
            return head
        }
        return try await base.read(maximumBytes: maximumBytes)
    }

    func write(_ data: Data) async throws { try await base.write(data) }
    func close() async { prefix = Data(); await base.close() }
    func abort() async { prefix = Data(); await base.abort() }
}
