# Contributing to MeowBar

Thanks for helping make MeowBar more reliable and useful. The project is
intentionally small: native Swift/AppKit/SwiftUI, no Xcode project and no
third-party runtime dependencies.

## Before you start

- Search existing issues and pull requests first.
- Do not include real provider credentials, account identifiers, private quota
  data, prompts, transcripts or signing secrets in an issue, test or patch.
- Do not report security vulnerabilities publicly; use the private process in
  [SECURITY.md](SECURITY.md).
- Larger provider, design or dependency changes should be discussed in an
  issue before implementation. New dependencies need explicit maintainer
  approval.

## Development setup

```sh
git clone https://github.com/debugged-me/MeowBar.git
cd MeowBar
swift test
./build.sh
```

Requirements: macOS 14+, Apple Silicon and a current Swift/macOS SDK. The app
uses newer macOS APIs only behind runtime availability checks.

## Validation expected for changes

Run the relevant checks before opening a pull request:

```sh
swift test
./build.sh
```

For UI changes, use the deterministic demo fixtures instead of real accounts:

```sh
MEOWBAR_DEMO=normal MEOWBAR_POPOVER_SHOT=1 ./build/MeowBar.app/Contents/MacOS/MeowBar
MEOWBAR_DEMO=alerts MEOWBAR_POPOVER_SHOT=1 ./build/MeowBar.app/Contents/MacOS/MeowBar
MEOWBAR_DEMO=states MEOWBAR_POPOVER_SHOT=1 ./build/MeowBar.app/Contents/MacOS/MeowBar
```

`MEOWBAR_EXPAND=1` expands the first provider in the popover fixture. Never use
real account details in screenshots or marketing assets.

## Code guidelines

- Preserve the compact native menu-bar experience, cat identity and local-first
  privacy model.
- Prefer small targeted changes over rewrites.
- Put pure parsing, time, pacing, redaction and state logic in
  `MeowBar/Sources/Core` when practical so `swift test` can cover it.
- Keep subprocesses bounded and avoid shell interpolation.
- Do not add credential extraction, undocumented token refresh, analytics,
  telemetry, accounts or cloud synchronization.
- Treat expired/missing quota as unknown rather than zero or full.

## Pull requests

- Fill in the pull-request template.
- Describe user-visible behavior, privacy/security impact and exact validation
  commands/results.
- Keep generated artifacts (`build/`, `.build/`, DMGs, `version.json`,
  `MeowBar.dmg.sha256`, `mobile/usage.json`) out of commits.
- By contributing, you agree your contribution is licensed under the project's
  MIT license.
