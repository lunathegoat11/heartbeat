import AppKit
import SwiftUI
import UniformTypeIdentifiers
import HeartbeatKit

/// Sound, microphones and Bluetooth batteries.
struct DevicesView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme
    @State private var audio: [AudioUser] = []
    @State private var batteries: [DeviceBattery] = []
    @State private var batteriesLoaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Card(title: "Sound and microphone") {
                    if audio.isEmpty {
                        Text("Nothing is playing sound or using a microphone.").foregroundStyle(.secondary).font(.callout)
                    }
                    ForEach(audio) { user in
                        HStack(spacing: 8) {
                            Image(systemName: user.recording ? "mic.fill" : "speaker.wave.2.fill")
                                .foregroundStyle(user.recording ? .orange : theme.accent)
                                .frame(width: 18)
                            Text(user.name).fontWeight(.medium)
                            Spacer()
                            if user.recording { Text("Using the microphone").foregroundStyle(.orange) }
                            if user.playing { Text("Playing sound").foregroundStyle(.secondary) }
                        }
                        .font(.callout)
                    }
                    Text("Per-app volume isn't in Heartbeat yet. macOS only allows it by rerouting each app's sound, which Heartbeat doesn't do.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                Card(title: "Bluetooth batteries") {
                    if !batteriesLoaded {
                        ProgressView().controlSize(.small)
                    } else if batteries.isEmpty {
                        Text("No connected Bluetooth device reports a battery. AirPods, Magic Keyboard, Mouse and Trackpad do once connected.")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                    ForEach(batteries) { device in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: symbol(for: device.kind)).frame(width: 18)
                                Text(device.name).fontWeight(.medium)
                                Spacer()
                            }
                            HStack(spacing: 16) {
                                ForEach(device.levels.sorted { order($0.key) < order($1.key) }, id: \.key) { label, level in
                                    HStack(spacing: 6) {
                                        if label != "Main" { Text(label).foregroundStyle(.secondary) }
                                        ProgressView(value: level).frame(width: 70)
                                            .tint(level < 0.2 ? .red : theme.accent)
                                        Text(Format.percent(level)).monospacedDigit()
                                    }
                                }
                            }
                            .padding(.leading, 26)
                        }
                        .font(.callout)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Devices")
        .task(id: store.snapshot?.date) {
            audio = await Task.detached(priority: .utility) { AudioActivity.users() }.value
        }
        .task {
            while !Task.isCancelled {
                batteries = await Task.detached(priority: .utility) { BluetoothBatteries.devices() }.value
                batteriesLoaded = true
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func order(_ label: String) -> Int { ["Main": 0, "Left": 1, "Right": 2, "Case": 3][label] ?? 4 }

    private func symbol(for kind: String) -> String {
        switch kind.lowercased() {
        case let k where k.contains("keyboard"): "keyboard"
        case let k where k.contains("mouse"): "computermouse"
        case let k where k.contains("trackpad"): "rectangle.and.hand.point.up.left"
        case let k where k.contains("headphone"): "airpodspro"
        case let k where k.contains("speaker"): "hifispeaker"
        default: "dot.radiowaves.left.and.right"
        }
    }
}

// MARK: - Share image

/// A tidy card of the Mac's vitals, made to be shared as an image. Contains no names, paths or other private details.
struct ShareCard: View {
    var snapshot: SystemSnapshot
    var theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label("Heartbeat", systemImage: "waveform.path.ecg").font(.title2.weight(.bold))
                Spacer()
                Text(snapshot.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 16) {
                GridRow {
                    tile("CPU", Format.percent(snapshot.cpu.total), "\(snapshot.cpu.perCore.count) cores")
                    tile("Memory", Format.bytes(snapshot.memory.used), "of \(Format.bytes(snapshot.memory.total))")
                }
                GridRow {
                    tile("Apps running", "\(snapshot.apps.count)", "\(snapshot.processes.count) processes")
                    if let chip = snapshot.thermal.chipHottest {
                        tile("Chip", String(format: "%.0f °C", chip), snapshot.thermal.throttling ? "running hot" : "cool and calm")
                    } else if let gpu = snapshot.gpu {
                        tile("GPU", Format.percent(gpu.utilization), "busy")
                    }
                }
                if snapshot.battery.hasBattery {
                    GridRow {
                        tile("Battery", Format.percent(snapshot.battery.charge), snapshot.battery.isCharging ? "charging" : snapshot.battery.onExternalPower ? "plugged in" : "on battery")
                        if let health = snapshot.battery.health {
                            tile("Battery health", Format.percent(health), snapshot.battery.cycleCount.map { "\($0) cycles" } ?? "")
                        }
                    }
                }
            }
            Text("Heartbeat · free and open source for every Mac").font(.caption).foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(width: 520)
        .background(
            LinearGradient(colors: [theme.accent.opacity(0.18), theme.memory.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func tile(_ title: String, _ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(caption).font(.callout).foregroundStyle(.secondary)
        }
        .frame(width: 210, alignment: .leading)
    }
}

enum ShareImage {
    @MainActor
    static func render(_ snapshot: SystemSnapshot, theme: Theme) -> NSImage? {
        let renderer = ImageRenderer(content: ShareCard(snapshot: snapshot, theme: theme))
        renderer.scale = 2
        return renderer.nsImage
    }

    @MainActor
    static func copy(_ snapshot: SystemSnapshot, theme: Theme) {
        guard let image = render(snapshot, theme: theme) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    @MainActor
    static func save(_ snapshot: SystemSnapshot, theme: Theme) {
        guard let image = render(snapshot, theme: theme),
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Heartbeat \(snapshot.date.formatted(.iso8601.year().month().day())).png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? png.write(to: url)
    }
}
