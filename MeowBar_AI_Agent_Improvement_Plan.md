# MeowBar — AI Agent Implementation Brief

## 1. Mission

Act as a senior Swift/macOS engineer, security reviewer, release engineer, and product designer. Improve the existing MeowBar repository into a trustworthy, polished, distribution-ready open-source application. Prioritize reliability, credential safety, installation experience, and adoption over unnecessary feature expansion.

Repository: https://github.com/debugged-me/MeowBar

**Work on the existing codebase. Do not rebuild the application from scratch.** Preserve the cat identity, native macOS menu-bar experience, compact UI, and local-first approach. Do not introduce accounts, telemetry, cloud services, paid features, or new dependencies without explicit owner approval.

## 2. Known baseline (reviewed December 17, 2026)

- Public Swift repository, MIT license, macOS 14+, Apple Silicon.
- Latest published release observed: v1.3 (October 19, 2026); latest code push observed November 19, 2026. Main may differ from the release: inspect both before making claims.
- Latest release DMG approximately 3.4 MB, with two recorded asset downloads at review time. One star, zero forks. These are not active-user counts.
- README documents Claude Code, Codex and Devin integrations; session/weekly quotas, pacing forecasts, history, cross-provider hints, notifications, animated cat, hotkeys, floating island, local cache, JSON CLI, optional Claude statusline and session-clock features.
- Existing build script, GitHub release automation, Homebrew instructions, landing page, and Swift unit-test harness.
- Current distribution is documented as ad-hoc signed; README badge says v1.2 while release says v1.3. GitHub Pages is not enabled and repository homepage is empty at review time.
- Selected source inspection found Keychain and file-based credential access, OAuth refresh logic, Codex usage fallback, Devin IDE credential storage integration, and optional Claude statusline configuration changes.
- No full audit, compilation, live integration test, or provider-policy verification has yet been performed. Treat README claims as claims to verify, not test results.

## 3. Operating rules

1. Inspect actual repository structure, current branch, git status, tags, workflows, source, tests and build scripts before editing. Never overwrite unrelated owner changes. Work on a dedicated branch, not directly on main.
2. Produce a concise audit with file/line evidence, severity, proposed fix, and verification method. Then implement safe, targeted improvements in priority order. Avoid speculative rewrites.
3. Preserve existing functionality, UI behavior, supported providers, configuration compatibility and public CLI contracts unless a security issue requires a change. Document any necessary compatibility break and migration.
4. Never read, print, upload, or commit actual user tokens, cookies, Keychain contents, credential files, signing secrets or private account data. Use synthetic fixtures and mocks. Do not perform live authenticated tests without separate explicit authorization.
5. Do not publish releases, push tags, deploy GitHub Pages, alter repository settings, change licensing, purchase developer membership, or request real credentials without owner approval. Prepare changes and instructions instead.
6. Use the existing Swift toolchain and build conventions. Keep macOS 14 compatibility; do not add Xcode project or third-party packages unless justified and approved. If the environment is not macOS, report blocked runtime checks accurately.
7. Commit logical changes separately if authorized. Provide a changelog, test evidence, risks, and a handoff. Never claim a test passed when it was not executed.

## 4. Repository map to verify

| File / directory | Purpose |
|---|---|
| `MeowBar/Sources/main.swift` | Application lifecycle, menu bar, island, alerts, store |
| `MeowBar/Sources/UsageService.swift` | Provider integrations, authentication, statusline, session clock |
| `MeowBar/Sources/PopoverView.swift` | Popover, history, mascot, status hierarchy |
| `MeowBar/Sources/SettingsView.swift` | Settings |
| `MeowBar/Sources/OnboardingView.swift` | First-launch experience |
| `MeowBar/Sources/AppSupport.swift` | Cache, history, JSON output, update checking |
| `MeowBar/Sources/Core/` | Pure logic |
| `Tests/MeowBarCoreTests/` | Unit tests |
| `MeowBar/Sources/statusline/main.swift` | Claude statusline helper |
| `Package.swift`, `build.sh`, `Info.plist` | Tests, build, version metadata (locate actual plist) |
| `.github/workflows/`, `README.md`, `index.html` | Release automation and public documentation |

## 5. P0 — Security and provider compatibility

### 5.1 Credential handling

Audit every credential read/write, subprocess invocation, request destination, error message and logging path. In particular, inspect Claude credential lookup and renewal, Codex app-server and file fallback, and Devin authentication integration. Prefer officially supported provider interfaces. Do not extend credential extraction or bypass provider restrictions; disable unsupported paths if necessary, with a clear migration plan and owner review.

- Minimize access scope; avoid broad Keychain enumeration where a supported scoped lookup exists.
- Avoid passing secret values as command-line arguments or exposing them through logs, diagnostic exports, crash reports or JSON output. Review existing subprocess and credential-write paths.
- Verify endpoint scheme/host and redirect handling before any authenticated request; reject unexpected destinations. Do not send tokens to third parties.
- Verify token refresh concurrency, failure handling, atomicity, and compatibility with provider CLI sessions. Avoid rewriting provider-owned credentials unless explicitly supported and necessary.
- Review local file permissions, symlink handling, cache contents, subprocess timeouts, cancellation, and command construction. Prefer structured process arguments over shell interpolation.
- Verify current official provider documentation and terms; record links, dates, and unresolved questions. Do not assume undocumented endpoints or credential reuse are permitted or stable.
- Add sanitized diagnostics and a `SECURITY.md` with private vulnerability-reporting instructions (owner to supply preferred channel).

### 5.2 Optional Claude features

Review the statusline bridge and automatic session-clock prompt. Preserve original user settings, perform atomic updates, detect conflicting edits, and provide reliable restoration. Any automatic prompt must be explicitly opt-in, clearly disclose possible quota/cost consumption, and be disableable. Never trigger paid or live requests in tests. If provider support is uncertain, document or disable the feature pending owner review.

### Acceptance criteria

No secrets in logs, fixtures, arguments or persisted usage exports; untrusted destinations rejected; failure paths tested with mocks; unsupported integrations identified; credential and settings side effects documented; no unauthorized live tests.

## 6. P0 — Reliability and testing

- Audit polling lifecycle, in-flight deduplication, actor/thread safety, cancellation, sleep/wake, offline handling, timeout, backoff with jitter and recovery after HTTP 429/401/403/5xx.
- Keep last-good cached values with explicit age and stale indicators. Distinguish unavailable, unknown, exhausted, unlimited and zero remaining; never present missing data as zero or 100%.
- Verify quota units, reset timestamps/time zones, DST, weekly/session boundaries, sparse history, forecast confidence and inconsistent provider responses. Suppress forecasts when evidence is insufficient.
- Ensure alerts fire once per threshold/window, respect preferences and do not repeatedly wake the system.
- Add mock-based tests for provider parsing, malformed payloads, reset transitions, stale cache, forecast edge cases, backoff, settings restoration, redaction and CLI output compatibility. Use fake clocks where appropriate.
- Run `swift test` and `./build.sh` on a suitable macOS environment. Add or improve CI tests without using real provider accounts or secrets.
- Measure memory, CPU and polling behavior on actual macOS before repeating performance claims; record test hardware and conditions.

## 7. P0 — Release and installation readiness

- Reconcile version metadata across plist, README, landing page, release workflow and update manifest; distinguish main-branch features from published-release features.
- Review build reproducibility, release artifact generation, checksums, update URL validation and release workflow permissions. Pin external CI actions where practical and use least privilege.
- Prepare Developer ID signing and notarization using existing `MEOWBAR_SIGN_ID` / `MEOWBAR_NOTARY_PROFILE` support if verified. Keep credentials outside the repository. Document prerequisites and owner-only setup; do not falsely claim notarization or bypass Gatekeeper.
- Validate DMG install, first launch, upgrade, uninstall, launch-at-login, Homebrew cask instructions and update checks. Test macOS 14+ on Apple Silicon; Intel support is optional and not in scope by default.
- Generate draft release notes and a release checklist. Do not select a final version or publish until owner approves.

## 8. P1 — UI/UX polish

Keep the current MeowBar visual language. Improve usability rather than redesigning indiscriminately.

- Preserve compact provider cards, percentage hierarchy, reset countdowns, pace markers, menu-bar icons and cat mascot.
- Ensure session and weekly limits are clearly distinguished. If one window is exhausted, show the actual blocking window and its reset; do not imply a shorter reset will restore access when a longer window is still exhausted. Inspect the screenshot case where Codex has session headroom but weekly quota is maxed.
- Clearly distinguish running, idle, disconnected, stale, rate-limited and authentication-required states. Provide actionable, non-destructive recovery controls.
- Check light/dark mode, contrast, VoiceOver labels, keyboard navigation, Reduce Motion, small screens, notch/island positioning, localization-safe layouts and long reset labels.
- Improve onboarding with provider detection, plain-language explanation of credential permissions, optional settings and skip/retry flows. Do not request unnecessary permissions.
- Validate history and pacing labels against actual data. Explain forecast uncertainty. Make cross-provider recommendations advisory, not automatic account switching.
- Use existing demo fixtures/screenshot tooling for repeatable visual regression checks; never show real account details in marketing screenshots.

## 9. P1 — Documentation and discovery

- Refine the README around problem, supported providers, demo, installation, privacy, troubleshooting, and contribution. Keep the tagline **Your AI limits, at a glance.**
- Correct version badges and platform support; clearly state which features ship in the latest release and which are unreleased.
- Expand privacy documentation: enumerate credential access, provider destinations, local history retention, optional subprocess/prompt behavior, update checks, settings modifications and how to revoke access/remove local data. Avoid claims broader than verified behavior.
- Add or improve `CONTRIBUTING.md`, `SECURITY.md`, issue templates, PR template and changelog. Preserve MIT licensing and existing copyright.
- Inspect existing `index.html`; polish it into a fast, responsive, accessible landing page with real screenshots, download button, compatibility notice, privacy explanation and source link. No analytics by default. Prepare GitHub Pages deployment instructions; actual deployment requires owner approval.
- Propose repository description and relevant topics (e.g., AI usage, Claude Code, Codex, macOS menu bar), and set out how owner can enable discussions and homepage link. Do not mutate settings without permission.

## 10. P2 — Product improvements only after P0/P1

First verify whether these already exist; improve rather than duplicate them. Prioritize with evidence from actual user feedback.

| Candidate | Requirement |
|---|---|
| Smarter usage advice | Explain which provider has usable capacity, why, and uncertainty; no automated routing |
| History improvements | Optional local retention/export with clear storage limits and no credentials |
| Provider health | Show connection status, last successful sync and actionable errors |
| Extensible providers | Small provider protocol or adapter refactor only if justified by existing architecture; no speculative integrations |
| Accessibility | Improve verified gaps without removing the mascot or compact experience |

Defer paid features, team dashboards, cloud sync, Windows/Linux ports and further integrations until adoption validates demand. Do not change the MIT license or add paywalls.

## 11. Launch and AI Lounge handoff (documentation only)

Prepare a short product introduction, demo GIF/screenshots, beta feedback questionnaire, and release announcement. Ask testers about installation trust, quota accuracy, usefulness, battery impact and missing providers. Suggest channels: AI Lounge, GitHub, relevant developer communities, Show HN and Product Hunt. Follow each community's current rules. Do not post or contact people on the owner's behalf.

Suggested initial goals (not forecasts): 10–20 willing testers, actionable feedback, resolution of critical issues, and a first milestone of 100 genuine users. Do not equate release downloads or stars with active users; use voluntary feedback rather than hidden telemetry.

## 12. Execution order and deliverables

1. **Audit:** baseline, architecture map, security/provider findings, current-vs-release feature matrix, test/build capabilities and prioritized backlog.
2. **P0 patch:** safe credential handling, reliability, tests and release readiness. Report blocked or owner-dependent items separately.
3. **P1 patch:** UI fixes, onboarding, documentation, landing page and community materials.
4. **P2 proposal:** evidence-based optional enhancements; implement only low-risk, approved items.
5. **Final handoff:** changed files, behavior changes, test commands/results, screenshots if available, outstanding risks, manual verification checklist and draft release notes.

Use a final status table with columns: task, priority, status (done/partial/blocked/deferred), files, evidence, owner action. Include exact commands to reproduce tests and builds. Report security findings privately rather than publishing exploitable details in public release notes.

## 13. Definition of done

- Existing core workflows preserved and verified where possible.
- Critical security findings resolved or explicitly blocked with mitigation; provider-policy uncertainties disclosed.
- Automated tests pass on supported environment, or unrun tests clearly labeled; no fabricated results.
- Clear and consistent quota/reset UI, onboarding, privacy and release documentation.
- Installation and release pipeline ready for owner-controlled signing and publishing.
- No actual user credentials, unauthorized external actions, destructive changes, telemetry or unapproved dependencies introduced.
- Owner can review a focused diff and decide whether to publish the next release.

**Start now:** inspect the repository and produce the initial evidence-based audit, then execute the safe P0 changes and proceed in priority order. Stop only for genuinely blocked or owner-controlled actions; continue independent safe work. Do not treat this brief as proof that any suspected defect exists.
