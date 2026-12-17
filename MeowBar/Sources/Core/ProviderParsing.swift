import Foundation

// Provider payload parsing lives here (Foundation-only) so malformed fixtures
// can be tested without touching credentials, processes or the network.

enum PlanNames {
    static func display(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        if lower.contains("enterprise") { return "Enterprise" }
        if lower.contains("team") { return "Team" }
        if lower.contains("business") { return "Business" }
        if lower.contains("max") { return "Max" }
        if lower.contains("plus") { return "Plus" }
        if lower.contains("pro") { return "Pro" }
        if lower.contains("free") { return "Free" }
        return raw.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

enum ProviderParse {
    static func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    static func integer(_ any: Any?) -> Int? {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) }
        return nil
    }

    // Anthropic returns fractional seconds ("...22:59:59.843964+00:00"), which
    // the plain .withInternetDateTime options reject — try with, then without.
    static func iso8601(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func unixDate(_ any: Any?) -> Date? {
        guard let ts = number(any) else { return nil }
        return Date(timeIntervalSince1970: ts > 1e12 ? ts / 1000 : ts)
    }
}

// Converts the JSON Claude Code pipes to a status-line command into the
// minimal quota snapshot MeowBar stores locally. Shared by the helper binary
// and tests so the documented wire shape is exercised exactly once.
enum ClaudeStatuslineExtractor {
    static func snapshot(root: [String: Any], observedAt: Date = Date()) -> [String: Any] {
        var snap: [String: Any] = ["observed_at": observedAt.timeIntervalSince1970]
        if let v = root["version"] as? String { snap["claude_version"] = v }

        // Tolerant: window key names have drifted between releases
        // (five_hour/seven_day plus sonnet/opus/oauth_apps variants).
        var windows: [String: Any] = [:]
        if let rl = root["rate_limits"] as? [String: Any] {
            for (key, val) in rl {
                guard let w = val as? [String: Any] else { continue }
                var win: [String: Any] = [:]
                if let p = w["used_percentage"] as? Double { win["used_percentage"] = p }
                else if let p = w["used_percentage"] as? Int { win["used_percentage"] = p }
                else if let p = w["utilization"] as? Double { win["used_percentage"] = p }
                if let r = w["resets_at"] as? String { win["resets_at"] = r }
                else if let r = w["resets_at"] as? Double { win["resets_at"] = r }
                else if let r = w["resets_at"] as? Int { win["resets_at"] = r }
                if key == "spend_limit", let period = w["period"] as? String {
                    win["period"] = period
                }
                if !win.isEmpty { windows[key] = win }
            }
        }
        if !windows.isEmpty { snap["windows"] = windows }
        return snap
    }
}

// Claude auth status classification. `oauth_token` is deliberately not
// metered by itself: `claude setup-token` can represent a subscription login,
// while ANTHROPIC_AUTH_TOKEN may be a gateway that still exposes spend-limit
// quota. API keys, key helpers, managed Console keys and cloud providers are
// the configurations with no Claude plan windows to display.
enum ClaudeAuthClassifier {
    static func metered(method: String?, provider: String?, apiKeySource: String?) -> Bool {
        let method = method?.lowercased() ?? ""
        let provider = provider?.lowercased() ?? ""
        let source = apiKeySource?.lowercased() ?? ""
        let meteredMethods = ["apikey", "api_key", "api_key_helper",
                              "api", "console", "bedrock", "vertex", "foundry", "third_party"]
        let meteredProviders = ["bedrock", "vertex", "foundry"]
        return meteredMethods.contains(method)
            || meteredProviders.contains(provider)
            || (method == "claude.ai" && source == "/login managed key")
    }
}

enum ClaudeSnapshotParser {
    // Statusline snapshot → ProviderUsage. nil = nothing usable pushed yet
    // (no quota-bearing Claude Code render has been observed yet).
    static func usage(from snap: [String: Any], now: Date = Date()) -> ProviderUsage? {
        guard let windows = snap["windows"] as? [String: Any] else { return nil }
        var u = ProviderUsage(name: "Claude")
        u.session = window(windows["five_hour"], seconds: 18000, now: now)
        u.weekly = window(windows["seven_day"], seconds: 604800, now: now)
        var extras: [NamedWindow] = []
        if let spend = windows["spend_limit"] as? [String: Any],
           let w = window(spend, seconds: spendWindowSeconds(spend["period"] as? String), now: now),
           w.resetsAt != nil || w.usedPercent > 0 {
            extras.append(NamedWindow(label: "Spend", window: w))
        }
        for (key, val) in windows {
            guard let label = ExtraWindows.label(forKey: key),
                  let w = window(val, seconds: ExtraWindows.windowSeconds(forKey: key) ?? 604800, now: now),
                  w.resetsAt != nil || w.usedPercent > 0
            else { continue }
            extras.append(NamedWindow(label: label, window: w))
        }
        u.extras = extras.isEmpty ? nil : extras.sorted { $0.label < $1.label }
        guard u.hasData else { return nil }
        if let ts = ProviderParse.number(snap["observed_at"]) {
            u.fetchedAt = Date(timeIntervalSince1970: ts)
        }
        if let ts = ProviderParse.number(snap["observed_at"]),
           now.timeIntervalSince1970 - ts > 6 * 3600 { return nil }
        // A crossed reset boundary stays in the payload as an explicitly
        // unknown window (UsageWindow.isUnknown). That preserves positive
        // evidence the old window ended — which the opt-in session clock can
        // act on — without ever rewriting the old percentage to zero.
        return u
    }

    static func spendWindowSeconds(_ period: String?) -> TimeInterval? {
        switch period?.lowercased() {
        case "daily": return 86400
        case "weekly": return 604800
        default: return nil  // monthly periods vary; do not invent a pace width
        }
    }

    static func window(_ any: Any?, seconds: TimeInterval?, now: Date = Date()) -> UsageWindow? {
        guard let w = any as? [String: Any],
              w["used_percentage"] != nil || w["resets_at"] != nil else { return nil }
        var win = UsageWindow(windowSeconds: seconds)
        win.usedPercent = min(100, max(0, ProviderParse.number(w["used_percentage"]) ?? 0))
        if let s = w["resets_at"] as? String { win.resetsAt = ProviderParse.iso8601(s) }
        else { win.resetsAt = ProviderParse.unixDate(w["resets_at"]) }
        guard !win.hasImpossibleReset(now: now) else { return nil }
        return win
    }
}

enum CodexUsageParser {
    // app-server response projection: auth method, plan, primary/secondary
    // windows and the unlimited credit flag. Sign-in errors stay in the app
    // layer because they decide which recovery action to show.
    static func usage(accountResult: [String: Any], rateLimitResult: [String: Any],
                      now: Date = Date()) -> ProviderUsage {
        var u = ProviderUsage(name: "Codex")
        let account = accountResult["account"] as? [String: Any]
        let rl = rateLimitResult["rateLimits"] as? [String: Any] ?? [:]
        u.session = window(rl["primary"], now: now)
        u.weekly = window(rl["secondary"], now: now)
        let credits = rl["credits"] as? [String: Any] ?? [:]
        let plan = PlanNames.display((rl["planType"] as? String) ?? (account?["planType"] as? String))
        if credits["unlimited"] as? Bool == true {
            u.note = plan ?? "Plan"
            u.noteAccent = "unlimited"
        } else {
            u.note = plan
        }
        return u
    }

    static func window(_ any: Any?, now: Date = Date()) -> UsageWindow? {
        guard let w = any as? [String: Any],
              w["usedPercent"] != nil || w["windowDurationMins"] != nil || w["resetsAt"] != nil else { return nil }
        var win = UsageWindow()
        win.usedPercent = min(100, max(0, ProviderParse.number(w["usedPercent"]) ?? 0))
        if let mins = ProviderParse.number(w["windowDurationMins"]) {
            win.windowSeconds = mins * 60
        }
        win.resetsAt = ProviderParse.unixDate(w["resetsAt"])
        guard !win.hasImpossibleReset(now: now) else { return nil }
        return win
    }
}

enum DevinUsageParser {
    // Connect-RPC proto3 JSON omits zero-valued fields. A reset timestamp
    // without a remaining-percent field therefore means 0% remains (100% used),
    // not "missing". Hidden windows are omitted when the plan says so.
    static func usage(userStatus root: [String: Any]) -> ProviderUsage {
        var u = ProviderUsage(name: "Devin")
        guard let plan = (root["userStatus"] as? [String: Any])?["planStatus"] as? [String: Any] else {
            u.error = "Devin usage unavailable"
            return u
        }
        let planInfo = plan["planInfo"] as? [String: Any] ?? [:]
        let planName = planInfo["planName"] as? String
        let strategy = planInfo["billingStrategy"] as? String
        if let strategy, strategy != "BILLING_STRATEGY_QUOTA" {
            u.note = planName
            u.error = "Devin: this plan does not report quota windows"
            return u
        }
        let monthly = ProviderParse.integer(planInfo["monthlyPromptCredits"])
        let available = ProviderParse.integer(plan["availablePromptCredits"])
        if monthly == -1 || (available ?? 0) < 0 {
            u.note = planName ?? "Plan"
            u.noteAccent = "unlimited"
            return u
        }
        u.note = planName
        func hidden(_ key: String) -> Bool {
            (plan[key] as? Bool) ?? (planInfo[key] as? Bool) ?? false
        }
        if !hidden("hideDailyQuota") {
            u.session = quota(plan, remainingKey: "dailyQuotaRemainingPercent",
                              resetKey: "dailyQuotaResetAtUnix", seconds: 86400)
        }
        if !hidden("hideWeeklyQuota") {
            u.weekly = quota(plan, remainingKey: "weeklyQuotaRemainingPercent",
                             resetKey: "weeklyQuotaResetAtUnix", seconds: 604800)
        }
        if !u.hasData { u.error = "Devin: this plan reports no quota data" }
        return u
    }

    private static func quota(_ plan: [String: Any], remainingKey: String,
                              resetKey: String, seconds: TimeInterval) -> UsageWindow? {
        let reset = ProviderParse.unixDate(plan[resetKey])
        let remaining = ProviderParse.number(plan[remainingKey])
        guard remaining != nil || reset != nil else { return nil }
        var w = UsageWindow(usedPercent: max(0, min(100, 100 - (remaining ?? 0))),
                            resetsAt: reset, windowSeconds: seconds)
        if remaining == nil { w.usedPercent = 100 }
        return w
    }
}

struct DevinCLICredential: Equatable {
    var accessToken: String
    var apiServerURL: String
}

enum DevinCLICredentialParser {
    // The documented credentials.toml format is a small top-level string map.
    // This deliberately accepts only simple one-line basic strings; anything
    // richer is ignored rather than misparsed around a secret value.
    static func parse(_ text: String, defaultServer: String = "https://server.codeium.com") -> DevinCLICredential? {
        var values: [String: String] = [:]
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let valueStart = line.index(after: eq)
            var value = line[valueStart...].trimmingCharacters(in: .whitespaces)
            // A comment can follow whitespace after a complete quoted string.
            guard value.first == "\"", let end = closingQuote(in: value), end == value.index(before: value.endIndex) || value[value.index(after: end)...].trimmingCharacters(in: .whitespaces).hasPrefix("#") else { continue }
            value = String(value[value.index(after: value.startIndex)..<end])
            values[key] = unescape(value)
        }
        guard let token = values["windsurf_api_key"], !token.isEmpty else { return nil }
        let server = values["api_server_url"].flatMap { $0.isEmpty ? nil : $0 } ?? defaultServer
        return DevinCLICredential(accessToken: token, apiServerURL: server)
    }

    private static func closingQuote(in s: String) -> String.Index? {
        var escaped = false
        var i = s.index(after: s.startIndex)
        while i < s.endIndex {
            if escaped { escaped = false }
            else if s[i] == "\\" { escaped = true }
            else if s[i] == "\"" { return i }
            i = s.index(after: i)
        }
        return nil
    }

    private static func unescape(_ s: String) -> String {
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            guard s[i] == "\\", i < s.index(before: s.endIndex) else {
                out.append(s[i]); i = s.index(after: i); continue
            }
            let n = s.index(after: i)
            switch s[n] {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "r": out.append("\r")
            case "\"": out.append("\"")
            case "\\": out.append("\\")
            default: out.append(s[n])
            }
            i = s.index(after: n)
        }
        return out
    }
}
