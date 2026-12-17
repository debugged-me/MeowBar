import SwiftUI
import AppKit

// Derive from the semantic foreground instead of a fixed gray. It remains
// legible when the glass moves over light, dark, or tinted UI.
private func supportingText(_ scheme: ColorScheme) -> Color {
    Color.primary.opacity(scheme == .dark ? 0.76 : 0.70)
}

private func successColor(_ scheme: ColorScheme) -> Color {
    scheme == .dark
        ? Color(red: 0.31, green: 0.93, blue: 0.55)
        : Color(red: 0.00, green: 0.43, blue: 0.19)
}

// One curve for every popover resize: SwiftUI animates the layout with it
// and PopoverHostingController animates the window with it, so the glass
// edge and the content below it move as one.
enum PopoverMotion {
    static let duration: TimeInterval = 0.25
    private static let curve: (Float, Float, Float, Float) = (0.25, 0.1, 0.25, 1.0)
    static let resize = Animation.timingCurve(Double(curve.0), Double(curve.1),
                                              Double(curve.2), Double(curve.3),
                                              duration: duration)
    static var timingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: curve.0, curve.1, curve.2, curve.3)
    }
}

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    // Natural size, reported on every layout change; AppDelegate sizes the
    // popover from it (animated while open).
    var onSizeChange: (CGSize) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Expansion lives here so the 1/2/3 keys (posted from the keyDown
    // monitor in main.swift) can toggle providers from outside the blocks.
    @State private var expandedProviders: Set<String> = []

    var body: some View {
        surface
            // Natural height, pinned to the top: while the popover window
            // glides to a new height, any slack is at the bottom edge where
            // the motion is — content is never re-centered or squeezed.
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { onSizeChange($0) }
            .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var surface: some View {
        if #available(macOS 26.0, *) {
            // Keep the surface untinted so Liquid Glass can sample the desktop.
            // Semantic foreground colours below retain contrast as it changes.
            content.glassEffect(.regular, in: .rect(cornerRadius: 16))
        } else {
            content.background(.ultraThickMaterial)
        }
    }

    private var providers: [ProviderUsage] {
        var list = [store.claude, store.codex]
        if store.devin.isVisible { list.append(store.devin) }
        return list
    }

    private var content: some View {
        // One flat list, battery-menu style: hairlines between sections
        // instead of a bordered card per provider.
        VStack(alignment: .leading, spacing: 4) {
            header
            ForEach(Array(providers.enumerated()), id: \.offset) { i, usage in
                hairline
                ProviderBlock(usage: usage,
                              running: runningFlag(usage.name),
                              store: store,
                              expanded: expandedBinding(usage.name),
                              delay: 0.04 + Double(i) * 0.05)
            }
            hairline
            footer
        }
        .padding(10)
        .frame(width: 304)
        .foregroundStyle(.primary)
        .onReceive(NotificationCenter.default.publisher(for: .init("meowbar.toggleProvider"))) { note in
            guard let s = note.object as? String, let n = Int(s),
                  providers.indices.contains(n - 1) else { return }
            let name = providers[n - 1].name
            guard providers[n - 1].hasData else { return }
            withAnimation(reduceMotion ? nil : PopoverMotion.resize) {
                if expandedProviders.contains(name) {
                    expandedProviders.remove(name)
                } else {
                    expandedProviders.insert(name)
                }
            }
        }
    }

    private func runningFlag(_ name: String) -> Bool {
        switch name {
        case "Claude": return store.claudeRunning
        case "Codex": return store.codexRunning
        case "Devin": return store.devinRunning
        default: return false
        }
    }

    private func expandedBinding(_ name: String) -> Binding<Bool> {
        Binding(
            get: { expandedProviders.contains(name) },
            set: { on in
                if on { expandedProviders.insert(name) } else { expandedProviders.remove(name) }
            })
    }

    // MARK: Header — the cat plus the one line you'd read first

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10))
            .frame(height: 0.5)
            .padding(.horizontal, 10)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(statusLine.color.opacity(colorScheme == .dark ? 0.16 : 0.10))
                CatView(mood: catMood, size: 15, animating: store.popoverShown)
                    .offset(x: 4)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 1) {
                Text(statusLine.text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(statusLine.color)
                    .lineLimit(1)
                // The answer to "so what do I use instead?" — one quiet line
                // under the headline, only when something is limited and
                // another provider has fresh headroom.
                if let alt = alternativeLine {
                    Text(alt)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(supportingText(colorScheme))
                        .lineLimit(1)
                        .help("Quota data can lag. Confirm before switching.")
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    // "Codex has 86% left" when a provider is at or near its wall. Reuses the
    // advisor's rules: stale, erroring or unknown data is never suggested.
    private var alternativeLine: String? {
        guard let limited = providers
                .filter({ ($0.worstUsed ?? 0) >= 90 })
                .max(by: { ($0.worstUsed ?? 0) < ($1.worstUsed ?? 0) }),
              let alt = UsageAdvisor.bestAlternative(in: providers, excluding: limited.name)
        else { return nil }
        return alt.unlimited ? "\(alt.name) is unlimited" : alt.summary
    }

    // What the whole popover boils down to, worst news first.
    private var statusLine: (text: String, color: Color) {
        if let u = providers.first(where: { ($0.worstUsed ?? 0) >= 100 }) {
            // The one fact you opened this for: when you can work again.
            let reset = u.blocker?.resetsAt.flatMap { $0 > Date() ? $0 : nil }
            return ("\(u.name) maxed" + (reset.map { " · back \(Countdown.long(to: $0))" } ?? ""), .red)
        }
        if let u = providers.first(where: { ($0.worstUsed ?? 0) >= 90 }) {
            let eta = u.displayTimeToEmpty
            return ("\(u.name) near the limit" + (eta.map { " · out in ~\(Countdown.rough($0))" } ?? ""), .orange)
        }
        if let u = providers.first(where: { $0.action != nil }) {
            return ("\(u.name) needs attention", .red)
        }
        if let until = store.celebrateUntil, until > Date() {
            return ("Limits refreshed", successColor(colorScheme))
        }
        let running = [("Claude", store.claudeRunning), ("Codex", store.codexRunning),
                       ("Devin", store.devinRunning)].filter(\.1)
        if running.count == 1 { return ("\(running[0].0) is working", successColor(colorScheme)) }
        if running.count > 1 { return ("\(running.count) agents working", successColor(colorScheme)) }
        return ("All quiet", supportingText(colorScheme))
    }

    private var catMood: CatView.Mood {
        if let until = store.celebrateUntil, until > Date() { return .celebrating }
        if providers.contains(where: { ($0.worstUsed ?? 0) >= 90 }) { return .startled }
        if store.claudeRunning || store.codexRunning || store.devinRunning { return .working }
        return .napping
    }

    // MARK: Footer — freshness left, actions behind one gear

    private var footer: some View {
        HStack(spacing: 6) {
            if let at = store.lastUpdated {
                Text("Updated \(Countdown.ago(at))")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(supportingText(colorScheme))
                    .textCase(.uppercase)
            }
            Spacer()
            Button { store.refresh(userInitiated: true) } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.07), in: .circle)
            }
            .buttonStyle(.plain)
            .controlSize(.small)
            .help("Refresh now (r)")
            settingsMenu
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    private var settingsMenu: some View {
        Menu {
            Button("About MeowBar") {
                NotificationCenter.default.post(name: .init("meowbar.openAbout"), object: nil)
            }
            Button("Settings…") {
                NotificationCenter.default.post(name: .init("meowbar.openSettings"), object: nil)
            }
            .keyboardShortcut(",")
            if let update = store.update, UpdateCheck.downloadURL(update) != nil {
                Divider()
                Button(store.updateDownloading ? "Downloading MeowBar \(update.version)…" : "Download MeowBar \(update.version)…") {
                    store.downloadUpdate()
                }
                .disabled(store.updateDownloading)
            } else if UpdateCheck.feedURL != nil {
                Button("Check for Updates…") {
                    NotificationCenter.default.post(name: .init("meowbar.checkUpdates"), object: nil)
                }
            }
            Divider()
            Button("Quit MeowBar") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "gearshape")
                .font(.caption.weight(.semibold))
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(0.07), in: .circle)
                .overlay(alignment: .topTrailing) {
                    if store.update != nil {
                        Circle().fill(.red).frame(width: 5, height: 5).offset(x: 2.5, y: -2.5)
                    }
                }
                .padding(2)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings and updates (q to quit)")
    }
}

struct ProviderBlock: View {
    let usage: ProviderUsage
    var running: Bool = false
    var store: UsageStore? = nil
    var expanded: Binding<Bool> = .constant(false)
    var delay: Double = 0
    @State private var appeared = false
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var brandColor: Color {
        switch usage.name {
        case "Claude":
            return colorScheme == .dark
                ? Color(red: 1.00, green: 0.60, blue: 0.45)
                : Color(red: 0.70, green: 0.29, blue: 0.18)
        case "Codex":
            return colorScheme == .dark
                ? Color(red: 0.27, green: 0.91, blue: 0.69)
                : Color(red: 0.00, green: 0.45, blue: 0.34)
        default: return .primary
        }
    }

    private var providerIcon: NSImage? {
        Bundle.main.image(forResource: usage.name.lowercased())
    }

    // History needs metered windows; task stats need spans. Either unlocks
    // the chevron — Devin has no windows but can still log tasks.
    private var canExpand: Bool { (usage.hasData || hasTodayTasks) && store != nil }

    private var hasTodayTasks: Bool {
        guard let store else { return false }
        return store.taskStart[usage.name] != nil
            || TaskStats.today(store.taskSpans, provider: usage.name).count > 0
    }

    // Right-click → jump into the tool: CLIs land in Terminal, Devin opens its app.
    private var openAction: ProviderAction? {
        switch usage.name {
        case "Claude": return .runInTerminal("claude")
        case "Codex": return .runInTerminal("codex")
        case "Devin": return .openApp("Devin")
        default: return nil
        }
    }

    private var openTitle: String {
        usage.name == "Devin" ? "Open Devin" : "Open \(usage.name) in Terminal"
    }

    // "now" under a minute, "4 min" under an hour, "1h24m" beyond — a bare
    // "4m" reads as "million" outside a countdown context.
    private func liveDur(_ secs: TimeInterval) -> String {
        if secs < 60 { return "now" }
        if secs < 3600 { return "\(Int(secs / 60)) min" }
        return Countdown.compact(to: Date().addingTimeInterval(secs))
    }

    // " · 5h" / " · 7d" — the span suffix an extra window's row title carries.
    private func extraSpanSuffix(_ w: UsageWindow) -> String {
        guard let s = w.windowSeconds else { return "" }
        return s >= 86400 ? " · \(Int(s / 86400))d" : " · \(Int(s / 3600))h"
    }

    // "working 4 min · burned 3% · 2 tasks today" / "3 tasks · 1h24m today ·
    // last burned 4%" — nil when there's nothing to say. Kept short: the
    // running chip already carries the live duration, and the +N chip covers
    // the whole day's burn, so this line stays under the 304pt popover.
    private var taskLine: String? {
        guard let store else { return nil }
        let (count, secs) = TaskStats.today(store.taskSpans, provider: usage.name)
        let samples = store.history[usage.name] ?? []
        var parts: [String] = []
        if running, let st = store.taskStart[usage.name] {
            var live = "working \(liveDur(Date().timeIntervalSince(st)))"
            let burned = UsageHistory.burnBetween(st, Date(), in: samples)
            if burned >= 0.5 { live += " · burned \(Int(burned.rounded()))%" }
            parts.append(live)
            if count > 0 { parts.append("\(count) task\(count == 1 ? "" : "s") today") }
        } else if count > 0 {
            var seg = "\(count) task\(count == 1 ? "" : "s")"
            if secs >= 60 { seg += " · \(liveDur(secs))" }
            parts.append(seg + " today")
            let day = Calendar.current.startOfDay(for: Date())
            if let last = store.taskSpans.last(where: {
                    $0.provider == usage.name && $0.end > day }) {
                let burned = UsageHistory.burnBetween(last.start, last.end, in: samples)
                if burned >= 0.5 { parts.append("last burned \(Int(burned.rounded()))%") }
            }
        }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        // Devin has no metered windows — give the row something to say: when
        // the last agent turn happened, read from its session log.
        if usage.name == "Devin", !usage.hasData, !running, let at = store.devinLastActive {
            return "Last active \(Countdown.ago(at))"
        }
        return nil
    }

    // The exhausted window that is blocking this provider right now, if any
    // (the latest-resetting one when several are maxed — see `blocker`).
    private var blockingWindow: UsageWindow? {
        guard let b = usage.blocker, b.usedPercent >= 100 else { return nil }
        return b
    }

    private var stateDescription: String {
        if running { return "running" }
        if usage.action != nil { return "action required" }
        if usage.isStale { return "showing stale data" }
        if let error = usage.error?.lowercased() {
            if error.contains("offline") || error.contains("network") || error.contains("connect") {
                return "disconnected"
            }
            if error.contains("rate limit") || error.contains("429") || error.contains("backing off") {
                return "rate limited"
            }
            return "attention needed"
        }
        return usage.hasData ? "idle" : "no quota data"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // header: icon + name (› opens history) + running/stale …… plan pill
            HStack(spacing: 6) {
                if let icon = providerIcon {
                    Image(nsImage: icon).renderingMode(.template)
                        .resizable().aspectRatio(contentMode: .fit)
                        .frame(width: 12, height: 12)
                        .foregroundStyle(brandColor)
                        .frame(width: 22, height: 22)
                        .background(brandColor.opacity(colorScheme == .dark ? 0.17 : 0.10), in: .circle)
                        .accessibilityHidden(true)
                }
                let name = Text(usage.name).font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary).lineLimit(1)
                if canExpand {
                    Button {
                        withAnimation(reduceMotion ? nil : PopoverMotion.resize) {
                            expanded.wrappedValue.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            name
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(supportingText(colorScheme))
                                .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(expanded.wrappedValue ? "Hide history" : "Show the last 7 days")
                    .accessibilityLabel("\(usage.name), \(stateDescription)")
                    .accessibilityValue(expanded.wrappedValue ? "expanded" : "collapsed")
                    .accessibilityHint(expanded.wrappedValue ? "Hide task timing and history" : "Show task timing and the last 7 days")
                } else {
                    name
                }
                if running {
                    // A still dot: the cat is the one live animation, and the
                    // duration lives in the expanded card's "working 4 min".
                    HStack(spacing: 3) {
                        Circle().fill(successColor(colorScheme)).frame(width: 4.5, height: 4.5)
                        Text("running")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(successColor(colorScheme))
                            .lineLimit(1)
                    }
                } else if usage.isStale, Date().timeIntervalSince(usage.fetchedAt) >= 60 {
                    Label(Countdown.ago(usage.fetchedAt), systemImage: "clock")
                        .labelStyle(.titleAndIcon)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(supportingText(colorScheme))
                        .help("Last numbers MeowBar got — it keeps retrying")
                        .accessibilityLabel("Stale data from \(Countdown.ago(usage.fetchedAt))")
                }
                // Hidden while running — the running chip takes its slot, and
                // the burn is in the dropdown anyway; keeps the plan pill uncut.
                if !running, let today = UsageHistory.dailyBurn(store?.history[usage.name] ?? [], days: 1).last,
                   today >= 0.5 {
                    Text("+\(Int(today.rounded())) today")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(supportingText(colorScheme))
                        .help("Points of the limit burned today")
                }
                Spacer()
                if usage.note != nil || usage.noteAccent != nil {
                    HStack(spacing: 3) {
                        if let note = usage.note {
                            Text(note).foregroundStyle(.primary)
                        }
                        if let accent = usage.noteAccent {
                            Text(accent).foregroundStyle(successColor(colorScheme))
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.thinMaterial, in: .capsule)
                    .overlay {
                        Capsule().strokeBorder(brandColor.opacity(0.46), lineWidth: 0.75)
                    }
                }
            }

            // Devin has no metered windows — give the row something to say:
            // when the last agent turn happened, read from its session log.
            if usage.name == "Devin", !usage.hasData, !running,
               let at = store?.devinLastActive {
                Text("Last active \(Countdown.ago(at))")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(supportingText(colorScheme))
            }

            if expanded.wrappedValue && canExpand {
                // Today's work: "3 tasks · 1h24m · last burned 4%".
                if let line = taskLine {
                    Text(line)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(supportingText(colorScheme))
                        .lineLimit(1)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
                if usage.hasData {
                    HistoryStrip(samples: store?.history[usage.name] ?? [], tint: brandColor)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }

            if let err = usage.error {
                if let action = usage.action {
                    // Red only when there's something to fix.
                    Text(err)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action.title) {
                        UsageService.perform(action)
                        store?.refresh(userInitiated: true)
                    }
                    .controlSize(.small)
                } else {
                    // Transient states (rate limits, retries) read as
                    // information: a one-line ⓘ notice while collapsed, the
                    // full note on expand — or always, when it's all the card has.
                    Label(err, systemImage: "info.circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(supportingText(colorScheme))
                        .lineLimit(canExpand && !expanded.wrappedValue ? 1 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(err)
                }
            }

            if let estimate = usage.estimatedSessionReset, estimate > Date() {
                Label("clock started · estimated reset in \(Countdown.compact(to: estimate))",
                      systemImage: "clock")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(supportingText(colorScheme))
                    .help("MeowBar's one-word Claude prompt started a new 5-hour window. Exact usage appears after Claude Code pushes fresh quota data.")
            }

            let unlimited = usage.noteAccent == "unlimited" && !usage.hasData
            if !unlimited && (usage.hasData || usage.error == nil) {
                let detailed = expanded.wrappedValue && canExpand
                let sessionLabel = usage.name == "Devin" ? "Daily · 24h" : "Session · 5h"
                // A maxed window decides when you can work again. While it
                // holds, the provider's other windows are beside the point:
                // they shrink to one muted line rather than show a big
                // "86% left" you can't actually use.
                let wall = blockingWindow
                WindowRow(provider: usage.name, title: sessionLabel, w: usage.session,
                          clockStarting: usage.name == "Claude" && store?.clockStarting == true,
                          animating: store?.popoverShown == true, detailed: detailed,
                          sidelined: wall != nil && usage.session != wall)
                WindowRow(provider: usage.name, title: "Weekly · 7d", w: usage.weekly,
                          animating: store?.popoverShown == true, detailed: detailed,
                          sidelined: wall != nil && usage.weekly != wall)
                ForEach(usage.extras ?? [], id: \.label) { e in
                    WindowRow(provider: usage.name,
                              title: e.label + extraSpanSuffix(e.window),
                              w: e.window,
                              animating: store?.popoverShown == true, detailed: detailed,
                              sidelined: wall != nil && e.window != wall)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(hovering ? (colorScheme == .dark ? 0.06 : 0.04) : 0),
                    in: .rect(cornerRadius: 10))
        .contextMenu {
            if let action = openAction {
                Button(openTitle) { UsageService.perform(action) }
                Divider()
            }
            Button("Copy usage") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(usage.shareLine(), forType: .string)
            }
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 5)
        .onAppear { if store?.popoverShown ?? true { replayEntrance() } else { appeared = true } }
        .onChange(of: store?.popoverShown ?? false) { _, shown in
            if shown { replayEntrance() } else { appeared = false }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }

    // Brief rise-and-fade when the popover opens; each block waits a touch
    // longer than the one before it (stagger via `delay`).
    private func replayEntrance() {
        guard !reduceMotion else {
            appeared = true
            return
        }
        appeared = false
        withAnimation(.easeOut(duration: 0.26).delay(delay)) { appeared = true }
    }
}

// Last 7 days as a strip of day bars (today solid) plus the busiest hours
// and how today compares to yesterday.
struct HistoryStrip: View {
    let samples: [UsageSample]
    var tint: Color
    @Environment(\.colorScheme) private var colorScheme

    private var unit: String { samples.contains { $0.weekly != nil } ? "weekly" : "session" }

    // "↑3% today · busiest 3–6 PM" — right-aligned beside the 7 bars, so it
    // can't afford "last 7 days" (the bars say it) or it ellipsizes.
    private func metaLine(_ days: [Double]) -> String {
        var parts: [String] = []
        if days.count >= 2 {
            let delta = (days.last ?? 0) - days[days.count - 2]
            if abs(delta) >= 3 {
                parts.append("\(delta > 0 ? "↑" : "↓")\(Int(abs(delta).rounded()))% today")
            }
        }
        if let b = UsageHistory.busiestBlock(samples) {
            parts.append("busiest \(UsageHistory.blockLabel(startHour: b))")
        }
        return parts.joined(separator: " · ")
    }

    private func dayLabel(_ i: Int, of count: Int) -> String {
        let ago = count - 1 - i
        if ago == 0 { return "Today" }
        if ago == 1 { return "Yesterday" }
        let day = Calendar.current.date(byAdding: .day, value: -ago, to: Date()) ?? Date()
        return day.formatted(.dateTime.weekday(.wide))
    }

    var body: some View {
        let days = UsageHistory.dailyBurn(samples)
        let peak = days.max() ?? 0
        if peak <= 0 {
            Text("Collecting history — check back tomorrow")
                .font(.caption2.weight(.medium))
                .foregroundStyle(supportingText(colorScheme))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom, spacing: 10) {
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(Array(days.enumerated()), id: \.offset) { i, v in
                            Capsule()
                                .fill(tint.opacity(i == days.count - 1 ? 1 : 0.5))
                                .frame(width: 7, height: max(2, 22 * v / peak))
                                .help("\(dayLabel(i, of: days.count)) · \(Int(v.rounded()))% of the \(unit) limit")
                        }
                    }
                    .frame(height: 22, alignment: .bottom)
                    Spacer()
                    Text(metaLine(days))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(supportingText(colorScheme))
                        .lineLimit(1)
                        .help("Points of the \(unit) limit burned per day")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Last 7 days: " + days.enumerated()
                    .map { "\(dayLabel($0.offset, of: days.count)) \(Int($0.element.rounded())) percent" }
                    .joined(separator: ", "))

                // Hour-by-hour burn over the last day — when the spend
                // happened, not just how much.
                let hours = UsageHistory.hourlyBurn(samples)
                if hours.contains(where: { $0 > 0 }) {
                    Sparkline(values: hours, tint: tint)
                        .frame(height: 16)
                        .help("Burn per hour over the last 24 hours")
                }
            }
        }
    }
}

// A thin line chart — used for the last-24h burn inside expanded history.
// Hover scrubs: a dot rides the line with a "3h ago · +8" readout.
private struct Sparkline: View {
    let values: [Double]
    var tint: Color
    @State private var hover: Int?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let peak = max(values.max() ?? 0, 0.001)
            let stepX = w / max(1, CGFloat(values.count - 1))
            let pts = values.enumerated().map { i, v in
                CGPoint(x: CGFloat(i) * stepX,
                        y: h - 1.5 - (h - 3) * CGFloat(v / peak))
            }
            ZStack {
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: CGPoint(x: first.x, y: h - 1))
                    for pt in pts { p.addLine(to: pt) }
                    p.addLine(to: CGPoint(x: pts.last?.x ?? first.x, y: h - 1))
                    p.closeSubpath()
                }
                .fill(tint.opacity(0.18))
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    for pt in pts.dropFirst() { p.addLine(to: pt) }
                }
                .stroke(tint.opacity(0.9), lineWidth: 1.2)
                if let i = hover, pts.indices.contains(i) {
                    Circle().fill(tint).frame(width: 5, height: 5)
                        .position(pts[i])
                    let ago = values.count - 1 - i
                    Text("\(ago == 0 ? "now" : "\(ago)h ago") · +\(Int(values[i].rounded()))")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(tint)
                        .position(x: min(max(pts[i].x, 32), w - 32), y: 4)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    hover = min(values.count - 1,
                                max(0, Int((p.x / w) * CGFloat(values.count))))
                case .ended:
                    hover = nil
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hourly burn over the last 24 hours. Peak hour burned \(Int((values.max() ?? 0).rounded())) percent.")
        }
    }
}

struct WindowRow: View {
    var provider: String = ""
    let title: String
    let w: UsageWindow?
    var clockStarting = false
    var animating = true
    // Expanded cards add the pace verdict even when it's calm; the quiet
    // default only speaks up when pace is a warning.
    var detailed = false
    // Another window of the same provider is maxed. This one can't be used
    // until that resets, so it collapses to a single muted line.
    var sidelined = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var spokenTitle: String { title.replacingOccurrences(of: " · ", with: ", ") }

    var body: some View {
        if let w, w.isUnknown() {
            // A reset instant in the past is not evidence of a fresh 0% window.
            // Say the value is unknown instead of letting stale percentages or
            // a perpetual "resetting now" masquerade as live quota data.
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .lastTextBaseline) {
                    Text(title).font(.caption.weight(.medium)).foregroundStyle(supportingText(colorScheme))
                    Spacer()
                    Text("unknown")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(supportingText(colorScheme))
                }
                Text("reset passed · waiting for fresh numbers")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(supportingText(colorScheme))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(provider) \(spokenTitle): quota unknown, waiting for fresh data")
        } else if let w, sidelined {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(supportingText(colorScheme))
                Spacer()
                Text("\(Int(max(0, 100 - w.usedPercent)))% left · on hold")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(supportingText(colorScheme))
                    .monospacedDigit()
            }
            .help("Another limit is maxed, so this one can't be used until that resets")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(provider) \(spokenTitle): \(Int(max(0, 100 - w.usedPercent))) percent left, on hold until the maxed limit resets")
        } else if let w {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .lastTextBaseline) {
                    Text(title).font(.caption.weight(.medium)).foregroundStyle(supportingText(colorScheme))
                    Spacer()
                    trailing
                }
                // Custom capsule bar — ProgressView.tint is neutralized inside
                // the glass popover on macOS 26 and renders gray regardless.
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.10))
                        Capsule().fill(barColor)
                            .frame(width: max(0, geo.size.width * min(w.usedPercent, 100) / 100))
                            .animation(animating && !reduceMotion ? .spring(duration: 0.5, bounce: 0.15) : nil,
                                       value: w.usedPercent)
                        // Even-pace marker: where usage would sit if burned
                        // evenly. Fill past it = ahead of pace.
                        if w.usedPercent < 100, let f = w.elapsedFraction(), f > 0.02, f < 0.98 {
                            Capsule().fill(Color.primary.opacity(0.55))
                                .frame(width: 2, height: 10)
                                .offset(x: geo.size.width * f - 1)
                        }
                    }
                }
                .frame(height: 6)
                .help(paceHelp)
                if !bottomText.isEmpty || !verdict.isEmpty {
                    HStack {
                        Text(bottomText).font(.caption2.weight(.medium))
                            .foregroundStyle(w.usedPercent >= 100 ? Color.primary : supportingText(colorScheme))
                            .lineLimit(1)
                            .help(resetHelp)
                        Spacer()
                        Text(verdict).font(.caption2.weight(.medium)).foregroundStyle(verdictColor)
                            .lineLimit(1)
                            .help("A guess from your pace so far in this window — it changes as you work")
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(w.usedPercent >= 100
                ? "\(provider) \(spokenTitle): blocked. \(bottomText)."
                : "\(provider) \(spokenTitle): \(Int(max(0, 100 - w.usedPercent))) percent left. \(bottomText). \(w.paceVerdict())")
        } else {
            HStack {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(supportingText(colorScheme))
                Spacer()
                Text("—").font(.caption).foregroundStyle(supportingText(colorScheme))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(provider) \(spokenTitle): no quota window reported")
        }
    }

    // The glance-number: how much is LEFT. A maxed window has nothing left
    // to count, so it says so in words; the reset moves to the line below.
    @ViewBuilder
    private var trailing: some View {
        if let w, w.usedPercent >= 100 {
            Text("Blocked")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.red)
        } else if let w {
            (Text("\(Int(max(0, 100 - w.usedPercent)))%")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(numberColor)
                + Text(" left")
                .font(.caption2.weight(.medium))
                .foregroundStyle(supportingText(colorScheme)))
            .monospacedDigit()
            .contentTransition(.numericText())
            .animation(animating && !reduceMotion ? .easeOut(duration: 0.35) : nil,
                       value: w.usedPercent)
        }
    }

    // One line of context: when it resets — or, when maxed, when you're back.
    private var bottomText: String {
        guard let w else { return "" }
        if w.usedPercent >= 100 {
            guard let reset = w.resetsAt, reset > Date() else { return "resetting now" }
            return "back \(Countdown.long(to: reset))"
        }
        return resetText
    }

    // Collapsed rows keep pace judgments quiet until they're warnings —
    // "may run out in ~1h" is too useful to hide behind the chevron.
    private var verdict: String {
        guard let w, w.usedPercent < 100 else { return "" }
        if detailed { return w.paceVerdict() }
        return [.warn, .bad].contains(w.paceSeverity()) ? w.paceVerdict() : ""
    }

    // Calm by default: neutral under 75% used, amber from 75%, red from 90%.
    // Brand colour stays on the provider icon, so colour here only ever
    // means "how close to the wall".
    private var barColor: Color {
        guard let w else { return neutralFill }
        return w.usedPercent >= 90 ? .red : w.usedPercent >= 75 ? .orange : neutralFill
    }

    private var numberColor: Color {
        guard let w, w.usedPercent >= 75 else { return .primary }
        return barColor
    }

    private var neutralFill: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.62 : 0.50)
    }

    // A pace forecast is a heads-up, not an alarm: amber, until the window
    // itself is in the red zone.
    private var verdictColor: Color {
        switch w?.paceSeverity() ?? .none {
        case .none, .good, .ok: return supportingText(colorScheme)
        case .warn: return .orange
        case .bad: return (w?.usedPercent ?? 0) >= 90 ? .red : .orange
        }
    }

    private var resetText: String {
        // Claude's 5h window only opens on the first message — while idle the
        // API reports 0% with resets_at: null, so there's no clock to count.
        guard let reset = w?.resetsAt else {
            if clockStarting { return "starting the clock…" }
            return (w?.usedPercent ?? 0) == 0 ? "starts on first message" : ""
        }
        if reset <= Date() { return "resetting now" }
        return "resets \(Countdown.long(to: reset))"
    }

    // Exact reset time on hover: "Resets at 1:12 PM" / "Resets Tue at 1:12 PM".
    private var resetHelp: String {
        guard let reset = w?.resetsAt, reset > Date() else { return "" }
        let time = reset.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(reset) { return "Resets at \(time)" }
        return "Resets \(reset.formatted(.dateTime.weekday(.abbreviated))) at \(time)"
    }

    private var paceHelp: String {
        guard let w, let f = w.elapsedFraction() else { return "" }
        return "At an even pace you'd be at \(Int(f * 100))% by now — you're at \(Int(w.usedPercent))%"
    }
}

// The mascot: naps when nothing's running, bounces while an agent works,
// trembles near a limit, celebrates a fresh reset. Animates only while on
// screen: the popover's view outlives the popover, and a running animation
// kept the app at 10–20% CPU around the clock. When `animating` drops, the
// effects are removed from the view tree, not just paused. Still under
// Reduce Motion.
struct CatView: View {
    enum Mood { case napping, working, startled, celebrating }
    let mood: Mood
    var size: CGFloat = 13
    var animating = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var blinking = false

    private var live: Bool { animating && !reduceMotion }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            catWithBlink
            badge
        }
        .frame(width: size * 2.2, height: size * 1.5, alignment: .bottomLeading)
        .help(caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
    }

    @ViewBuilder
    private var cat: some View {
        let image = Image(nsImage: CatGlyph.image(size: 32))
            .renderingMode(.template)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size * 1.15, height: size * 1.05)
            .foregroundStyle(color)
        if !live {
            image
        } else {
            switch mood {
            case .napping:
                image.phaseAnimator([0.96, 1.05]) { v, p in
                    v.scaleEffect(p, anchor: .bottom)
                }
            case .working, .celebrating:
                image.phaseAnimator([0.0, -0.22, 0.0]) { v, p in
                    v.offset(y: p * size)
                }
            case .startled:
                image.phaseAnimator([0.0, -4.0, 5.0, -3.0, 0.0]) { v, p in
                    v.rotationEffect(.degrees(p))
                }
            }
        }
    }

    @ViewBuilder
    private var catWithBlink: some View {
        cat
            .scaleEffect(y: blinking ? 0.12 : 1, anchor: .center)
            .task(id: live) {
                guard live else {
                    blinking = false
                    return
                }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3.8))
                    guard !Task.isCancelled else { return }
                    await blink()
                }
            }
    }

    @MainActor
    private func blink() async {
        guard live else { return }
        withAnimation(.easeIn(duration: 0.07)) { blinking = true }
        try? await Task.sleep(for: .milliseconds(90))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.12)) { blinking = false }
    }

    private var caption: String {
        switch mood {
        case .napping: return "Napping — nothing running"
        case .working: return "Working — an agent is running"
        case .startled: return "Startled — a limit is close"
        case .celebrating: return "A limit just reset"
        }
    }

    private var color: Color {
        switch mood {
        case .napping: return supportingText(colorScheme)
        case .working, .celebrating: return successColor(colorScheme)
        case .startled: return .orange
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch mood {
        case .napping:
            if live {
                DriftingZ(size: size, color: supportingText(colorScheme))
            } else {
                Text("z")
                    .font(.system(size: size * 0.55, weight: .bold, design: .rounded))
                    .foregroundStyle(supportingText(colorScheme))
                    .offset(x: size * 1.4, y: -size * 0.6)
            }
        case .startled:
            Text("!")
                .font(.system(size: size * 0.7, weight: .heavy, design: .rounded))
                .foregroundStyle(.orange)
                .offset(x: size * 1.5, y: -size * 0.55)
        case .celebrating:
            Image(systemName: "sparkle")
                .font(.system(size: size * 0.6, weight: .bold))
                .foregroundStyle(successColor(colorScheme))
                .offset(x: size * 1.45, y: -size * 0.55)
        case .working:
            EmptyView()
        }
    }
}

// A "z" drifting up and fading, on repeat. Its own view so the repeating
// animation dies with it when the cat stops animating.
private struct DriftingZ: View {
    let size: CGFloat
    let color: Color
    @State private var drifting = false

    var body: some View {
        Text("z")
            .font(.system(size: size * 0.55, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .opacity(drifting ? 0 : 0.9)
            .offset(x: size * (drifting ? 1.7 : 1.4), y: -size * (drifting ? 1.1 : 0.6))
            .onAppear {
                withAnimation(.easeOut(duration: 2.6).repeatForever(autoreverses: false)) { drifting = true }
            }
    }
}
