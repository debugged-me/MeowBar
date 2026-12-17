import XCTest
@testable import MeowBarCore

final class StatuslineSettingsTests: XCTestCase {
    private let helper = "/private/helper/meowbar-statusline"

    func testInstallPreservesUnknownSettingsAndOriginalObject() {
        let original: [String: Any] = [
            "type": "command",
            "command": "starship prompt",
            "padding": 2,
        ]
        let settings: [String: Any] = [
            "model": "opus",
            "statusLine": original,
        ]
        let result = StatuslineSettings.installing(into: settings, helperPath: helper)
        XCTAssertEqual(result.settings["model"] as? String, "opus")
        let installed = StatuslineSettings.statusLine(in: result.settings)
        XCTAssertEqual(installed?["type"] as? String, "command")
        XCTAssertEqual(installed?["command"] as? String, helper)
        XCTAssertEqual(installed?["padding"] as? Int, 2)
        XCTAssertEqual(result.original?["command"] as? String, "starship prompt")
        XCTAssertEqual(result.original?["padding"] as? Int, 2)
    }

    func testInstallWithoutOriginalLeavesNoRestoreObject() {
        let result = StatuslineSettings.installing(into: ["theme": "dark"], helperPath: helper)
        XCTAssertNotNil(StatuslineSettings.statusLine(in: result.settings))
        XCTAssertNil(result.original)
    }

    func testReinstallDoesNotOverwriteCapturedOriginal() {
        let bridged: [String: Any] = [
            "statusLine": ["type": "command", "command": helper],
        ]
        let result = StatuslineSettings.installing(into: bridged, helperPath: helper)
        XCTAssertNil(result.original)
    }

    func testUninstallRestoresExactOriginalAndKeepsUnrelatedKeys() {
        let original: [String: Any] = [
            "type": "command",
            "command": "starship prompt",
            "padding": 2,
        ]
        let settings: [String: Any] = [
            "model": "opus",
            "statusLine": ["type": "command", "command": helper, "padding": 2],
        ]
        let restored = StatuslineSettings.uninstalling(
            from: settings, helperPath: helper, original: original)
        XCTAssertEqual(restored["model"] as? String, "opus")
        XCTAssertEqual(StatuslineSettings.statusLine(in: restored)?["command"] as? String,
                       "starship prompt")
        XCTAssertEqual(StatuslineSettings.statusLine(in: restored)?["padding"] as? Int, 2)
    }

    func testUninstallRemovesStatusLineWhenThereWasNoOriginal() {
        let settings: [String: Any] = [
            "model": "opus",
            "statusLine": ["type": "command", "command": helper],
        ]
        let restored = StatuslineSettings.uninstalling(
            from: settings, helperPath: helper, original: nil)
        XCTAssertNil(restored["statusLine"])
        XCTAssertEqual(restored["model"] as? String, "opus")
    }

    func testUninstallNeverOverwritesForeignStatusLine() {
        let foreign: [String: Any] = [
            "statusLine": ["type": "command", "command": "user-command"],
        ]
        let restored = StatuslineSettings.uninstalling(
            from: foreign, helperPath: helper,
            original: ["type": "command", "command": helper])
        XCTAssertEqual(StatuslineSettings.statusLine(in: restored)?["command"] as? String,
                       "user-command")
    }
}
