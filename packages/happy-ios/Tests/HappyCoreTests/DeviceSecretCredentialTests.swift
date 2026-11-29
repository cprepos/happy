import Foundation
import HappyCore
import XCTest

/// A device secret's `Credential`: each field held in a buffer of its own,
/// read only inside `withBytes`, never encodable, and printed, debug-printed,
/// dumped and reflected as redacted. `wipe()` drops every field.
final class DeviceSecretCredentialTests: XCTestCase {
    private let username = "alice@example.com"
    private let password = "hunter2-Sup3r-s3cret"
    private let totp = "123456"

    private func full() -> Credential {
        Credential(username: username, password: password, totp: totp)
    }

    private func text(_ c: Credential, _ field: CredentialField) -> String? {
        c.withBytes(field) { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: Holding fields

    func testHoldsEachFieldItWasGiven() {
        let c = full()
        XCTAssertTrue(c.has(.username))
        XCTAssertTrue(c.has(.password))
        XCTAssertTrue(c.has(.totp))
        XCTAssertFalse(c.isWiped)
        XCTAssertEqual(text(c, .username), username)
        XCTAssertEqual(text(c, .password), password)
        XCTAssertEqual(text(c, .totp), totp)
    }

    func testAMissingFieldIsNotHeldAndReadsNil() {
        let c = Credential(username: nil, password: password, totp: nil)
        XCTAssertFalse(c.has(.username))
        XCTAssertFalse(c.has(.totp))
        XCTAssertTrue(c.has(.password))
        XCTAssertNil(c.withBytes(.username) { _ in XCTFail("body must not run for a missing field") })
        XCTAssertNil(c.withBytes(.totp) { _ in XCTFail("body must not run for a missing field") })
    }

    func testNoFieldsAtAllCountsAsWiped() {
        let c = Credential(username: nil, password: nil, totp: nil)
        XCTAssertTrue(c.isWiped)
        for field in CredentialField.allCases { XCTAssertFalse(c.has(field)) }
    }

    func testAnEmptyStringIsHeldWithNoBytes() {
        let c = Credential(username: "", password: nil, totp: nil)
        XCTAssertTrue(c.has(.username))
        XCTAssertEqual(c.withBytes(.username) { $0.count }, 0)
    }

    func testBytesAreTheFieldsUTF8() {
        let wide = "pässwörd-🔑-密码"
        let c = Credential(username: nil, password: wide, totp: nil)
        XCTAssertEqual(c.withBytes(.password) { Array($0) }, Array(wide.utf8))
    }

    func testWithBytesRethrowsTheBodysError() {
        struct Boom: Error {}
        let c = full()
        XCTAssertThrowsError(try c.withBytes(.password) { _ in throw Boom() }) { XCTAssertTrue($0 is Boom) }
        // A throwing body leaves the field held.
        XCTAssertTrue(c.has(.password))
    }

    // MARK: Wiping

    func testWipeDropsEveryField() {
        let c = full()
        c.wipe()
        XCTAssertTrue(c.isWiped)
        for field in CredentialField.allCases {
            XCTAssertFalse(c.has(field))
            XCTAssertNil(c.withBytes(field) { _ in XCTFail("body must not run after wipe") })
        }
    }

    func testWipeTwiceIsSafe() {
        let c = full()
        c.wipe()
        c.wipe()
        XCTAssertTrue(c.isWiped)
    }

    func testWipeIsSafeAgainstConcurrentReads() {
        let c = full()
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            if i == 100 { c.wipe() }
            _ = c.has(.password)
            _ = c.withBytes(.password) { $0.count }
        }
        XCTAssertTrue(c.isWiped)
    }

    // MARK: Never encoded

    func testIsNeitherEncodableNorDecodable() {
        let type: Any.Type = Credential.self
        XCTAssertFalse(type is any Encodable.Type, "Credential must never be Encodable")
        XCTAssertFalse(type is any Decodable.Type, "Credential must never be Decodable")
        let instance: Any = full()
        XCTAssertFalse(instance is any Encodable)
        XCTAssertFalse(instance is any Decodable)
    }

    func testIsNotNSCodingOrASecureCodingObject() {
        let instance: Any = full()
        XCTAssertFalse(instance is NSCoding)
        XCTAssertFalse(instance is NSSecureCoding)
    }

    // MARK: Redacted when printed

    func testDescriptionsAreRedacted() {
        let c = full()
        XCTAssertEqual(c.description, "Credential(redacted)")
        XCTAssertEqual(c.debugDescription, "Credential(redacted)")
        XCTAssertEqual("\(c)", "Credential(redacted)")
        XCTAssertEqual(String(describing: c), "Credential(redacted)")
        XCTAssertEqual(String(reflecting: c), "Credential(redacted)")
        assertNoValue(in: "\(c)")
        assertNoValue(in: String(reflecting: c))
        // Inside a collection, as a log line of an array would print it.
        assertNoValue(in: "\([c])")
        assertNoValue(in: String(reflecting: [c]))
        assertNoValue(in: "\(Optional(c) as Any)")
    }

    func testMirrorHasNoChildren() {
        let mirror = Mirror(reflecting: full())
        XCTAssertTrue(mirror.children.isEmpty, "Mirror must not expose the buffers")
        XCTAssertEqual(mirror.displayStyle, .class)
        XCTAssertNil(mirror.superclassMirror)
    }

    func testDumpIsRedacted() {
        var out = ""
        dump(full(), to: &out)
        assertNoValue(in: out)
        XCTAssertTrue(out.contains("redacted"), out)
    }

    private func assertNoValue(in printed: String, file: StaticString = #filePath, line: UInt = #line) {
        for value in [username, password, totp] {
            XCTAssertFalse(printed.contains(value), "printed form leaks a field: \(printed)", file: file, line: line)
        }
        // Nor the storage's own names.
        XCTAssertFalse(printed.contains("UnsafeMutableRawBufferPointer"), printed, file: file, line: line)
    }
}
