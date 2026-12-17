# Changelog

MeowBar uses semantic-ish version tags (`vMAJOR.MINOR`) for small public
releases. Dates are release dates, not commit counts. This file was introduced
while preparing the first hardening release, so earlier entries summarize only
publicly visible behavior.

## Unreleased

### Security

- Replaced Claude Keychain/OAuth-endpoint access with Claude Code's documented
  status-line interface plus the read-only `claude auth status` probe.
- Replaced direct Codex credential-file use with the documented
  `codex app-server` JSON-RPC interface.
- Removed the Devin IDE safe-storage/SQLite credential-decryption path; only
  the documented Devin CLI credentials file is read, read-only.
- Hardened owner-only local files, atomic writes, symlink rejection,
  status-line backup/restoration and error redaction.
- In-app update downloads now validate the GitHub destination/redirects,
  exact byte count and SHA-256 before opening.
- CI actions are pinned, workflow permissions are reduced and release assets
  include `version.json` and `MeowBar.dmg.sha256`.
- The optional mobile companion no longer hardcodes personal hostnames or
  user paths, and its unencrypted local-HTTP exposure is documented.

### Reliability

- Expired or empty quota windows are now unknown rather than misleading
  zero/full values; they do not drive pace, alerts, menu-bar percentages or
  history.
- Provider failures use bounded last-good data, stale labels and jittered
  exponential backoff.
- Child-process execution now handles stdin, stdout, stderr, timeouts and
  cleanup deterministically.
- The Claude status-line helper preserves the user's chained prompt while
  writing only quota metadata.

### UI and documentation

- First-run onboarding detects installed provider CLIs locally, explains the
  permission boundary, supports scan-again and offers an explicit skip path.
- Popover accessibility labels better distinguish running, idle, stale,
  disconnected, rate-limited, authentication-required and unknown states.
- High-use states can explain the blocking quota window and a fresh alternative
  provider's remaining capacity, with explicit uncertainty and no automatic
  routing. High-quota notifications apply the same strict freshness checks
  before naming an alternative.
- Menu-bar window labels now show the real span for multi-day windows.
- Onboarding discloses the local activity/transcript scanning used to detect
  running agents.
- Expanded privacy, security, architecture, contribution, issue and release
  documentation.

## 1.3 — 2026-10-19

- Public Apple Silicon DMG for macOS 14+.
- Claude and Codex quota display, pace/history, alerts, compact/island menu-bar
  modes, settings, onboarding, update check and optional cat sounds.
- Initial Devin provider support.
- Ad-hoc signed release artifact.
