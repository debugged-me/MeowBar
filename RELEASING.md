# Release guide (owner-controlled)

This checklist prepares a release without publishing anything. Do not choose
the final version number, push a tag, enable Pages or publish the Homebrew tap
until the owner approves.

## Owner prerequisites

- Apple Developer ID certificate in the release machine's Keychain.
- Notarization profile created once with:
  `xcrun notarytool store-credentials meowbar`
- GitHub repository access for the release tag and Settings changes.
- No signing identities, notarization passwords, provider tokens or personal
  quota files in the repository.

## Preflight

From a clean checkout of the intended commit:

```sh
git status --short
swift test
./build.sh
```

Verify the produced metadata agrees:

```sh
shasum -a 256 build/MeowBar.dmg
cat build/MeowBar.dmg.sha256
cat build/version.json
hdiutil verify build/MeowBar.dmg
```

For a signed release:

```sh
MEOWBAR_SIGN_ID="Developer ID Application: Your Name (TEAMID)" \
MEOWBAR_NOTARY_PROFILE=meowbar ./build.sh
codesign --verify --deep --strict --verbose=2 build/MeowBar.app
spctl -a -vv build/MeowBar.app
stapler validate build/MeowBar.dmg
```

## Manual smoke checklist

Use a spare user account or synthetic demo data where possible.

- Fresh DMG install: drag to Applications, first launch, onboarding appears.
- Onboarding scan, skip, scan-again and Get started behave as expected.
- Claude Always fresh installs; an existing custom status line still renders;
  disabling restores it exactly.
- Codex signed-in, signed-out, no-data and backing-off states are distinct.
- Devin hidden when signed out; visible/enabled states match Settings.
- Unknown windows never read as 0% or 100%; stale data shows its age.
- Weekly exhaustion is the blocker even when session quota remains.
- Light/dark mode, Reduce Motion, VoiceOver pass, keyboard shortcuts
  (`r`, `1`/`2`/`3`, `,`, `q`) and compact/island positions.
- Launch at login toggles off/on; quit and relaunch preserve settings.
- Update check shows an update only for a newer feed; downloaded DMG byte
  count and SHA-256 are verified before opening.
- Remove flow: quit, delete the app and optionally delete
  `~/Library/Application Support/MeowBar`.

## Publish steps after approval

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in
   `MeowBar/Info.plist`; update badges/landing metadata if needed.
2. Move the appropriate `CHANGELOG.md` unreleased entries under the approved
   version and date.
3. Commit, tag `vX.Y` and push the branch/tag only after owner approval.
4. Confirm CI builds, tests and attaches `MeowBar.dmg`, `version.json` and
   `MeowBar.dmg.sha256` to the GitHub Release.
5. Update `Casks/meowbar.rb` with the final DMG SHA-256, then publish the
   owner-controlled `debugged-me/homebrew-meowbar` tap.
6. Enable GitHub Pages only after approval; source should deploy `index.html`,
   images, `robots.txt`, `version.json` and the DMG or link to GitHub Releases.
7. Set repository metadata after approval:
   - description: `Claude Code, Codex and Devin usage limits in the macOS menu bar`
   - homepage: the approved landing-page URL
   - topics: `macos`, `menubar`, `swift`, `swiftui`, `claude-code`, `codex`, `devin`, `ai-usage`, `rate-limits`
   - enable Discussions only if the owner wants a public feedback channel; otherwise point testers at Issues

## Draft release notes (not final)

> ## MeowBar vNEXT — security and reliability hardening
>
> MeowBar now uses documented provider interfaces instead of credential
> extraction: Claude quota arrives through Claude Code's status line, Codex
> answers through `codex app-server`, and Devin uses only the Devin CLI's
> documented credentials file. Local cache and bridge files are owner-only,
> update downloads are SHA-256 verified, and expired quota windows are shown as
> unknown instead of misleading zero/full values.
>
> First-run onboarding now explains the permission boundary and detects
> installed provider CLIs. Documentation covers privacy, security, release
> verification and troubleshooting.
>
> ### Upgrade notes
>
> - Enable **Settings → Claude → Always fresh** to receive Claude quota; the
>   previous undocumented Claude quota path is intentionally no longer used.
> - Your existing Claude status line is preserved and restored when the bridge
>   is disabled.
> - The app remains macOS 14+ on Apple Silicon. Developer ID signing and
>   notarization depend on the owner's release credentials.
>
> ### Verification
>
> - `swift test` — fill in final result
> - `./build.sh` — fill in final result
> - DMG SHA-256 — fill in final artifact digest
>
> Security details should stay high-level in public notes; report or discuss
> exploitable details privately through SECURITY.md.
