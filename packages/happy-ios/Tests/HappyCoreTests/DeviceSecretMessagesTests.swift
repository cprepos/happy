import Foundation
import HappyCore
import XCTest

/// The agent's `device-secret-request` (and `screen-request-human`) session
/// messages, as happy-cli's `src/addons/screens/messages.ts` sends them. They
/// only ask: nothing in them, decoded, can carry a secret value, and there is
/// no way to encode one back as a reply.
final class DeviceSecretMessagesTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    // MARK: DeviceSecretRequest

    func testDecodesABrowserRequest() throws {
        let request = try decode(DeviceSecretRequest.self, """
        {"type":"device-secret-request","requestId":"req-1",
         "hint":{"host":"github.com","label":"GitHub work"},
         "target":{"kind":"browser","linkId":"link-9"}}
        """)
        XCTAssertEqual(request, DeviceSecretRequest(
            requestId: "req-1",
            hint: DeviceSecretHint(host: "github.com", label: "GitHub work"),
            target: .browser(linkId: "link-9")
        ))
    }

    func testDecodesAScreenRequest() throws {
        let request = try decode(DeviceSecretRequest.self, """
        {"type":"device-secret-request","requestId":"req-2","hint":{},
         "target":{"kind":"screen","machineId":"m-1","screenId":"s-0"}}
        """)
        XCTAssertEqual(request.requestId, "req-2")
        XCTAssertEqual(request.hint, DeviceSecretHint())
        XCTAssertNil(request.hint.host)
        XCTAssertNil(request.hint.label)
        XCTAssertEqual(request.target, .screen(machineId: "m-1", screenId: "s-0"))
    }

    func testMessageTypeIsTheWireName() {
        XCTAssertEqual(DeviceSecretRequest.messageType, "device-secret-request")
        XCTAssertEqual(ScreenRequestHuman.messageType, "screen-request-human")
    }

    func testRefusesAnotherMessageType() {
        XCTAssertThrowsError(try decode(DeviceSecretRequest.self, """
        {"type":"screen-request-human","requestId":"r","hint":{},"target":{"kind":"browser","linkId":"l"}}
        """))
        XCTAssertThrowsError(try decode(DeviceSecretRequest.self, """
        {"requestId":"r","hint":{},"target":{"kind":"browser","linkId":"l"}}
        """))
    }

    func testRefusesAnUnknownOrIncompleteTarget() {
        XCTAssertThrowsError(try decode(DeviceSecretRequest.self, """
        {"type":"device-secret-request","requestId":"r","hint":{},"target":{"kind":"clipboard"}}
        """))
        XCTAssertThrowsError(try decode(DeviceSecretRequest.self, """
        {"type":"device-secret-request","requestId":"r","hint":{},"target":{"kind":"screen","machineId":"m"}}
        """))
        XCTAssertThrowsError(try decode(DeviceSecretRequest.self, """
        {"type":"device-secret-request","requestId":"r","hint":{},"target":{"kind":"browser"}}
        """))
    }

    func testRefusesAMissingHintOrRequestId() {
        XCTAssertThrowsError(try decode(DeviceSecretRequest.self, """
        {"type":"device-secret-request","requestId":"r","target":{"kind":"browser","linkId":"l"}}
        """))
        XCTAssertThrowsError(try decode(DeviceSecretRequest.self, """
        {"type":"device-secret-request","hint":{},"target":{"kind":"browser","linkId":"l"}}
        """))
    }

    // MARK: No secret fields

    /// An agent (or a tampered message) that puts a value in the request
    /// gets it dropped on decode: no property holds it.
    func testSecretLookingFieldsAreDroppedOnDecode() throws {
        let leaked = "hunter2-should-never-be-kept"
        let request = try decode(DeviceSecretRequest.self, """
        {"type":"device-secret-request","requestId":"r","password":"\(leaked)","secret":"\(leaked)",
         "hint":{"host":"github.com","password":"\(leaked)","username":"\(leaked)","value":"\(leaked)"},
         "target":{"kind":"browser","linkId":"l","password":"\(leaked)"}}
        """)
        XCTAssertFalse(String(reflecting: request).contains(leaked))
        var dumped = ""
        dump(request, to: &dumped)
        XCTAssertFalse(dumped.contains(leaked), dumped)
    }

    func testRequestAndHintHoldOnlyTheirKnownFields() {
        let request = DeviceSecretRequest(requestId: "r", hint: DeviceSecretHint(host: "h", label: "l"), target: .browser(linkId: "x"))
        XCTAssertEqual(Mirror(reflecting: request).children.compactMap(\.label), ["requestId", "hint", "target"])
        XCTAssertEqual(Mirror(reflecting: request.hint).children.compactMap(\.label), ["host", "label"])
    }

    /// Decodable only: nothing builds a reply to the agent from one.
    func testMessagesAreNotEncodable() {
        let types: [Any.Type] = [DeviceSecretRequest.self, DeviceSecretHint.self, DeviceSecretTarget.self, ScreenRequestHuman.self]
        for type in types {
            XCTAssertFalse(type is any Encodable.Type, "\(type) must not be Encodable")
        }
    }

    // MARK: ScreenRequestHuman

    func testDecodesAScreenRequestHuman() throws {
        let full = try decode(ScreenRequestHuman.self, """
        {"type":"screen-request-human","requestId":"h-1","reason":"Approve the login","machineId":"m","screenId":"0"}
        """)
        XCTAssertEqual(full, ScreenRequestHuman(requestId: "h-1", reason: "Approve the login", machineId: "m", screenId: "0"))
        let bare = try decode(ScreenRequestHuman.self, """
        {"type":"screen-request-human","requestId":"h-2","reason":"Look"}
        """)
        XCTAssertNil(bare.machineId)
        XCTAssertNil(bare.screenId)
        XCTAssertThrowsError(try decode(ScreenRequestHuman.self, """
        {"type":"device-secret-request","requestId":"h","reason":"x"}
        """))
    }
}
