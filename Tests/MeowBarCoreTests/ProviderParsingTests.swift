import XCTest
@testable import MeowBarCore

private let parserNow = Date(timeIntervalSince1970: 1_800_000_000)

final class ClaudeSnapshotParserTests: XCTestCase {
    func testParsesWindowsAndExtras() {
        let future = parserNow.timeIntervalSince1970 + 3600
        let weeklyReset = parserNow.timeIntervalSince1970 + 86400
        let snap: [String: Any] = [
            "observed_at": parserNow.timeIntervalSince1970,
            "windows": [
                "five_hour": ["used_percentage": 42.0, "resets_at": future],
                "seven_day": ["used_percentage": 55.0, "resets_at": weeklyReset],
                "seven_day_sonnet": ["used_percentage": 61.0, "resets_at": weeklyReset],
            ],
        ]
        let u = ClaudeSnapshotParser.usage(from: snap, now: parserNow)
        XCTAssertEqual(u?.session?.usedPercent, 42)
        XCTAssertEqual(u?.session?.windowSeconds, 18000)
        XCTAssertEqual(u?.weekly?.usedPercent, 55)
        XCTAssertEqual(u?.extras?.first?.label, "Sonnet")
        XCTAssertEqual(u?.fetchedAt, parserNow)
    }

    func testParsesGatewaySpendLimitWithoutInventingMonthlyPaceWidth() {
        let future = parserNow.timeIntervalSince1970 + 86400
        let snap: [String: Any] = [
            "observed_at": parserNow.timeIntervalSince1970,
            "windows": [
                "spend_limit": ["used_percentage": 63.0, "resets_at": future, "period": "monthly"],
            ],
        ]
        let u = ClaudeSnapshotParser.usage(from: snap, now: parserNow)
        XCTAssertEqual(u?.extras?.first?.label, "Spend")
        XCTAssertEqual(u?.extras?.first?.window.usedPercent, 63)
        XCTAssertNil(u?.extras?.first?.window.windowSeconds)
    }

    // A leftover test fixture (resets_at 1999999999) once showed
    // "resets in 2343d 17h" on a 5h window. No real window resets later
    // than one full span away, so such a window is dropped, not shown.
    func testImpossibleResetIsDropped() {
        let snap: [String: Any] = [
            "observed_at": parserNow.timeIntervalSince1970,
            "windows": [
                "five_hour": ["used_percentage": 42, "resets_at": parserNow.timeIntervalSince1970 + 200_000_000],
                "seven_day": ["used_percentage": 30, "resets_at": parserNow.timeIntervalSince1970 + 6 * 86400],
            ],
        ]
        let u = ClaudeSnapshotParser.usage(from: snap, now: parserNow)
        XCTAssertNil(u?.session)
        XCTAssertEqual(u?.weekly?.usedPercent, 30)

        let onlyBad: [String: Any] = [
            "observed_at": parserNow.timeIntervalSince1970,
            "windows": ["five_hour": ["used_percentage": 42, "resets_at": parserNow.timeIntervalSince1970 + 200_000_000]],
        ]
        XCTAssertNil(ClaudeSnapshotParser.usage(from: onlyBad, now: parserNow))
        // A full-length fresh window (reset exactly 5h out) still counts.
        XCTAssertNotNil(ClaudeSnapshotParser.window(["used_percentage": 1, "resets_at": parserNow.timeIntervalSince1970 + 18000],
                                                    seconds: 18000, now: parserNow))
    }

    // The same bad value already written to usage-cache.json must not come
    // back on the next launch: cache loads go through normalized().
    func testCachedImpossibleResetIsDroppedOnLoad() {
        var u = ProviderUsage(name: "Claude")
        u.session = UsageWindow(usedPercent: 42, resetsAt: parserNow.addingTimeInterval(200_000_000), windowSeconds: 18000)
        u.weekly = UsageWindow(usedPercent: 30, resetsAt: parserNow.addingTimeInterval(86400), windowSeconds: 604800)
        let n = u.normalized(now: parserNow)
        XCTAssertNil(n.session)
        XCTAssertEqual(n.weekly?.usedPercent, 30)
    }

    func testMalformedOrEmptySnapshotIsUnavailable() {
        XCTAssertNil(ClaudeSnapshotParser.usage(from: [:], now: parserNow))
        XCTAssertNil(ClaudeSnapshotParser.usage(from: ["windows": [:]], now: parserNow))
        XCTAssertNil(ClaudeSnapshotParser.usage(from: ["windows": ["five_hour": "bad"]], now: parserNow))
        XCTAssertNil(ClaudeSnapshotParser.usage(from: ["windows": ["five_hour": [:]]], now: parserNow))
    }

    func testExpiredWindowIsReturnedAsUnknownRatherThanZero() {
        let snap: [String: Any] = [
            "observed_at": parserNow.timeIntervalSince1970,
            "windows": ["five_hour": [
                "used_percentage": 77.0,
                "resets_at": parserNow.timeIntervalSince1970 - 1,
            ]],
        ]
        let u = ClaudeSnapshotParser.usage(from: snap, now: parserNow)
        XCTAssertEqual(u?.session?.usedPercent, 77)
        XCTAssertTrue(u?.session?.isUnknown(now: parserNow) == true)
        XCTAssertNil(u?.displayLeft(at: parserNow))
    }

    func testSnapshotOlderThanSixHoursIsUnavailable() {
        let snap: [String: Any] = [
            "observed_at": parserNow.timeIntervalSince1970 - (6 * 3600 + 1),
            "windows": ["five_hour": [
                "used_percentage": 20.0,
                "resets_at": parserNow.timeIntervalSince1970 + 3600,
            ]],
        ]
        XCTAssertNil(ClaudeSnapshotParser.usage(from: snap, now: parserNow))
    }
}

final class CodexUsageParserTests: XCTestCase {
    func testParsesPrimarySecondaryAndPlan() {
        let reset = parserNow.timeIntervalSince1970 + 3600
        let account: [String: Any] = ["account": ["type": "chatgpt", "planType": "free"]]
        let rate: [String: Any] = ["rateLimits": [
            "planType": "pro",
            "primary": ["usedPercent": 12.5, "windowDurationMins": 300, "resetsAt": reset],
            "secondary": ["usedPercent": 40, "windowDurationMins": 10080, "resetsAt": reset + 86400],
            "credits": ["unlimited": false],
        ]]
        let u = CodexUsageParser.usage(accountResult: account, rateLimitResult: rate, now: parserNow)
        XCTAssertEqual(u.session?.usedPercent, 12.5)
        XCTAssertEqual(u.session?.windowSeconds, 18000)
        XCTAssertEqual(u.weekly?.windowSeconds, 604800)
        XCTAssertEqual(u.note, "Pro")
        XCTAssertNil(u.noteAccent)
    }

    func testEmptyWindowObjectIsMissingRatherThanZeroUsage() {
        XCTAssertNil(CodexUsageParser.window([:]))
        XCTAssertNotNil(CodexUsageParser.window(["usedPercent": 0, "resetsAt": parserNow.timeIntervalSince1970 + 60]))
    }

    func testUnlimitedCreditsAreExplicitlyNotZeroUsage() {
        let rate: [String: Any] = ["rateLimits": [
            "planType": "team",
            "credits": ["unlimited": true],
        ]]
        let u = CodexUsageParser.usage(accountResult: [:], rateLimitResult: rate)
        XCTAssertEqual(u.note, "Team")
        XCTAssertEqual(u.noteAccent, "unlimited")
        XCTAssertFalse(u.hasData)
    }
}

final class DevinUsageParserTests: XCTestCase {
    private func root(_ plan: [String: Any]) -> [String: Any] {
        ["userStatus": ["planStatus": plan]]
    }

    func testRemainingPercentIsInvertedToUsedPercent() {
        let reset = parserNow.timeIntervalSince1970 + 3600
        let u = DevinUsageParser.usage(userStatus: root([
            "planInfo": ["planName": "Pro", "billingStrategy": "BILLING_STRATEGY_QUOTA",
                         "monthlyPromptCredits": 100],
            "dailyQuotaRemainingPercent": 25,
            "dailyQuotaResetAtUnix": reset,
            "weeklyQuotaRemainingPercent": 80,
            "weeklyQuotaResetAtUnix": reset + 86400,
        ]))
        XCTAssertEqual(u.note, "Pro")
        XCTAssertEqual(u.session?.usedPercent, 75)
        XCTAssertEqual(u.session?.windowSeconds, 86400)
        XCTAssertEqual(u.weekly?.usedPercent, 20)
    }

    func testProtoOmittedZeroRemainingMeansExhausted() {
        let reset = parserNow.timeIntervalSince1970 + 3600
        let u = DevinUsageParser.usage(userStatus: root([
            "planInfo": ["planName": "Pro", "billingStrategy": "BILLING_STRATEGY_QUOTA"],
            "dailyQuotaResetAtUnix": reset,
        ]))
        XCTAssertEqual(u.session?.usedPercent, 100)
    }

    func testNonQuotaAndUnlimitedPlansAreDistinct() {
        let nonQuota = DevinUsageParser.usage(userStatus: root([
            "planInfo": ["planName": "Enterprise", "billingStrategy": "BILLING_STRATEGY_SEATS"],
        ]))
        XCTAssertNotNil(nonQuota.error)
        XCTAssertFalse(nonQuota.hasData)

        let unlimited = DevinUsageParser.usage(userStatus: root([
            "planInfo": ["planName": "Pro", "billingStrategy": "BILLING_STRATEGY_QUOTA",
                         "monthlyPromptCredits": -1],
        ]))
        XCTAssertEqual(unlimited.noteAccent, "unlimited")
        XCTAssertFalse(unlimited.hasData)

        let negativeAvailable = DevinUsageParser.usage(userStatus: root([
            "planInfo": ["planName": "Max", "billingStrategy": "BILLING_STRATEGY_QUOTA"],
            "availablePromptCredits": -1,
        ]))
        XCTAssertEqual(negativeAvailable.noteAccent, "unlimited")
    }

    func testNestedPlanInfoHideFlagsSuppressWindows() {
        let reset = parserNow.timeIntervalSince1970 + 3600
        let u = DevinUsageParser.usage(userStatus: root([
            "planInfo": ["planName": "Max", "billingStrategy": "BILLING_STRATEGY_QUOTA",
                         "hideDailyQuota": true],
            "dailyQuotaRemainingPercent": 80,
            "dailyQuotaResetAtUnix": reset,
            "weeklyQuotaRemainingPercent": 60,
            "weeklyQuotaResetAtUnix": reset + 86400,
        ]))
        XCTAssertNil(u.session)
        XCTAssertEqual(u.weekly?.usedPercent, 40)
    }
}

final class DevinCLICredentialParserTests: XCTestCase {
    func testParsesDocumentedSimpleTOML() {
        let text = """
        # synthetic fixture
        windsurf_api_key = "devin-session-token$test-token"
        api_server_url = "https://server.codeium.com" # trailing comment
        """
        let cred = DevinCLICredentialParser.parse(text)
        XCTAssertEqual(cred?.accessToken, "devin-session-token$test-token")
        XCTAssertEqual(cred?.apiServerURL, "https://server.codeium.com")
    }

    func testDefaultsServerAndRejectsMissingToken() {
        XCTAssertEqual(DevinCLICredentialParser.parse("windsurf_api_key = \"abc\"")?.apiServerURL,
                       "https://server.codeium.com")
        XCTAssertNil(DevinCLICredentialParser.parse("api_server_url = \"https://server.codeium.com\""))
        XCTAssertNil(DevinCLICredentialParser.parse("windsurf_api_key = \"\""))
    }
}

extension ClaudeSnapshotParserTests {
    func testStatuslineExtractorKeepsOnlyQuotaMetadata() {
        let root: [String: Any] = [
            "version": "2.1.300",
            "model": ["display_name": "Opus"],
            "workspace": ["current_dir": "/private/project"],
            "rate_limits": [
                "five_hour": ["used_percentage": 42, "resets_at": 1_800_000_000],
                "seven_day": ["used_percentage": 12.5, "resets_at": 1_800_100_000.0],
                "malformed": "ignored",
            ],
        ]
        let snap = ClaudeStatuslineExtractor.snapshot(
            root: root, observedAt: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(snap["observed_at"] as? Double, 100)
        XCTAssertEqual(snap["claude_version"] as? String, "2.1.300")
        XCTAssertNil(snap["model"])
        XCTAssertNil(snap["workspace"])
        let windows = snap["windows"] as? [String: Any]
        XCTAssertEqual(windows?.count, 2)
        let five = windows?["five_hour"] as? [String: Any]
        XCTAssertEqual(five?["used_percentage"] as? Int, 42)
        XCTAssertEqual(five?["resets_at"] as? Int, 1_800_000_000)
    }
    func testStatuslineExtractorOmitsEmptyWindowsSoHelperDoesNotOverwriteLastGood() {
        let empty = ClaudeStatuslineExtractor.snapshot(root: ["rate_limits": [:]])
        XCTAssertNil(empty["windows"])
        let absent = ClaudeStatuslineExtractor.snapshot(root: ["version": "x"])
        XCTAssertNil(absent["windows"])
    }

}

extension ClaudeSnapshotParserTests {
    func testClaudeAuthClassifierDoesNotTreatSubscriptionOAuthAsMetered() {
        XCTAssertFalse(ClaudeAuthClassifier.metered(method: "oauth_token",
                                                    provider: "firstParty",
                                                    apiKeySource: nil))
        XCTAssertFalse(ClaudeAuthClassifier.metered(method: "claude.ai",
                                                    provider: "firstParty",
                                                    apiKeySource: nil))
        XCTAssertTrue(ClaudeAuthClassifier.metered(method: "api_key",
                                                   provider: "firstParty",
                                                   apiKeySource: "ANTHROPIC_API_KEY"))
        XCTAssertTrue(ClaudeAuthClassifier.metered(method: "claude.ai",
                                                   provider: "firstParty",
                                                   apiKeySource: "/login managed key"))
        XCTAssertTrue(ClaudeAuthClassifier.metered(method: "third_party",
                                                   provider: "bedrock",
                                                   apiKeySource: nil))
    }
}
