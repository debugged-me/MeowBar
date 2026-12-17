# Community launch handoff (draft, owner-controlled)

These materials are prepared for the owner to review and adapt. Nothing here
has been posted, and community rules should be checked again at publication
time.

## Short product introduction

MeowBar is a tiny native macOS menu-bar app that shows how much Claude Code,
Codex and Devin quota you have left before you hit the wall. It keeps the
current visual language lightweight: a cat, remaining percentages, reset
countdowns, pace hints, history and optional alerts. It is local-first — no
MeowBar accounts, analytics or telemetry.

The next release focuses on trust: documented provider interfaces, explicit
unknown/stale states, owner-only local files, reversible Claude status-line
setup and verified update downloads.

Suggested one-liner:

> MeowBar puts your Claude Code, Codex and Devin usage limits in the macOS menu
> bar, so you can pace agent work before the wall hits.

## Demo assets

Existing synthetic/demo-safe assets:

- `demo.gif` — general product motion;
- `preview.png` — popover attention state;
- `shot-expanded.png` — history and sparkline;
- `shot-settings.png` — settings;
- `social.png` — social-card-sized artwork.

Refresh them only with fixture data, never real accounts:

```sh
./build.sh
MEOWBAR_DEMO=normal MEOWBAR_POPOVER_SHOT=1 ./build/MeowBar.app/Contents/MacOS/MeowBar
MEOWBAR_DEMO=alerts MEOWBAR_POPOVER_SHOT=1 ./build/MeowBar.app/Contents/MacOS/MeowBar
MEOWBAR_DEMO=states MEOWBAR_POPOVER_SHOT=1 ./build/MeowBar.app/Contents/MacOS/MeowBar
```

Add `MEOWBAR_EXPAND=1` for an expanded-history shot. Verify screenshots do not
contain personal account names, real quota values, private menu-bar items or
other desktop content.

## Beta feedback questionnaire

Ask testers:

1. Did the Gatekeeper/signing flow feel trustworthy enough to install? What
   would improve it?
2. Did onboarding make the Claude status-line change clear before you enabled
   it?
3. Were Claude, Codex and Devin quota numbers accurate compared with the
   provider's own UI? Include provider, plan type and approximate discrepancy,
   never tokens or account identifiers.
4. Did stale, unknown, rate-limited and sign-in-required states make sense?
5. Did the weekly blocker behavior make sense when a shorter session window
   still had headroom?
6. Did you notice battery, memory, fan or CPU impact? Include Mac model/macOS.
7. Are notifications useful or noisy? Which ones did you disable?
8. Is the menu-bar readout too much, too little or just right?
9. Which missing provider or workflow matters most to you?
10. Would you keep using it after the test? Why or why not?

Use voluntary feedback forms/issues only; do not add hidden telemetry to count
or track users.

## Draft release announcement

> I built MeowBar because agent CLIs hide their rate limits until you hit them.
> It is a tiny native macOS menu-bar app that shows Claude Code, Codex and
> Devin quota remaining, reset countdowns, pace, history and optional alerts.
>
> The new hardening release removes credential extraction in favor of
> documented provider interfaces: Claude pushes quota through its own status
> line, Codex uses `codex app-server`, and Devin uses the Devin CLI sign-in.
> There is no MeowBar account, analytics or telemetry. Local cache/history is
> owner-only and update downloads are SHA-256 verified.
>
> macOS 14+ on Apple Silicon. Source and synthetic screenshots:
> `https://github.com/debugged-me/MeowBar`
>
> I am looking for feedback on installation trust, quota accuracy, battery
> impact and whether the unknown/stale states are understandable.

## Suggested channels

- AI Lounge / the owner's existing tester community;
- GitHub Discussions or Issues once enabled;
- relevant Claude Code/Codex/macOS developer communities, only where
  self-promotion is explicitly allowed;
- Show HN, with a concise technical-first post and no reposting/spam;
- Product Hunt only after signing/notarization and support channels are ready.

Initial relationship goals, not forecasts: 10–20 willing testers, actionable
bug reports, resolution of critical issues and eventually 100 genuine users.
Downloads and stars are not active-user counts.
