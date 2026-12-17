import Foundation

// Stable projection behind `MeowBar --json`. The schema is intentionally small
// and additive: existing keys keep their meanings, while is_unknown tells
// scripts when a reset boundary has passed and the percentage is not current.
enum UsageExport {
    static func window(_ w: UsageWindow?, iso: ISO8601DateFormatter,
                       now: Date = Date()) -> Any {
        guard let w else { return NSNull() }
        return [
            "used_percent": w.usedPercent,
            "left_percent": max(0, 100 - w.usedPercent),
            "resets_at": w.resetsAt.map { iso.string(from: $0) } ?? NSNull(),
            "window_seconds": w.windowSeconds ?? NSNull(),
            "is_unknown": w.isUnknown(now: now),
        ] as [String: Any]
    }

    static func object(providers: [ProviderUsage], iso: ISO8601DateFormatter,
                       now: Date = Date()) -> [String: Any] {
        let projected = providers.map { u -> [String: Any] in
            ["name": u.name,
             "plan": u.note ?? NSNull(),
             "fetched_at": iso.string(from: u.fetchedAt),
             "session": window(u.session, iso: iso, now: now),
             "weekly": window(u.weekly, iso: iso, now: now),
             "extras": (u.extras ?? []).map {
                 ["label": $0.label, "window": window($0.window, iso: iso, now: now)]
             }]
        }
        return ["providers": projected]
    }
}
