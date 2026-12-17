import Foundation

struct ProviderAlternative: Equatable {
    var name: String
    var leftPercent: Double?
    var unlimited: Bool

    var priority: Double { leftPercent ?? (unlimited ? 100 : 0) }
    var summary: String {
        if unlimited { return "\(name) reports unlimited usage" }
        return "\(name) has \(Int((leftPercent ?? 0).rounded()))% left"
    }
}

// Advisory-only cross-provider guidance. It never routes work and it refuses
// to recommend stale, erroring or unknown quota data as a safe alternative.
enum UsageAdvisor {
    static func advice(providers: [ProviderUsage], now: Date = Date()) -> String? {
        let constrained = providers.compactMap { provider -> (provider: ProviderUsage, blocker: UsageWindow, worst: Double)? in
            guard let blocker = provider.blocker(at: now),
                  let worst = provider.worstUsed(at: now) else { return nil }
            return (provider, blocker, worst)
        }
        guard let limited = constrained.max(by: { $0.worst < $1.worst }),
              let alternative = bestAlternative(in: providers, excluding: limited.provider.name, now: now) else { return nil }

        let label = blockerLabel(for: limited.provider, blocker: limited.blocker)
        let limitText = limited.blocker.usedPercent >= 100
            ? "is blocked by its \(label) window"
            : "is nearing its \(label) limit"
        return "\(limited.provider.name) \(limitText). \(alternative.summary). Quota data can lag; confirm before switching."
    }

    static func bestAlternative(in providers: [ProviderUsage], excluding name: String,
                                now: Date = Date()) -> ProviderAlternative? {
        providers
            .filter { $0.name != name }
            .compactMap { alternative($0, now: now) }
            .max { $0.priority < $1.priority }
    }

    private static func alternative(_ provider: ProviderUsage,
                                    now: Date) -> ProviderAlternative? {
        guard !provider.isStale, provider.error == nil, provider.action == nil,
              !provider.allWindows.contains(where: { $0.isUnknown(now: now) }) else { return nil }
        if let worst = provider.worstUsed(at: now) {
            let left = max(0, 100 - worst)
            guard left >= 30 else { return nil }
            return ProviderAlternative(name: provider.name, leftPercent: left, unlimited: false)
        }
        if provider.noteAccent?.lowercased() == "unlimited" {
            return ProviderAlternative(name: provider.name, leftPercent: nil, unlimited: true)
        }
        return nil
    }

    private static func blockerLabel(for provider: ProviderUsage, blocker: UsageWindow) -> String {
        if let session = provider.session, session == blocker {
            return provider.name == "Devin" ? "daily" : "session"
        }
        if let weekly = provider.weekly, weekly == blocker { return "weekly" }
        if let extra = (provider.extras ?? []).first(where: { $0.window == blocker }) {
            return extra.label.lowercased()
        }
        return "current quota"
    }
}
