# MeowBar privacy

MeowBar is local-first: no MeowBar account, analytics, telemetry, crash-report
service or advertising network. This document describes what the current
`main` branch accesses, where network traffic goes, what is stored and how to
remove it. It was reviewed against the implementation on 2026-12-17.

## Provider access

| Provider | What MeowBar uses | What it deliberately does not do |
| --- | --- | --- |
| Claude Code | Claude Code's status-line input for quota metadata when it is fresh; otherwise Claude Code's `Claude Code-credentials` Keychain item, refreshed when expired, to call Anthropic's OAuth usage endpoint; the read-only `claude auth status` probe for sign-in/plan state | Copy tokens anywhere else, log them, or send them to any host but Anthropic |
| Codex | The documented `codex app-server` JSON-RPC methods `account/read` and `account/rateLimits/read` | Read `~/.codex/auth.json`, copy tokens or refresh credentials itself |
| Devin | The Devin CLI `credentials.toml` when present, otherwise the Devin desktop app's saved session (decrypted with its "Devin Safe Storage" Keychain key), to authenticate a direct HTTPS `GetUserStatus` quota request | Read browser cookies or Devin session content |

Claude and Codex provider network authentication remains inside their own
CLIs. Devin's access token is read locally and sent only to the configured
Devin/Windsurf HTTPS service; redirects are refused.

## Activity detection

To show whether an agent is working, MeowBar reads local process names/CPU and
provider activity markers. Claude/Codex transcript tails (at most 256 KB on
first sight, then newly appended bytes) are scanned for turn markers; Devin's
local ACP database is opened read-only for recent turn state. Those files can
contain sensitive work content, so MeowBar treats them as local-only input: it
does not upload them, include them in usage exports or persist their contents.
Only derived state such as provider running/idle and task start/end times is
kept.

## Network access

Network access is limited to:

- provider quota/status interfaces described above;
- one automatic GitHub Release `version.json` check per day;
- a GitHub Release DMG download only when the user chooses an update.

There are no analytics events, hidden beacons or upload of prompts, source
code, transcripts, account identity fields or provider tokens.

## Local data

MeowBar stores state in `~/Library/Application Support/MeowBar` with owner-only
permissions. It may include:

- latest quota percentages/reset times in `usage-cache.json`;
- up to 8 days of quota-history samples in `history.json`;
- up to 8 days of derived task start/end spans in `tasklog.json`;
- Claude quota metadata in `claude-statusline.json` when the bridge is enabled;
- the preserved Claude status-line object and at most 5 timestamped settings
  backups for restoration;
- the copied `meowbar-statusline` helper executable.

These files are not intended to contain provider access tokens or account
identity data. MeowBar settings are stored by macOS in the app's user-defaults
domain.

## Optional mobile widget export

The repository also contains an optional, user-installed `mobile/sync.sh`
companion. It copies quota percentages from the local cache into a web root so
an iPhone Scriptable widget can read them through the user's own Apache/local
HTTP server. That export contains no provider credentials or transcript
contents, but it is world-readable on the local web server and the HTTP traffic
is not encrypted. Use it only on a trusted network or through Tailscale, or do
not install it. MeowBar itself does not start this exporter.

## Subprocesses and settings changes

MeowBar can run:

- `claude auth status` to probe Claude sign-in/plan state;
- `codex app-server` to query Codex account/rate-limit state;
- Terminal or a provider app only after the user clicks a recovery action;
- an optional one-word Claude prompt only when **Start the 5h clock** is
  explicitly enabled. That prompt uses a small amount of Claude quota and is
  off by default.

The optional Claude status-line bridge is the only provider settings edit.
Enabling it backs up Claude Code's settings, preserves the existing status
line and installs MeowBar's helper; the helper chains to the original status
line. Disabling the feature restores the original status-line object. MeowBar
does not overwrite a foreign status line.

## Revoking access and removing data

1. Turn off **Settings → Claude → Always fresh** to restore the prior Claude
   status line.
2. Turn off **Launch at login** and quit MeowBar.
3. Sign out of the provider CLI (`claude`, `codex` or `devin`) if you want to
   revoke that provider's own session.
4. Delete MeowBar.app and, if desired, delete
   `~/Library/Application Support/MeowBar` to remove local quota/history and
   bridge recovery data.
5. macOS notification permission can be revoked in System Settings →
   Notifications → MeowBar.

Security reporting and threat-model notes are in [SECURITY.md](SECURITY.md).
