import Foundation

// Ours (addons): the device secret taint, kept out of LiveBrowserFeed.swift
// so upstream merges don't conflict there.
//
// Isolation: the taint call carries no body. It only tells the bridge that
// a secret from the user's own password manager went into this link's
// browser, so the bridge refuses the agent's read-back of the page (as
// after a filler fill). No value, no length, no field name ever goes here.

extension LiveBrowserLink {
    /// POSTed, with no body, after the phone typed or pasted a device
    /// secret into this browser: the bridge marks its session tainted.
    /// Answers `{ok, ...state}` with `device_secret_tainted: true`; 409
    /// `no_session` while the link has no browser session.
    public var taintURL: URL { url.appendingPathComponent("taint") }
}

extension LiveBrowserFeed {
    /// `POST /live/<id>/taint` at the active origin, through `transport`
    /// (the feed's own is private to it). Throws unless the bridge says
    /// the session is now tainted: a caller delivers nothing on a throw.
    public func taint(through transport: LiveBrowserTransport) async throws {
        let url = activeLink.taintURL
        let data = try await Self.within(requestTimeout) {
            try await transport.send(method: "POST", url: url, body: nil, accept: "application/json")
        }
        guard let answer = try? JSONDecoder().decode(TaintAnswer.self, from: data),
              answer.ok == true, answer.tainted == true else { throw BrowserError.malformed }
    }
}

private struct TaintAnswer: Decodable {
    var ok: Bool?
    var tainted: Bool?
    private enum CodingKeys: String, CodingKey {
        case ok
        case tainted = "device_secret_tainted"
    }
}
