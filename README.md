<p align="center"><img src="icon.png" alt="MeowBar" width="104" height="104"></p>

<h1 align="center">MeowBar</h1>

<p align="center"><strong>Your AI limits, at a glance.</strong></p>

<p align="center">
  How much Claude Code, Codex and Devin you have left — before the wall, not after.<br>
  A tiny cat in the menu bar that uses the sign-ins and interfaces your tools already provide.
</p>

<p align="center">
  <img alt="macOS 14 and later" src="https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-M--series-555555?style=flat-square">
  <img alt="Version 1.3" src="https://img.shields.io/badge/version-1.3-4FB29E?style=flat-square">
  <img alt="Swift" src="https://img.shields.io/badge/code-Swift-F05138?style=flat-square">
  <img alt="MIT code" src="https://img.shields.io/badge/license-MIT-74B087?style=flat-square">
</p>

<p align="center">
  <a href="https://github.com/debugged-me/MeowBar/releases/latest/download/MeowBar.dmg"><strong>Download for macOS</strong></a>
  · <a href="#getting-started">Getting started</a>
  · <a href="https://github.com/debugged-me/MeowBar/issues">Report a bug</a>
</p>

> **macOS 14+ · Apple Silicon · v1.3.** The app is **ad-hoc signed** —
> macOS will warn once on first launch: right-click → **Open**, or
> System Settings → Privacy & Security → Open Anyway.
> [Build from source](#build-and-run)
>
> The published v1.3 DMG predates the credential-handling hardening in current
> `main`; this README documents `main`, which is intended for the next release.

[What it shows](#what-it-shows) | [Install](#install) | [Make it yours](#make-it-yours) | [Tips](#tips) | [Troubleshooting](#troubleshooting)

<p align="center">
  <img src="demo.gif" alt="MeowBar in action: limits, pace verdicts, history" width="560">
</p>

## Why

Claude and Codex rate-limit you on hidden 5-hour and weekly windows — and you
only find out when the wall hits. MeowBar puts those numbers where they belong:
always visible, always fresh, zero setup. No accounts and no API keys are typed
into MeowBar: Claude Code pushes quota through its own status-line interface,
Codex answers through its own `app-server`, and Devin's documented CLI sign-in
is read locally, read-only, for its quota query.

## Install

| Platform | Availability |
| --- | --- |
| macOS 14+, Apple Silicon | [Download v1.3](https://github.com/debugged-me/MeowBar/releases/latest/download/MeowBar.dmg) |
| Homebrew | Coming soon — the cask is prepared in `Casks/`; publishing the tap is owner-controlled |
| Intel Macs | Not supported (Apple Silicon only) |

1. [Download MeowBar.dmg](https://github.com/debugged-me/MeowBar/releases/latest/download/MeowBar.dmg), open it, drag **MeowBar** to **Applications**.
2. Launch it — macOS warns once since it's ad-hoc signed:
   right-click → **Open** (or System Settings → Privacy & Security → Open Anyway).
3. Choose **Always fresh** during onboarding if you want Claude numbers. This
   updates Claude Code's `statusLine` setting so Claude can push its limits to
   MeowBar; your existing status line keeps working and is restored if you turn
   the feature off. Codex needs no extra setup.

You need to be signed in to `claude` and/or `codex` on that Mac. Claude needs a
Pro/Max subscription login — metered API-key, Bedrock and Vertex configurations
have no subscription quota to display. A third provider, Devin, appears in the
popover when the Devin CLI is signed in (`devin auth login`) and hides entirely
otherwise; its menu-bar readout can be enabled in Settings.

## What it shows

- 🐱 **The bar talks.** Brand icons plus % left per provider, turning into short
  status words (`running`, `task done`, `nearing limit`, `limit reached`) that
  clear themselves. Right-click for a proper menu — Refresh, Settings, Quit.
- 👀 **A glance hierarchy.** One line up top says the worst news first (`ALL
  QUIET`, `CLAUDE MAXED`, `2 AGENTS WORKING`). `% left` is the hero number; when
  a window maxes, it becomes a live reset-countdown chip — because that's the
  only number you need then.
- ⏳ **Pace, not just points.** Every bar carries an even-pace tick (fill past it
  = ahead of pace) and a colored verdict — `plenty left`, `comfortable`,
  `cutting it close`, `may run out in ~2d` — silent until there's enough signal.
- 📈 **History.** Click a provider's name for its last 7 days, its busiest
  hours, and a 24h burn sparkline. Right-click a provider to copy a one-line
  summary. Kept locally for 8 days.
- 🔔 **Alerts that respect you.** Notifications at 75 / 90 / 95% and on window
  reset, each toggleable; near a limit they point at the other tool if it has
  headroom ("Codex has 70% left"). The item flashes instead of yelling.
- 🧭 **Advice without automation.** When a provider nears a cap, the popover
  explains which window is blocking it and which other provider has fresh,
  measured headroom — with a reminder that quota data can lag. It never
  switches or routes work for you.
- 🐈 **A cat.** Naps when nothing's running, trots while an agent works,
  startles near a limit, celebrates a fresh reset. Holds still under Reduce
  Motion — and only animates while the popover is actually open.
- 🪶 **Featherweight.** Native Swift. Claude is event-driven, and Codex/Devin
  idle polling drops to every 2 minutes when nothing is running.

### Never stale, never blank

Last-good numbers are cached on disk — a relaunch or transient failure shows
them with their age instead of an error. Repeated failures back off exponentially
with jitter. Expired reset windows are shown as unknown rather than pretending
they reset to zero, and error states carry action buttons where the provider has
a real fix (`Run codex login in Terminal`, `devin auth login`).

### Always-fresh Claude

Optionally, terminal Claude Code pushes its limits through its status line after
message-bearing renders — zero polling, no rate-limit delays (Settings → Claude
→ Always fresh).
MeowBar installs a small helper as that status line, chains to your existing one,
and restores the original when disabled. Since Claude's 5-hour window only opens
on your first message, MeowBar can send a one-word Haiku prompt while you're at
the Mac so the reset clock starts sooner (Settings → Claude → Start the 5h
clock). That clock-starting prompt is off by default because it uses a small
amount of your Claude quota.

## Make it yours

| Setting | What it does |
| --- | --- |
| **Position** | Right with the other icons, or a floating "island" centered under the notch — the island gets a cat mark and a hairline tinted by your worst window |
| **Show** | `% left`, `time until reset`, or `time until empty` — the last one is pace-projected (`~2h` means you'd hit the cap in about 2 hours) |
| **Compact** | The cat mark tinted by your worst window plus small `% left` numbers — the minimal readout |
| **Open MeowBar with** | A global hotkey (⌃⌥M by default) to pop it from anywhere |
| **Alerts** | Four independent toggles: 75%, 90%, 95%, and window reset |
| **Sounds** | Optional real cat sounds: a meow on reset, a meow on task done, a sad mewl when a limit maxes — all off until you enable them |
| **Launch at login** | One toggle, no Login Items digging |

In the popover: `r` refreshes, `1`/`2`/`3` toggle a provider's history, `,`
opens Settings, `q` quits, and any other key politely dismisses it. The gear
menu holds About, Settings, update actions and Quit. Right-click the bar itself
(or the island) for the same menu — and right-click a provider row to copy its
numbers.

## Tips

- **Scriptable** — `MeowBar.app/Contents/MacOS/MeowBar --json` prints the cached
  numbers; drop it into a shell prompt or a status bar widget.
- **Tooltip** — hover the bar item for the full breakdown without clicking.
- **Update check** — once a day against the latest GitHub Release; a red dot
  appears on the gear when a new version is out.
- **Keyboard-only** — the whole popover works without touching the mouse.

## Troubleshooting

- **"MeowBar can't be opened"** — it's ad-hoc signed. Right-click → Open once.
- **Stale clock icon next to a provider** — a transient failure (rate limit,
  network); it shows the last good numbers and keeps retrying.
- **Codex shows a sign-in error** — run the suggested `codex login` action;
  the button in the popover opens Terminal with it typed for you.
- **No Claude data** — enable Settings → Claude → Always fresh, then use the
  terminal `claude` once so its status line runs. Make sure it is signed in with
  a Pro/Max subscription rather than metered API-key/cloud billing.

## Privacy

No analytics, no telemetry, no MeowBar accounts. For Claude, MeowBar uses
Claude Code's own sign-in from your Keychain (refreshing it when expired) to
ask Anthropic for your usage, unless the status line has fresher numbers. Codex
credentials stay inside the Codex CLI. Devin's sign-in (CLI file or desktop
app) is read locally and used only to authenticate directly to the configured
Devin/Windsurf HTTPS service. Network access is
limited to provider quota/status interfaces and the daily GitHub update check;
a release DMG is downloaded only after you choose it.

Quota cache, history and bridge files are owner-only. Usage history and derived
task spans are retained locally for 8 days. The optional Claude bridge changes
only Claude Code's `statusLine` setting, preserves your existing status line,
and restores it when disabled. The full data inventory — including activity-log
access, subprocesses, retention, revocation and removal steps — is in
[PRIVACY.md](PRIVACY.md); security reporting is in [SECURITY.md](SECURITY.md).


## Contributing and release notes

Contributions are welcome within the local-first, dependency-light scope in
[CONTRIBUTING.md](CONTRIBUTING.md). Behavior changes are tracked in
[CHANGELOG.md](CHANGELOG.md), release verification is in
[RELEASING.md](RELEASING.md), and launch/community materials are drafted in
[docs/community-launch.md](docs/community-launch.md) for owner review.

## Build and run

```sh
./build.sh   # → build/MeowBar.app + build/MeowBar.dmg (+ ./MeowBar.dmg, ./version.json, ./MeowBar.dmg.sha256)
swift test   # unit tests for the pure logic in MeowBar/Sources/Core
```

Plain `swiftc` — no Xcode project, no dependencies. `Package.swift` exists only
for the tests. Signing is ad-hoc by default; with an Apple Developer ID:

```sh
xcrun notarytool store-credentials meowbar          # once
MEOWBAR_SIGN_ID="Developer ID Application: Your Name (TEAMID)" \
MEOWBAR_NOTARY_PROFILE=meowbar ./build.sh            # signed, notarized, stapled DMG
```

To ship an update: bump `CFBundleShortVersionString` in `Info.plist`, then
`git tag vX.Y && git push --tags` — CI builds and attaches the DMG +
`version.json` and `MeowBar.dmg.sha256` to the GitHub Release. The in-app
update check reads the feed and verifies the DMG's exact byte count and SHA-256
before opening it.

<details>
<summary><strong>For developers — file map & dev tools</strong></summary>

```
MeowBar/Sources/main.swift            app, menu bar icons, island panel, alerts, store
MeowBar/Sources/UsageService.swift    provider interfaces, statusline bridge, session clock
MeowBar/Sources/PopoverView.swift     popover UI, status header, history strip, cat, gear menu
MeowBar/Sources/CatGlyph.swift        the cat silhouette — one vector mark, tinted everywhere
MeowBar/Sources/PopoverShot.swift     MEOWBAR_POPOVER_SHOT — float the popover for screenshots
MeowBar/Sources/SettingsView.swift    settings window
MeowBar/Sources/OnboardingView.swift  first-launch window (with a menu-bar mock)
MeowBar/Sources/AppSupport.swift      on-disk cache/history, --json, update check
MeowBar/Sources/HotKey.swift          global shortcut
MeowBar/Sources/Core/                 pure logic (models, pace, history, clock) — unit-tested
Tests/MeowBarCoreTests/               swift test
MeowBar/Sources/statusline/main.swift meowbar-statusline helper (Claude bridge)
index.html                            landing page (self-contained, pairs with MeowBar.dmg)
```

Tip: `MEOWBAR_DEMO=alerts MEOWBAR_POPOVER_SHOT=1 ./MeowBar.app/Contents/MacOS/MeowBar`
floats a canned-data popover mid-screen for fresh screenshots (`preview.png`
came from that). Add `MEOWBAR_EXPAND=1` to open a provider's history.

</details>
