import Foundation

// Pure data + math, Foundation only. Package.swift builds this folder alone as
// MeowBarCore for `swift test`; build.sh compiles it straight into the app.

struct UsageWindow: Codable, Equatable {
    var usedPercent: Double = 0
    var resetsAt: Date? = nil
    var windowSeconds: TimeInterval? = nil
}

// What the user can do about an error state — rendered as a button under it.
enum ProviderAction: Equatable {
    case installStatusline      // install/repair the Claude statusline bridge
    case renewClaude            // let Claude Code renew its own sign-in
    case runInTerminal(String)  // e.g. "codex login"
    case openApp(String)        // e.g. "Devin" in /Applications

    var title: String {
        switch self {
        case .installStatusline: return "Enable Always fresh"
        case .renewClaude: return "Renew sign-in"
        case .runInTerminal(let cmd): return "Run `\(cmd)` in Terminal"
        case .openApp(let app): return "Open \(app)"
        }
    }
}

// A named extra window — Claude's per-model weekly caps (seven_day_sonnet,
// seven_day_opus, …) ride alongside the main session/weekly pair.
struct NamedWindow: Codable, Equatable {
    var label: String
    var window: UsageWindow
}

struct ProviderUsage: Codable {
    var name: String
    var session: UsageWindow? = nil
    var weekly: UsageWindow? = nil
    var extras: [NamedWindow]? = nil
    var error: String? = nil
    var action: ProviderAction? = nil
    var note: String? = nil       // plan label, e.g. "Pro" — shown alongside bars
    var noteAccent: String? = nil // emphasized word, e.g. "unlimited" (green)
    var fetchedAt: Date = Date()
    // Showing a fallback copy (rate-limited, transient failure, or last run's
    // cache) rather than a fresh answer.
    var isStale = false
    // Runtime-only estimate after the opt-in Claude session-clock prompt. It
    // is deliberately outside CodingKeys and never replaces provider-reported
    // usage; the popover labels it as an estimate.
    var estimatedSessionReset: Date? = nil
    var hasData: Bool { session != nil || weekly != nil || !(extras ?? []).isEmpty }
    var isVisible: Bool { hasData || note != nil || noteAccent != nil }

    // Persist the numbers only — errors, actions and staleness are per-fetch.
    private enum CodingKeys: String, CodingKey {
        case name, session, weekly, extras, note, noteAccent, fetchedAt
    }
}

extension ProviderUsage {
    var allWindows: [UsageWindow] {
        [session, weekly].compactMap { $0 } + (extras ?? []).map(\.window)
    }

    func worstUsed(at now: Date) -> Double? {
        allWindows.filter { !$0.isUnknown(now: now) }.map(\.usedPercent).max()
    }

    var worstUsed: Double? { worstUsed(at: Date()) }

    // The window pinning you down. Near the cap (≥90%) the highest use is the
    // useful warning; once a window is actually exhausted (≥100%), the latest
    // reset is the real blocker — a shorter session reset must not imply access
    // returns while the weekly/model cap is still maxed. Expired windows are
    // unknown, so they cannot be evidence of a current block.
    func blocker(at now: Date) -> UsageWindow? {
        let blocking = allWindows.filter { !$0.isUnknown(now: now) && $0.usedPercent >= 90 }
        let exhausted = blocking.filter { $0.usedPercent >= 100 }
        if !exhausted.isEmpty {
            func resetKey(_ w: UsageWindow) -> TimeInterval {
                w.resetsAt?.timeIntervalSince(now) ?? .greatestFiniteMagnitude
            }
            return exhausted.max { resetKey($0) < resetKey($1) }
        }
        return blocking.max { $0.usedPercent < $1.usedPercent }
    }

    var blocker: UsageWindow? { blocker(at: Date()) }

    // Menu-bar number: the blocker's % left when something is ≥90% used;
    // otherwise the session % left.
    func displayLeft(at now: Date) -> Double? {
        if let b = blocker(at: now) { return 100 - b.usedPercent }
        guard let w = session ?? weekly, !w.isUnknown(now: now) else { return nil }
        return 100 - w.usedPercent
    }

    var displayLeft: Double? { displayLeft(at: Date()) }

    // The window the bar is displaying — same rule as displayLeft.
    func displayReset(at now: Date) -> Date? {
        if let b = blocker(at: now) { return b.resetsAt }
        guard let w = session ?? weekly, !w.isUnknown(now: now) else { return nil }
        return w.resetsAt
    }

    var displayReset: Date? { displayReset(at: Date()) }

    // Same window selection, for the "time to empty" display mode.
    func displayTimeToEmpty(at now: Date) -> TimeInterval? {
        if let b = blocker(at: now) { return b.timeToEmpty(now: now) }
        return (session ?? weekly)?.timeToEmpty(now: now)
    }

    var displayTimeToEmpty: TimeInterval? { displayTimeToEmpty(at: Date()) }

    // One-line summary for copying, e.g. "Claude: session 31% left · weekly
    // 85% left · resets in 2h 5m". Falls back to the plan note or the error.
    func shareLine(now: Date = Date()) -> String {
        var parts: [String] = []
        if let s = session, !s.isUnknown(now: now) {
            parts.append("\(name == "Devin" ? "daily" : "session") \(Int(max(0, 100 - s.usedPercent)))% left")
        }
        if let w = weekly, !w.isUnknown(now: now) {
            parts.append("weekly \(Int(max(0, 100 - w.usedPercent)))% left")
        }
        for e in extras ?? [] where !e.window.isUnknown(now: now) {
            parts.append("\(e.label.lowercased()) \(Int(max(0, 100 - e.window.usedPercent)))% left")
        }
        if parts.isEmpty, hasData {
            return "\(name): quota unknown — refresh pending"
        }
        if parts.isEmpty {
            if let noteAccent { return "\(name): \([note, noteAccent].compactMap { $0 }.joined(separator: " "))" }
            return "\(name): " + (error ?? "no data")
        }
        if let reset = session?.resetsAt ?? weekly?.resetsAt, reset > now {
            parts.append("resets in \(Countdown.compact(to: reset, now: now))")
        }
        return "\(name): " + parts.joined(separator: " · ")
    }

    // A transient failure (rate limit, network, server hiccup — anything
    // without a fix-it action) keeps the last good numbers, marked stale, for
    // up to 6h instead of flashing an error. Sign-in problems still show.
    static func merge(_ new: ProviderUsage, over old: ProviderUsage, now: Date = Date()) -> ProviderUsage {
        if !new.hasData, new.action == nil, old.hasData,
           now.timeIntervalSince(old.fetchedAt) < 6 * 3600 {
            var kept = old.normalized(now: now)
            kept.isStale = true
            return kept
        }
        return new.normalized(now: now)
    }

    // Copy with every window brought up to date (see UsageWindow.normalized).
    // Windows with an impossible reset are dropped here too, so a bad value
    // already sitting in the cache can't come back after an update.
    func normalized(now: Date = Date()) -> ProviderUsage {
        var u = self
        func keep(_ w: UsageWindow?) -> UsageWindow? {
            guard let w, !w.hasImpossibleReset(now: now) else { return nil }
            return w.normalized(now: now)
        }
        u.session = keep(session)
        u.weekly = keep(weekly)
        let kept = (extras ?? []).compactMap { e in
            keep(e.window).map { NamedWindow(label: e.label, window: $0) }
        }
        u.extras = extras == nil ? nil : (kept.isEmpty ? nil : kept)
        return u
    }
}

extension UsageWindow {
    // True once the reported reset instant has passed. The old percentage no
    // longer describes reality: the window may have reset, but it may also be
    // unchanged because the user has not started a new one. Only the provider
    // can tell those apart, so expired data is unknown — never silently zero.
    func isUnknown(now: Date = Date()) -> Bool {
        resetsAt.map { $0 <= now } ?? false
    }

    // A reset farther off than one whole window can't be real — a 5h window
    // can't reset in six years. That's a test fixture or a unit mix-up, not
    // quota data, so parsers drop the window instead of showing it.
    func hasImpossibleReset(now: Date = Date()) -> Bool {
        guard let reset = resetsAt, let win = windowSeconds, win > 0 else { return false }
        return reset.timeIntervalSince(now) > win * 1.05 + 300
    }

    // Kept as the cache/snapshot normalization hook. Reset arithmetic is not
    // guessed here; expiry is exposed through isUnknown instead.
    func normalized(now: Date = Date()) -> UsageWindow { self }

    // Fraction of the window already elapsed — where an even burn would be.
    func elapsedFraction(now: Date = Date()) -> Double? {
        guard !isUnknown(now: now), let win = windowSeconds, win > 0, let reset = resetsAt else { return nil }
        return min(1, max(0, (win - reset.timeIntervalSince(now)) / win))
    }

    // Severity of the pace verdict, for coloring. Ordered: how worried the
    // cat should be.
    enum PaceSeverity: Int {
        case none = 0   // silent — not enough signal, or no window
        case good       // plenty left
        case ok         // comfortable
        case warn       // cutting it close
        case bad        // will run out, or already maxed
    }

    // Projected usage at reset (linear burn since the window opened) → a
    // short verdict + how alarming it is. Silent until there's signal: 10%
    // of the window gone (30 min of a 5h window, ~17h of a week) unless usage
    // is already high — 3h into a week says little about Friday.
    // Seconds until the window hits 100% at the current burn pace — nil when
    // there's no signal yet or the pace won't max it out before reset. Same
    // gates as the pace verdict, so the number never appears without one.
    func timeToEmpty(now: Date = Date()) -> TimeInterval? {
        guard !isUnknown(now: now), let win = windowSeconds, let reset = resetsAt,
              usedPercent > 0, usedPercent < 100 else { return nil }
        let remaining = reset.timeIntervalSince(now)
        let elapsed = win - remaining
        guard elapsed > 600, elapsed >= win * 0.1 || usedPercent >= 30 else { return nil }
        let usedFrac = usedPercent / 100
        guard usedFrac * win / elapsed >= 1 else { return nil }
        let secondsToFull = (1 - usedFrac) * elapsed / usedFrac
        return secondsToFull < remaining ? secondsToFull : nil
    }

    private func pace(now: Date) -> (verdict: String, severity: PaceSeverity) {
        guard !isUnknown(now: now), let win = windowSeconds, let reset = resetsAt else { return ("", .none) }
        if usedPercent >= 100 { return ("maxed", .bad) }
        let remaining = reset.timeIntervalSince(now)
        let elapsed = win - remaining
        guard elapsed > 600, elapsed >= win * 0.1 || usedPercent >= 30 else { return ("", .none) }
        let projected = usedPercent / 100 * win / elapsed
        if let toEmpty = timeToEmpty(now: now) {
            return ("may run out in ~\(Countdown.rough(toEmpty))", .bad)
        }
        if projected >= 1 { return ("cutting it close", .warn) }
        if projected < 0.55 { return ("plenty left", .good) }
        if projected < 0.85 { return ("comfortable", .ok) }
        return ("cutting it close", .warn)
    }

    func paceVerdict(now: Date = Date()) -> String { pace(now: now).verdict }
    func paceSeverity(now: Date = Date()) -> PaceSeverity { pace(now: now).severity }
}

// Extra windows keyed like "seven_day_sonnet" / "five_hour_extra" in the
// usage payloads — the base pair (five_hour, seven_day) is handled elsewhere.
enum ExtraWindows {
    static func label(forKey key: String) -> String? {
        guard let suffix = suffix(forKey: key) else { return nil }
        if suffix == "oauth_apps" { return "OAuth apps" }
        return suffix.split(separator: "_")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    static func windowSeconds(forKey key: String) -> TimeInterval? {
        if key.hasPrefix("five_hour_") { return 18000 }
        if key.hasPrefix("seven_day_") { return 604800 }
        return nil
    }

    // The part after the duration prefix, or nil for base/other keys.
    private static func suffix(forKey key: String) -> String? {
        for p in ["five_hour_", "seven_day_"] where key.hasPrefix(p) {
            let s = String(key.dropFirst(p.count))
            return s.isEmpty ? nil : s
        }
        return nil
    }
}

enum Countdown {
    // "in 4h 52m" / "in 6d 22h" / "in <1m" — never "in 0m".
    static func long(to date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(date.timeIntervalSince(now)))
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "in \(d)d \(h)h" }
        if h > 0 { return "in \(h)h \(m)m" }
        return m > 0 ? "in \(m)m" : "in <1m"
    }

    // "4h59m" / "6d10h" / "<1m" — the menu bar's countdown mode.
    static func compact(to date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(date.timeIntervalSince(now)))
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d)d\(h)h" }
        if h > 0 { return "\(h)h\(m)m" }
        return m > 0 ? "\(m)m" : "<1m"
    }

    // Coarse durations for projections — no false precision: 5-min steps
    // under an hour, 15-min steps under a day, 6-hour steps beyond.
    static func rough(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 3600 {
            let m = max(5, Int((s / 300).rounded()) * 5)
            return m >= 60 ? "1h" : "\(m)m"
        }
        if s < 86400 {
            let q = Int((s / 900).rounded()), h = q / 4, m = (q % 4) * 15
            if h >= 24 { return "1d" }
            return m == 0 ? "\(h)h" : "\(h)h \(m)m"
        }
        let h6 = Int((s / 21600).rounded()) * 6, d = h6 / 24, h = h6 % 24
        return h == 0 ? "\(d)d" : "\(d)d \(h)h"
    }

    // "just now" / "4m ago" / "2h ago" — footer freshness.
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        return "\(s / 86400)d ago"
    }
}

enum AppVersion {
    // Dotted numeric compare: "1.10" > "1.9", "1.1" == "1.1.0".
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
