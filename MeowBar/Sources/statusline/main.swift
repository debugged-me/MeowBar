import Foundation

// meowbar-statusline — installed as Claude Code's statusLine command.
// Claude Code pipes the session JSON on stdin on every render; we extract
// rate_limits → ~/Library/Application Support/MeowBar/claude-statusline.json,
// then chain to the user's original statusLine command (if any) so their
// terminal prompt is unchanged. Output is whatever the original printed.

let supportDir = NSHomeDirectory() + "/Library/Application Support/MeowBar"
let snapshotPath = supportDir + "/claude-statusline.json"
let originalPath = supportDir + "/original-statusline.json"

// A chained status line that exits without reading its stdin must not take
// this helper down with SIGPIPE (Claude Code would show a blank line).
signal(SIGPIPE, SIG_IGN)

let stdinData = FileHandle.standardInput.readDataToEndOfFile()

// --- snapshot --------------------------------------------------------------
if let root = try? JSONSerialization.jsonObject(with: stdinData) as? [String: Any] {
    let snap = ClaudeStatuslineExtractor.snapshot(root: root)
    // Initial renders can omit rate_limits until the session's first API
    // response. That absence is not evidence that account windows are idle,
    // so it must not overwrite the last quota-bearing snapshot.
    if snap["windows"] != nil,
       let data = try? JSONSerialization.data(withJSONObject: snap) {
        // Owner-only atomic replace: the snapshot is quota metadata, not a
        // secret, but it should still never be world-readable or torn.
        _ = SecureFileStore.writeAtomic(data, to: snapshotPath)
    }
}

// --- chain to the original status line -------------------------------------
func chain() -> String? {
    guard let data = SecureFileStore.read(atPath: originalPath),
          let orig = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let cmd = orig["command"] as? String, !cmd.isEmpty else { return nil }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", cmd]
    p.standardError = FileHandle.nullDevice
    // A user-chained status line may block or stop reading stdin. Never let it
    // stall Claude Code's renderer; two seconds is already generous for a prompt.
    let (status, result) = ProcessRunner.run(p, timeout: 2, input: stdinData)
    guard status == 0 else { return nil }
    return String(data: result, encoding: .utf8)
}

if let chained = chain() {
    FileHandle.standardOutput.write(Data(chained.utf8))
}
// No original → print nothing; Claude Code just shows an empty status line.
