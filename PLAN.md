# MeowBar architecture

MeowBar is a native Swift/macOS menu-bar app for Claude Code, Codex and Devin
quota visibility. It is intentionally small: no Xcode project, no third-party
runtime dependencies, no analytics, no accounts and no background network
polling beyond the provider reads and daily update check described below.

macOS 14+ on Apple Silicon. The UI uses newer macOS APIs only behind runtime
availability checks.

## Provider data sources

### Claude Code

- Fresh status-line numbers win. When there are none (always the case for
  the GUI apps, which never render a status line), MeowBar reads Claude Code's
  `Claude Code-credentials` Keychain item, refreshes the token if expired (or
  lets `claude` renew itself), and calls `GET /api/oauth/usage` with 429
  back-off and a last-good cache.
- If the user enables **Always fresh**, MeowBar copies its signed
  `meowbar-statusline` helper to its private Application Support directory and
  points Claude Code's `statusLine.command` at it.
- Any pre-existing statusline object is preserved in
  `original-statusline.json`; the helper chains to it so the user's prompt keeps
  working. Disabling the feature restores the original object.
- The helper reads Claude Code's statusline JSON from stdin, writes only quota
  window metadata to `claude-statusline.json`, then forwards the same stdin to
  the original command with a short timeout.
- `claude auth status` is used only as Claude Code's read-only
  installed/sign-in/plan probe. Identity fields are discarded.

### Codex

- Codex usage is read through the documented `codex app-server` JSON-RPC stdio
  interface: `initialize`, `account/read` and `account/rateLimits/read`.
- MeowBar does not read `~/.codex/auth.json`, refresh tokens or call the old
  undocumented HTTP usage endpoint.
- Each query is a short-lived read-only process with a hard timeout. Transient
  failures use cached data and jittered exponential backoff.

### Devin

- Devin has no documented machine-readable quota command yet. MeowBar reads
  the Devin CLI credentials file when present, otherwise the Devin desktop
  app's saved session (Chromium os_crypt, "Devin Safe Storage" key). CLI path:
  `$XDG_DATA_HOME/devin/credentials.toml` or
  `~/.local/share/devin/credentials.toml`.
- The file is re-read for refreshes rather than keeping a long-lived token copy.
  The parser intentionally accepts only simple one-line TOML string values.
- Quota comes from the Connect-RPC `GetUserStatus` endpoint used by the Devin
  CLI. This endpoint is read-only but is not documented as a stable public API;
  treat the integration as best-effort and conservative.
- The old Devin IDE safe-storage/SQLite decryption path has been removed.

## Local data and file security

- Cache, history, task timing, statusline snapshots, original-statusline
  preservation data and recovery backups live in
  `~/Library/Application Support/MeowBar`.
- The directory is owner-only (`0700`); files are owner-only (`0600`) except
  the executable statusline helper (`0755`).
- Writes are atomic owner-only temporary-file-plus-rename operations. Final-path
  symlinks are never followed for app-owned data.
- Cache and history contain quota percentages/reset times only — no prompts,
  transcripts, account identities or provider tokens.

## Updates and release artifacts

- `MeowBar/Info.plist` contains the HTTPS update feed URL. The feed is the
  `version.json` asset attached to the latest GitHub Release.
- Update metadata carries the version, DMG URL, SHA-256 and byte size.
- In-app downloads validate the URL host, follow only GitHub asset redirects,
  verify exact byte count and SHA-256, and only then write a uniquely named DMG
  in `~/Downloads` and open it.
- The update feed itself is protected by HTTPS and GitHub release integrity; it
  is not an independently signed feed. Developer ID signing/notarization of the
  app remains a separate release hardening step requiring owner credentials.
- `build.sh` compiles the app and helper, signs nested code before the bundle,
  creates and verifies the DMG, optionally notarizes/staples it, then computes
  the final checksum/size and emits `version.json` plus `MeowBar.dmg.sha256`.

## Reliability rules

- Expired reset windows are unknown, not zero. They do not drive percentages,
  pace predictions, alerts, history samples or reset celebrations until a
  provider reports fresh data.
- Provider failures keep last-good data only for a bounded period and mark it
  stale. User-actionable sign-in/configuration errors are shown instead.
- Child processes are run with incremental pipe draining, explicit descriptor
  cleanup and timeout escalation to SIGKILL.
- The pure logic in `MeowBar/Sources/Core` is compiled as `MeowBarCore` for
  `swift test`; app integration remains in the thin AppKit/SwiftUI layer.

## Project layout

```
MeowBar/Sources/main.swift            app, status item/island, refresh orchestration
MeowBar/Sources/UsageService.swift    provider integrations, bridge, notifications
MeowBar/Sources/PopoverView.swift     popover UI
MeowBar/Sources/SettingsView.swift    settings window
MeowBar/Sources/OnboardingView.swift  first-run consent and setup
MeowBar/Sources/AppSupport.swift      cache files, --json, update verification
MeowBar/Sources/Core/                 pure parsing/models/history/process/security logic
MeowBar/Sources/statusline/main.swift Claude statusline bridge helper
Tests/MeowBarCoreTests/               swift test suite
build.sh                              local/CI build, DMG, checksums, optional notarization
.github/workflows/build.yml           test/build/release pipeline
```
