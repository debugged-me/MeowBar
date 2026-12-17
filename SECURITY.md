# Security policy

## Reporting a vulnerability

Please do not open a public issue for a security vulnerability. Report it
privately through GitHub's private vulnerability reporting for
`debugged-me/MeowBar` when that feature is enabled, or open a minimal public
issue asking the maintainer for a private contact without including exploit
details, credentials, tokens or personal data.

Include the MeowBar version, macOS version, provider involved, reproduction
steps and whether the issue requires local access. Do not include real Claude,
Codex, Devin, GitHub or Apple credentials in a report.

## Supported versions

Only the latest tagged release is intended to receive security fixes. Users
should install the current DMG from GitHub Releases or build the current `main`
branch from source.

## Local credential boundaries

MeowBar is designed around these rules:

- Claude: quota comes from Claude Code's status line when it has fresh numbers
  (terminal `claude`). Otherwise MeowBar reads Claude Code's own
  `Claude Code-credentials` Keychain item, refreshes that token when it has
  expired (writing it back to the same item), and calls Anthropic's OAuth usage
  endpoint. That endpoint is undocumented and may change. Without this path,
  the GUI apps (desktop, editor panels) report nothing.
- Codex: quota is requested through `codex app-server`; Codex credentials stay
  inside the Codex CLI.
- Devin: the Devin CLI's `credentials.toml` is read, read-only, when present.
  Otherwise MeowBar decrypts the Devin desktop app's saved session (its
  `state.vscdb` secret, keyed by the "Devin Safe Storage" Keychain password).
  Either token is used only for the direct provider quota request. The endpoint used for quota
  is not documented as a stable public API, so this integration is deliberately
  conservative.
- Provider tokens are never written to MeowBar cache, history, logs, analytics
  or crash reports. MeowBar has no analytics or telemetry.

## Local files

MeowBar stores quota metadata and bridge state in
`~/Library/Application Support/MeowBar`. The directory is owner-only, files are
written atomically with owner-only permissions and app-owned final-path
symlinks are rejected. The files may contain usage percentages and reset times,
but must not contain provider access tokens or account identity data.

The optional Claude status-line bridge edits Claude Code's `statusLine` setting
only after the user enables it. It preserves the previous setting, chains to it
while installed and restores it when disabled.

## Update integrity

Update metadata is fetched over HTTPS from the GitHub Release `version.json`.
Before opening a downloaded DMG, MeowBar validates its destination host,
restricts redirects to GitHub asset hosts, checks the exact byte count when
present and verifies the SHA-256 digest from the release metadata.

This is integrity verification, not a complete independent trust chain: the
metadata and DMG are both served by the same GitHub release infrastructure.
Developer ID signing and notarization are separate release hardening steps and
require the maintainer's Apple credentials. Users who require stronger
end-to-end control can verify the published SHA-256 themselves or build from
the tagged source.


## Provider interface review

Reviewed against public documentation and provider source on 2026-12-17:

- Claude status line input and quota fields: Claude Code's status-line
  documentation (`https://code.claude.com/docs/en/statusline`). The helper only
  consumes stdin and writes the status line to stdout; it never receives or
  reads an Anthropic token.
- Claude CLI account probe and non-interactive isolation flags: Claude Code's
  CLI reference (`https://code.claude.com/docs/en/cli-reference`). MeowBar uses
  the read-only `claude auth status` probe and does not use `--bare` for the
  optional session clock because bare mode intentionally skips subscription
  login credentials.
- Codex account and rate-limit protocol: the public OpenAI Codex app-server
  protocol schema (`https://github.com/openai/codex/tree/main/codex-rs`).
  The schema exposes `account/read` and `account/rateLimits/read`, but some
  quota semantics (cache freshness, account/workspace scope, paid-credit
  fallback and polling expectations) are not fully specified publicly. MeowBar
  therefore treats absent or inconsistent data as unknown rather than guessing.
- Devin credential location: Devin CLI authentication documentation
  (`https://docs.devin.ai/cli/enterprise/devin-auth`). The location and
  sensitivity of `credentials.toml` are documented; the Connect-RPC quota
  endpoint itself is not documented as a stable public API.

These interfaces can change. A provider-side incompatibility should disable or
mark the affected quota as unknown; it must not cause MeowBar to fall back to
credential extraction, undocumented token refresh or an unverified endpoint.

## Scope notes

MeowBar reads local process state and bounded portions of provider activity
logs to detect whether Claude, Codex or Devin is actively working. Those logs
can contain sensitive work content, so they are local-only input: MeowBar does
not upload prompts, transcripts, source code, usage content or task contents
and does not persist the scanned log contents. Network access should be
limited to provider quota/status interfaces and the daily update check. See
PRIVACY.md for the full data inventory.

The optional `mobile/` mirror is not part of the application's automatic
network surface. It is an explicit local-network HTTP integration; because it
is unencrypted and unauthenticated, use it only on trusted networks or behind
Tailscale.

Security issues in third-party provider CLIs, macOS, Homebrew, GitHub or Apple
infrastructure should be reported to those vendors as appropriate.
