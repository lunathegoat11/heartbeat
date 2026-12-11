import ServiceManagement
import SwiftUI
import HeartbeatKit

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            AlertSettings().tabItem { Label("Alerts", systemImage: "bell") }
            HistorySettings().tabItem { Label("History", systemImage: "clock") }
        }
        .frame(width: 480)
    }
}

private struct GeneralSettings: View {
    @AppStorage("menuBarLayout") private var layout = MenuBarLayout.compact.rawValue
    @AppStorage("menuBarStyle") private var style = MenuBarStyle.both.rawValue
    @AppStorage(MenuBarMetric.cpu.visibilityKey) private var showCPU = true
    @AppStorage(MenuBarMetric.memory.visibilityKey) private var showMemory = true
    @AppStorage("theme") private var theme = Theme.classic.rawValue
    @AppStorage("networkUnits") private var networkUnits = "bytes"
    @AppStorage("cpuScale") private var cpuScale = "core"
    @AppStorage("temperatureUnit") private var temperatureUnit = "celsius"
    @AppStorage("hiddenSections") private var hiddenSections = ""
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Menu bar") {
                Picker("Layout", selection: $layout) {
                    ForEach(MenuBarLayout.allCases) { Text($0.label).tag($0.rawValue) }
                }
                if layout == MenuBarLayout.separate.rawValue {
                    Picker("Show", selection: $style) {
                        ForEach(MenuBarStyle.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Toggle("CPU", isOn: $showCPU)
                    Toggle("Memory", isOn: $showMemory)
                }
                Text("Turns red when CPU is above 90% or macOS reports memory pressure. ⌘-drag to move it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Look") {
                Picker("Theme", selection: $theme) {
                    ForEach(Theme.allCases) { theme in
                        HStack {
                            Circle().fill(theme.accent).frame(width: 10, height: 10)
                            Text(theme.name)
                        }
                        .tag(theme.rawValue)
                    }
                }
                Picker("App CPU", selection: $cpuScale) {
                    Text("100% = one core").tag("core")
                    Text("100% = whole Mac").tag("mac")
                }
                Picker("Temperature", selection: $temperatureUnit) {
                    Text("Celsius").tag("celsius")
                    Text("Fahrenheit").tag("fahrenheit")
                }
                Picker("Network speed", selection: $networkUnits) {
                    Text("Bytes (MB/s)").tag("bytes")
                    Text("Bits (Mbit/s)").tag("bits")
                }
            }
            Section("Window sections") {
                ForEach(MainView.Section.allCases.filter { $0 != .apps }) { section in
                    Toggle(section.rawValue, isOn: Binding(
                        get: { !hidden.contains(section.rawValue) },
                        set: { show in
                            var set = hidden
                            if show { set.remove(section.rawValue) } else { set.insert(section.rawValue) }
                            hiddenSections = set.sorted().joined(separator: ",")
                        }))
                }
            }
            Section {
                Toggle("Open Heartbeat when you log in", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = "macOS refused: \(error.localizedDescription). Add Heartbeat in System Settings › General › Login Items instead."
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
                Text("Heartbeat reads everything on this Mac and sends nothing anywhere. No account, no analytics.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 560)
    }

    private var hidden: Set<String> { Set(hiddenSections.split(separator: ",").map(String.init)) }
}

private struct AlertSettings: View {
    @AppStorage("alertsEnabled") private var enabled = true
    @AppStorage("alertCPU") private var cpu = true
    @AppStorage("alertCPUThreshold") private var cpuThreshold = 90.0
    @AppStorage("alertCPUMinutes") private var cpuMinutes = 2.0
    @AppStorage("alertMemory") private var memory = true
    @AppStorage("alertMemoryGrowthGB") private var memoryGrowth = 1.5
    @AppStorage("alertDisk") private var disk = true
    @AppStorage("alertNetwork") private var network = true

    var body: some View {
        Form {
            Section {
                Toggle("Notify me when an app keeps working hard", isOn: $enabled)
                Text("Each notification has a Quit button, which still asks before quitting. Heartbeat won't repeat an alert about the same app for an hour.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("When") {
                Toggle("An app keeps the CPU busy", isOn: $cpu)
                if cpu {
                    Stepper("Above \(Int(cpuThreshold))% of a core", value: $cpuThreshold, in: 50...400, step: 10)
                    Stepper("For \(Int(cpuMinutes)) minute\(cpuMinutes == 1 ? "" : "s")", value: $cpuMinutes, in: 1...30)
                }
                Toggle("An app's memory keeps growing", isOn: $memory)
                if memory {
                    Stepper(String(format: "By %.1f GB in 10 minutes", memoryGrowth), value: $memoryGrowth, in: 0.5...8, step: 0.5)
                }
                Toggle("An app uses the disk heavily for a minute", isOn: $disk)
                Toggle("An app uses a lot of network for a minute (while the window is open)", isOn: $network)
            }
            .disabled(!enabled)
        }
        .formStyle(.grouped)
        .frame(height: 400)
    }
}

private struct HistorySettings: View {
    @Environment(MonitorStore.self) private var store
    @AppStorage("historyRetentionDays") private var retention = 30
    @State private var size: UInt64 = 0
    @State private var confirmErase = false

    var body: some View {
        Form {
            Section {
                Picker("Keep history for", selection: $retention) {
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("6 months").tag(182)
                    Text("1 year").tag(365)
                }
                LabeledContent("Stored in", value: "one file, \(Format.bytes(size))")
                Text("Heartbeat saves one averaged reading a minute for the Mac and its busiest apps, on this Mac only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Erase All History…", role: .destructive) { confirmErase = true }
                    .confirmationDialog("Erase all of Heartbeat's history?", isPresented: $confirmErase) {
                        Button("Erase History", role: .destructive) {
                            store.history?.eraseAll()
                            size = store.history?.fileSize ?? 0
                        }
                    } message: {
                        Text("This deletes every saved reading. It can't be undone.")
                    }
            }
        }
        .formStyle(.grouped)
        .frame(height: 300)
        .onAppear { size = store.history?.fileSize ?? 0 }
        .onChange(of: retention) { _, _ in
            store.history?.retentionDays = retention
            store.history?.prune()
        }
    }
}
