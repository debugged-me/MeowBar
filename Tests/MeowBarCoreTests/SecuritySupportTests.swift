import XCTest
@testable import MeowBarCore

final class EndpointSecurityTests: XCTestCase {
    func testSecureBaseURLAcceptsOnlyCleanHTTPSHosts() {
        XCTAssertNotNil(EndpointSecurity.secureBaseURL("https://server.codeium.com"))
        XCTAssertNotNil(EndpointSecurity.secureBaseURL("https://server.codeium.com/api"))
        XCTAssertNil(EndpointSecurity.secureBaseURL("http://server.codeium.com"))
        XCTAssertNil(EndpointSecurity.secureBaseURL("https://user@server.codeium.com"))
        XCTAssertNil(EndpointSecurity.secureBaseURL("https://server.codeium.com?x=1"))
        XCTAssertNil(EndpointSecurity.secureBaseURL("https://localhost"))
        XCTAssertNil(EndpointSecurity.secureBaseURL("https://example.local"))
        XCTAssertNil(EndpointSecurity.secureBaseURL("https://127.0.0.1"))
        XCTAssertNil(EndpointSecurity.secureBaseURL("https://[::1]"))
        XCTAssertNil(EndpointSecurity.secureBaseURL("https://server.codeium.com:444"))
    }

    func testEndpointJoinsBaseAndSuffixWithoutQuery() {
        let base = EndpointSecurity.secureBaseURL("https://server.codeium.com/base/")!
        let url = EndpointSecurity.endpoint(base: base, pathSuffix: "/exa.seat_management_pb.SeatManagementService/GetUserStatus")
        XCTAssertEqual(url?.absoluteString,
                       "https://server.codeium.com/base/exa.seat_management_pb.SeatManagementService/GetUserStatus")
    }

    func testUpdateDownloadHostConstraints() {
        let feed = URL(string: "https://github.com/debugged-me/MeowBar/releases/latest/download/version.json")!
        XCTAssertEqual(EndpointSecurity.updateDownloadURL("MeowBar.dmg", feed: feed)?.absoluteString,
                       "https://github.com/debugged-me/MeowBar/releases/latest/download/MeowBar.dmg")
        XCTAssertNotNil(EndpointSecurity.updateDownloadURL(
            "https://github.com/debugged-me/MeowBar/releases/download/v1.4/MeowBar.dmg", feed: feed))
        XCTAssertNil(EndpointSecurity.updateDownloadURL("https://evil.example/MeowBar.dmg", feed: feed))
        XCTAssertNil(EndpointSecurity.updateDownloadURL("http://github.com/debugged-me/MeowBar.dmg", feed: feed))
        XCTAssertNotNil(EndpointSecurity.updateDownloadURL(
            "https://release-assets.githubusercontent.com/github-production-release-asset/x/y", feed: feed))
        XCTAssertTrue(EndpointSecurity.updateRedirectAllowed(to: URL(string: "https://objects.githubusercontent.com/asset")!))
        XCTAssertTrue(EndpointSecurity.updateRedirectAllowed(to: URL(string: "https://release-assets.githubusercontent.com/asset")!))
        XCTAssertFalse(EndpointSecurity.updateRedirectAllowed(to: URL(string: "https://evil.example/asset")!))
    }
}

final class SecretRedactorTests: XCTestCase {
    func testRedactsCommonTokenShapes() {
        XCTAssertFalse(SecretRedactor.redact("token sk-ant-abcdefghijklmnop").contains("sk-ant"))
        XCTAssertFalse(SecretRedactor.redact("Authorization: Bearer abcdef1234567890").contains("abcdef"))
        XCTAssertFalse(SecretRedactor.redact("jwt eyJaaa.eyJbbb.signature").contains("eyJaaa"))
    }

    func testLeavesOrdinaryErrorsReadable() {
        XCTAssertEqual(SecretRedactor.redact("HTTP 503. Devin usage unavailable"),
                       "HTTP 503. Devin usage unavailable")
    }
}

final class BackoffPolicyTests: XCTestCase {
    func testExponentialBackoffWithDeterministicJitterAndSuccessReset() {
        let now = Date(timeIntervalSince1970: 1000)
        var b = BackoffPolicy()
        XCTAssertTrue(b.canAttempt(now: now))
        XCTAssertEqual(b.failure(now: now, base: 60, maximum: 900, unit: 0.5), now.addingTimeInterval(60))
        XCTAssertFalse(b.canAttempt(now: now.addingTimeInterval(59)))
        XCTAssertEqual(b.failure(now: now, base: 60, maximum: 900, unit: 0.5), now.addingTimeInterval(120))
        b.success()
        XCTAssertEqual(b.failures, 0)
        XCTAssertTrue(b.canAttempt(now: now))
    }
}

final class SecureFileStoreTests: XCTestCase {
    private var dir: String!

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "/meowbar-secure-test-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let dir, FileManager.default.fileExists(atPath: dir) {
            try FileManager.default.removeItem(atPath: dir)
        }
    }

    private func mode(_ path: String) -> mode_t {
        var st = stat()
        XCTAssertEqual(stat(path, &st), 0)
        return st.st_mode & 0o777
    }

    func testAtomicWriteCreatesOwnerOnlyFileAndDirectory() {
        let sub = dir + "/private"
        let path = sub + "/cache.json"
        XCTAssertTrue(SecureFileStore.writeAtomic(Data("{}".utf8), to: path))
        XCTAssertEqual(SecureFileStore.read(atPath: path), Data("{}".utf8))
        XCTAssertEqual(mode(sub), 0o700)
        XCTAssertEqual(mode(path), 0o600)
    }

    func testWriteNeverFollowsFinalSymlink() {
        let target = dir + "/target"
        let link = dir + "/link"
        FileManager.default.createFile(atPath: target, contents: Data("keep".utf8))
        try! FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        XCTAssertNil(SecureFileStore.read(atPath: link))
        XCTAssertTrue(SecureFileStore.writeAtomic(Data("new".utf8), to: link))
        XCTAssertEqual(String(data: FileManager.default.contents(atPath: target)!, encoding: .utf8), "keep")
        XCTAssertFalse(SecureFileStore.isSymlink(link))
        XCTAssertEqual(String(data: SecureFileStore.read(atPath: link)!, encoding: .utf8), "new")
    }

    func testSecureFileRejectsSymlink() {
        let target = dir + "/target"
        let link = dir + "/link"
        FileManager.default.createFile(atPath: target, contents: Data())
        try! FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        XCTAssertFalse(SecureFileStore.secureFile(link))
    }
}
