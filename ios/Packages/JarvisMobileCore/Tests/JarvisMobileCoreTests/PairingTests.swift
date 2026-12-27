import XCTest

@testable import JarvisMobileCore

struct Fixture {
    static let now = Date(timeIntervalSince1970: 1_798_369_000)
    static let id = "e5046c7b-d109-4fc1-9f80-2e47ac27c44d"
    static let sid = "00112233-4455-4677-8899-aabbccddeeff"
    static func bytes(_ start: Int, _ count: Int = 32) -> Data {
        Data((start..<(start + count)).map { UInt8(truncatingIfNeeded: $0) })
    }
    static func uri(_ name: String = "小王’s Mac + 2 & 🐈") throws -> PairingURI {
        try PairingURI(
            relay: URL(string: "https://relay.example.com"), lan: URL(string: "ws://192.168.1.1:47910"),
            pk: bytes(32), ik: bytes(64), code: bytes(0), exp: 1_798_369_600, name: name, now: now)
    }
}

final class PairingTests: XCTestCase {
    private func reject(_ before: String, _ after: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let text = try Fixture.uri().encode()
        XCTAssertTrue(text.contains(before), file: file, line: line)
        XCTAssertThrowsError(
            try PairingURI(text.replacingOccurrences(of: before, with: after), now: Fixture.now),
            file: file, line: line)
    }
    func testRouteVector() throws {
        XCTAssertEqual(try Fixture.uri().rid, "75ce54eec293676f5f85b64c34cbd694ff1dfad3a16948df74894df55087c3ba")
    }
    func testBothEndpointsAndUnicode() throws {
        let uri = try Fixture.uri()
        XCTAssertEqual(try PairingURI(uri.encode(), now: Fixture.now), uri)
        XCTAssertTrue(uri.encode().hasPrefix("jarvis://pair?v=1&relay=https%3A%2F%2F"))
    }
    func testLANOnly() throws {
        let uri = try PairingURI(
            lan: URL(string: "ws://[::1]:47910"), pk: Fixture.bytes(0), ik: Fixture.bytes(1),
            code: Fixture.bytes(2), exp: 1_798_369_001, now: Fixture.now)
        XCTAssertEqual(try PairingURI.decode(uri.encode(), now: Fixture.now), uri)
    }
    func testRelayOnlyAndMissingName() throws {
        let uri = try PairingURI(
            relay: URL(string: "wss://a.example/path"), pk: Fixture.bytes(0), ik: Fixture.bytes(1),
            code: Fixture.bytes(2), exp: 1_798_369_001, now: Fixture.now)
        XCTAssertEqual(try PairingURI(String(uri.encode().dropLast(9)), now: Fixture.now), uri)
    }
    func testExactExpiryRejected() throws {
        let uri = try Fixture.uri()
        XCTAssertThrowsError(try PairingURI(uri.encode(), now: Fixture.now.addingTimeInterval(600)))
    }
    func testLastMillisecondValid() throws {
        let uri = try Fixture.uri()
        XCTAssertEqual(try PairingURI(uri.encode(), now: Fixture.now.addingTimeInterval(599.999)), uri)
    }
    func testExpired() throws { try reject("1798369600", "1798368999") }
    func testDuplicateField() throws { try reject("v=1", "v=1&v=1") }
    func testDuplicateEncodedField() throws { try reject("v=1", "v=1&%76=1") }
    func testUnknownVersion() throws { try reject("v=1", "v=2") }
    func testNoEndpoints() throws {
        XCTAssertThrowsError(
            try PairingURI(
                pk: Fixture.bytes(1), ik: Fixture.bytes(2), code: Fixture.bytes(3),
                exp: 1_798_369_600, now: Fixture.now))
    }
    func testInsecureRelay() throws { try reject("relay=https", "relay=http") }
    func testInvalidLAN() throws { try reject("lan=ws", "lan=file") }
    func testEmbeddedUserInfo() throws { try reject("relay.example", "name%40relay.example") }
    func testQueryInRelay() throws { try reject("relay.example.com", "relay.example.com%3Fq%3D1") }
    func testInjectedFragment() throws { try reject("&name=", "#name=") }
    func testWrongAuthority() throws { try reject("//pair?", "//other?") }
    func testUnsupportedPath() throws { try reject("//pair?", "//pair/a?") }
    func testRawCodeTamper() throws { try reject("code=AA", "code=BB") }
    func testRouteTamper() throws { try reject("rid=75", "rid=85") }
    func testUppercaseRoute() throws { try reject("rid=75ce", "rid=75CE") }
    func testShortRoute() throws { try reject("rid=75", "rid=") }
    func testLongName() { XCTAssertThrowsError(try Fixture.uri(String(repeating: "猫", count: 65))) }
    func testNameLimit() { XCTAssertNoThrow(try Fixture.uri(String(repeating: "猫", count: 64))) }
    func testNoSecretsInDescription() throws {
        let uri = try Fixture.uri()
        XCTAssertFalse(String(reflecting: uri).contains(Base64URL.encode(uri.code)))
    }
    func testInvalidKeyLength() throws { try reject("pk=IC", "pk=") }
    func testBase64URLAlphabet() throws {
        XCTAssertEqual(Base64URL.encode(Data([251, 255])), "-_8")
        XCTAssertEqual(try Base64URL.decode("-_8"), Data([251, 255]))
    }
    func testBase64URLPadBits() { XCTAssertThrowsError(try Base64URL.decode("YR")) }
    func testBase64URLPadding() { XCTAssertThrowsError(try Base64URL.decode("YQ==")) }
    func testBase64URLRejectStandardAlphabet() { XCTAssertThrowsError(try Base64URL.decode("+/8")) }
    func testBase64URLImpossibleLength() { XCTAssertThrowsError(try Base64URL.decode("A")) }
}
