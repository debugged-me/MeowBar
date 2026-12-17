import XCTest
@testable import MeowBarCore

final class UsageExportTests: XCTestCase {
    func testSchemaPreservesExistingKeysAndMarksExpiredWindowsUnknown() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let iso = ISO8601DateFormatter()
        var u = ProviderUsage(name: "Claude")
        u.note = "Pro"
        u.fetchedAt = now.addingTimeInterval(-60)
        u.session = UsageWindow(usedPercent: 40,
                                resetsAt: now.addingTimeInterval(3600),
                                windowSeconds: 18000)
        u.weekly = UsageWindow(usedPercent: 77,
                               resetsAt: now.addingTimeInterval(-1),
                               windowSeconds: 604800)
        u.extras = [NamedWindow(label: "Sonnet", window: u.session!)]

        let object = UsageExport.object(providers: [u], iso: iso, now: now)
        let providers = object["providers"] as? [[String: Any]]
        XCTAssertEqual(providers?.count, 1)
        let provider = providers?.first
        XCTAssertEqual(provider?["name"] as? String, "Claude")
        XCTAssertEqual(provider?["plan"] as? String, "Pro")
        XCTAssertNotNil(provider?["fetched_at"] as? String)

        let session = provider?["session"] as? [String: Any]
        XCTAssertEqual(session?["used_percent"] as? Double, 40)
        XCTAssertEqual(session?["left_percent"] as? Double, 60)
        XCTAssertEqual(session?["window_seconds"] as? Double, 18000)
        XCTAssertEqual(session?["is_unknown"] as? Bool, false)
        XCTAssertNotNil(session?["resets_at"] as? String)

        let weekly = provider?["weekly"] as? [String: Any]
        XCTAssertEqual(weekly?["is_unknown"] as? Bool, true)
        let extras = provider?["extras"] as? [[String: Any]]
        XCTAssertEqual(extras?.first?["label"] as? String, "Sonnet")
        XCTAssertNotNil(extras?.first?["window"] as? [String: Any])
    }

    func testMissingWindowRemainsNull() {
        let iso = ISO8601DateFormatter()
        var u = ProviderUsage(name: "Codex")
        u.session = UsageWindow(usedPercent: 1)
        let object = UsageExport.object(providers: [u], iso: iso)
        let provider = (object["providers"] as? [[String: Any]])?.first
        XCTAssertTrue(provider?["weekly"] is NSNull)
    }
}
