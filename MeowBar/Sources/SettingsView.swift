import SwiftUI
import ServiceManagement

// Every change posts this so AppDelegate can reconfigure live.
extension Notification.Name {
    static let meowbarSettingsChanged = Notification.Name("meowbar.settingsChanged")
}

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("meowbar.position") var position = "right"     // right | middle
    @AppStorage("meowbar.displayMode") var displayMode = "percent" // percent | maxed | countdown | eta
    @AppStorage("meowbar.alwaysFresh") var alwaysFresh = false
    @AppStorage("meowbar.alert75") var alert75 = true
    @AppStorage("meowbar.alert90") var alert90 = true
    @AppStorage("meowbar.alert95") var alert95 = true
    @AppStorage("meowbar.alertReset") var alertReset = true
    @AppStorage("meowbar.alertPreReset") var alertPreReset = true
    @AppStorage("meowbar.alertSpike") var alertSpike = true
    @AppStorage("meowbar.meowSound") var meowSound = false
    @AppStorage("meowbar.purrSound") var purrSound = false
    @AppStorage("meowbar.sadSound") var sadSound = false
    @AppStorage("meowbar.compact") var compact = false
    @AppStorage("meowbar.showClaude") var showClaude = true
    @AppStorage("meowbar.showCodex") var showCodex = true
    @AppStorage("meowbar.showDevin") var showDevin = false
    @AppStorage("meowbar.nudgeOnlyActive") var nudgeOnlyActive = false
    @AppStorage("meowbar.launchAtLogin") var launchAtLogin = false
    @AppStorage("meowbar.autoClock") var autoClock = false
    @AppStorage("meowbar.hotkey") var hotkey = HotKey.defaultID
    @State private var bridgeError: String? = nil
    @State private var bridgeInstalled = false
    @State private var checkingUpdate = false

    var body: some View {
        VStack(spacing: 0) {
            settingsHeader
                .zIndex(1)
            Divider()
            // Form owns the scrolling. Nesting it in another ScrollView makes
            // AppKit restore an arbitrary inner offset when the window opens.
            Form {
            Section {
                Picker("Position", selection: $position) {
                    Text("Right — with the other icons").tag("right")
                    Text("Middle — like the notch").tag("middle")
                }
                Picker("Show", selection: $displayMode) {
                    Text("% left").tag("percent")
                    Text("% left — reset countdown when maxed").tag("maxed")
                    Text("Time until reset").tag("countdown")
                    Text("Time until empty").tag("eta")
                }
                if displayMode == "eta" {
                    Text("Shows how long until the limit runs out at your current pace — ~2h means you'd hit it in about 2 hours. When you're not on pace to run out, it falls back to the reset countdown.")
                        .font(.caption).foregroundStyle(.secondary)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                Toggle(isOn: $compact) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Compact — just the cat")
                        Text("A single glass cat mark that blends into the menu bar — no text, no tint. Click it for the full readout.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle("Show Claude in the menu bar", isOn: $showClaude)
                Toggle("Show Codex in the menu bar", isOn: $showCodex)
                Toggle("Show Devin in the menu bar", isOn: $showDevin)
            } header: {
                sectionHeader("Menu bar", systemImage: "menubar.rectangle")
            }

            Section {
                Toggle("Nudge at 75% used", isOn: $alert75)
                Toggle("Nudge at 90% used", isOn: $alert90)
                Toggle("Nudge at 95% used", isOn: $alert95)
                Toggle("When a limit resets", isOn: $alertReset)
                Toggle("15m before a limit resets", isOn: $alertPreReset)
                Toggle(isOn: $alertSpike) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nudge on a burn spike")
                        Text("More than 15% of the weekly budget gone in 30 minutes — a runaway task eats a limit quietly.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $nudgeOnlyActive) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Only nudge while an agent is working")
                        Text("Limit warnings wait until Claude, Codex or Devin is actually running — a quiet Mac means a quiet menu bar.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle("Meow when a limit resets", isOn: $meowSound)
                Toggle("Meow when a task finishes", isOn: $purrSound)
                Toggle("Sad meow when a limit maxes", isOn: $sadSound)
            } header: {
                sectionHeader("Alerts", systemImage: "bell.badge")
            }

            Section {
                Toggle(isOn: $alwaysFresh) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Always fresh")
                        Text("Claude Code reports its limits to MeowBar through its status line — no polling, no rate-limit delays. Enabling this updates Claude Code's statusLine setting; disabling restores your original status line.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if alwaysFresh {
                    Text(bridgeInstalled
                         ? "Tracking on — numbers arrive after your next Claude Code message."
                         : (bridgeError ?? "Installing…"))
                        .font(.caption).foregroundStyle(.secondary)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                Toggle(isOn: $autoClock) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Start the 5h clock automatically")
                        Text("When the session is idle and you're at your Mac, MeowBar sends a one-word Haiku prompt so the window starts sooner. Uses a little Claude quota; requires one prior quota report.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                sectionHeader("Claude", systemImage: "bolt.horizontal.circle")
            }

            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                Picker("Open MeowBar with", selection: $hotkey) {
                    Text("Off").tag("off")
                    ForEach(HotKey.choices, id: \.id) { Text($0.combo.label).tag($0.id) }
                }
            } header: {
                sectionHeader("App", systemImage: "slider.horizontal.3")
            }

            Section {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(UpdateCheck.currentVersion)
                        .foregroundStyle(.secondary)
                }
                if let update = store.update, UpdateCheck.downloadURL(update) != nil {
                    HStack {
                        Text("MeowBar \(update.version) is available")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(store.updateDownloading ? "Downloading…" : "Download…") {
                            store.downloadUpdate()
                        }
                        .disabled(store.updateDownloading)
                    }
                } else if UpdateCheck.feedURL != nil {
                    HStack {
                        Button(checkingUpdate ? "Checking…" : "Check for Updates…") {
                            checkingUpdate = true
                            NotificationCenter.default.post(name: .init("meowbar.checkUpdates"), object: nil)
                            // The feed allows 15s; if nothing new was found
                            // by then, stop spinning and say so.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 16) {
                                checkingUpdate = false
                            }
                        }
                        .disabled(checkingUpdate)
                        if checkingUpdate {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Checks daily, automatically")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                sectionHeader("About", systemImage: "info.circle")
            }
            }
            .formStyle(.grouped)
            .padding(.horizontal, 6)
            .padding(.bottom, 10)
            .scrollContentBackground(.hidden)
            .clipped()
        }
        .background(.background)
        .frame(width: 440, height: 650)
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: displayMode)
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: alwaysFresh)
        .onAppear {
            bridgeInstalled = StatuslineBridge.isInstalled
            alwaysFresh = bridgeInstalled // reflect real state, even if enabled elsewhere
            syncLoginItem()
        }
        .onChange(of: position) { changed() }
        .onChange(of: displayMode) { changed() }
        .onChange(of: alert75) { changed() }
        .onChange(of: alert90) { changed() }
        .onChange(of: alert95) { changed() }
        .onChange(of: alertReset) { changed() }
        .onChange(of: alertPreReset) { changed() }
        .onChange(of: alertSpike) { changed() }
        .onChange(of: meowSound) { changed() }
        .onChange(of: purrSound) { changed() }
        .onChange(of: sadSound) { changed() }
        .onChange(of: compact) { changed() }
        .onChange(of: showClaude) { changed() }
        .onChange(of: showCodex) { changed() }
        .onChange(of: showDevin) { changed() }
        .onChange(of: nudgeOnlyActive) { changed() }
        .onChange(of: autoClock) { changed() }
        .onChange(of: hotkey) { changed() }
        .onChange(of: launchAtLogin) { applyLoginItem() }
        .onChange(of: alwaysFresh) { _, on in
            do {
                if on { try StatuslineBridge.install() } else { try StatuslineBridge.uninstall() }
                bridgeInstalled = StatuslineBridge.isInstalled
                bridgeError = nil
            } catch {
                bridgeError = error.localizedDescription
                bridgeInstalled = StatuslineBridge.isInstalled
                alwaysFresh = bridgeInstalled
            }
            changed()
        }
    }

    private var settingsHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.13))
                CatView(mood: .napping, size: 17, animating: false)
                    .offset(x: 4)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text("MeowBar Settings")
                    .font(.title3.weight(.semibold))
                Text("Make the menu bar useful without making it noisy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("v\(UpdateCheck.currentVersion)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary, in: .capsule)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func sectionHeader(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
    }

    private func changed() {
        NotificationCenter.default.post(name: .meowbarSettingsChanged, object: nil)
    }

    private func syncLoginItem() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func applyLoginItem() {
        do {
            if launchAtLogin { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
        changed()
    }
}
