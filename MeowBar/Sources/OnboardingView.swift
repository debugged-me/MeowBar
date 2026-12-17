import SwiftUI

// First launch: explain local credential use before it happens, and offer
// the three things worth deciding up front. Each choice stays in Settings.
struct OnboardingView: View {
    struct Choices {
        var alwaysFresh: Bool
        var autoClock: Bool
        var launchAtLogin: Bool
    }

    private struct ProviderInstallations {
        var claude = false
        var codex = false
        var devin = false

        static func scan() -> ProviderInstallations {
            ProviderInstallations(claude: cliPath("claude") != nil,
                                  codex: cliPath("codex") != nil,
                                  devin: cliPath("devin") != nil)
        }

        var anyInstalled: Bool { claude || codex || devin }
    }

    var onDone: (Choices) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var alwaysFresh = false
    @State private var autoClock = false
    @State private var launchAtLogin = true
    @State private var detected = ProviderInstallations()
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    HStack(spacing: 8) {
                        MenuBarMock()
                        Text("Lives quietly in your menu bar")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tertiary)
                    }
                    privacyNotice
                    detectionSection
                    choicesSection
                    Text("Optional cat sounds — a meow on reset, a meow on task done, a sad mewl when a limit maxes — live in Settings → Alerts. Off until you want them.")
                        .font(.caption).foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            HStack {
                Button("Skip for now") {
                    onDone(Choices(alwaysFresh: false, autoClock: false, launchAtLogin: false))
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Get started") {
                    onDone(Choices(alwaysFresh: alwaysFresh, autoClock: autoClock,
                                   launchAtLogin: launchAtLogin))
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(width: 440, height: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 8)
        .onAppear {
            detected = ProviderInstallations.scan()
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.easeOut(duration: 0.35)) { appeared = true }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.14))
                CatView(mood: .napping, size: 25, animating: false)
                    .offset(x: 6)
            }
            .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text("Welcome to MeowBar")
                    .font(.title2.weight(.bold))
                Text("Your AI limits, one glance away.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.13),
                                              Color.accentColor.opacity(0.035)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 0.7)
        }
    }

    private var privacyNotice: some View {
        Label {
            Text("MeowBar uses the sign-in already stored by each provider's own CLI. It never asks for your password and never uploads credentials. To tell when an agent is working, it checks local process/activity markers and small tails of provider transcripts; their contents stay on this Mac and are not saved. Claude numbers arrive only if you enable the status-line bridge below. The scan on this screen checks only whether the CLIs are installed — it does not read credential files.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "key.fill")
                .foregroundStyle(Color.accentColor)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        }
    }

    private var detectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Detected on this Mac")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Scan again") { detected = ProviderInstallations.scan() }
                    .controlSize(.small)
                    .help("Check again after installing a provider CLI")
            }
            detectionRow("Claude Code", installed: detected.claude)
            detectionRow("Codex CLI", installed: detected.codex)
            detectionRow("Devin CLI", installed: detected.devin)
            Text(detected.anyInstalled
                 ? "Sign-in and quota checks happen after setup, through each provider's own interface."
                 : "No provider CLI was found yet. You can skip setup, install one later and reopen Settings.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func detectionRow(_ title: String, installed: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: installed ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(installed ? Color.green : Color.secondary)
                .font(.caption.weight(.semibold))
            Text(title)
                .font(.caption.weight(.medium))
            Spacer()
            Text(installed ? "installed" : "not found")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(installed ? "installed" : "not found")")
    }

    private var choicesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recommended setup")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            option($alwaysFresh, icon: "bolt.horizontal.fill", "Always-fresh Claude numbers",
                   "Claude Code reports its limits through its status line. This updates Claude Code's statusLine setting; your current status line keeps working and is restored if you turn it off.")
            option($autoClock, icon: "clock.arrow.circlepath", "Start Claude's 5h clock automatically",
                   "When the session is idle and you're at your Mac, MeowBar sends a one-word Haiku prompt so the window starts sooner. Uses a little Claude quota; requires one prior quota report.")
            option($launchAtLogin, icon: "power", "Launch at login", nil)
        }
    }

    private func option(_ isOn: Binding<Bool>, icon: String, _ title: String, _ detail: String?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .background(Color.accentColor.opacity(0.10), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(title)
        }
        .padding(11)
        .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        }
    }
}

// A tiny picture of the thing you're installing: the menu-bar capsule with
// the cat and both meters, rendered with the real glyphs.
private struct MenuBarMock: View {
    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: CatGlyph.image(size: 18))
                .renderingMode(.template)
                .resizable().aspectRatio(contentMode: .fit)
                .frame(width: 12, height: 11)
                .foregroundStyle(.primary)
            entry("claude", "82%")
            entry("codex", "45%")
        }
        .padding(.horizontal, 11).padding(.vertical, 5)
        .background(.regularMaterial, in: .capsule)
        .overlay {
            Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Menu bar preview with Claude and Codex percentages")
    }

    private func entry(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            if let img = Bundle.main.image(forResource: icon) {
                Image(nsImage: img)
                    .renderingMode(.template)
                    .resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 11, height: 11)
                    .foregroundStyle(.secondary)
            }
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}
