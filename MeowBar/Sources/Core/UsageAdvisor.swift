import Foundation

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
              let alternative = providers
                .filter({ $0.name != limited.provider.name })
                .compactMap({ alternative($0, now: now) })
                .max(by: { $0.priority < $1.priority }) else { return nil }

        let label = blockerLabel(for: limited.provider, blocker: limited.blocker)
        let limitText = limited.blocker.usedPercent >= 100
            ? "is blocked by its \(label) window"
            : "is nearing its \(label) limit"
        return "\(limited.provider.name) \(limitText). \(alternative.text). Quota data can lag; confirm before switching."
    }

    private static func alternative(_ provider: ProviderUsage,
                                    now: Date) -> (priority: Double, text: String)? {
        guard !provider.isStale, provider.error == nil, provider.action == nil,
              !provider.allWindows.contains(where: { $0.isUnknown(now: now) }) else { return nil }
        if let worst = provider.worstUsed(at: now) {
            let left = max(0, 100 - worst)
            guard left >= 30 else { return nil }
            return (left, "\(provider.name) has \(Int(left.rounded()))% left")
        }
        if provider.noteAccent?.lowercased() == "unlimited" {
            return (100, "\(provider.name) reports unlimited usage")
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
