import AppKit
import SwiftUI
import HeartbeatKit

/// The dropdown under the menu bar item.
struct PopoverView: View {
    @Environment(MonitorStore.self) private var store
    var openMainWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Heartbeat", systemImage: "waveform.path.ecg")
                    .font(.headline)
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Settings")
            }
            CPUCard(chartHeight: 44)
            if store.snapshot?.gpu != nil {
                GPUCard(chartHeight: 44)
            } else {
                MemoryCard(chartHeight: 44)
            }
            QuickStats()
            TopAppsList(count: 6)
            HStack {
                Button("Open Heartbeat", action: openMainWindow)
                    .keyboardShortcut(.defaultAction)
                Spacer()
                Button("Quit Heartbeat") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 360)
    }
}

/// Network, disk, memory and battery in one compact grid.
struct QuickStats: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.units) private var units

    var body: some View {
        if let snapshot = store.snapshot {
            Card(title: "Now") {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                    GridRow {
                        stat("arrow.down", "In", units.network(snapshot.network.receiveRate))
                        stat("arrow.up", "Out", units.network(snapshot.network.sendRate))
                    }
                    GridRow {
                        stat("internaldrive", "Read", Format.rate(snapshot.disk.readRate))
                        stat("square.and.pencil", "Write", Format.rate(snapshot.disk.writeRate))
                    }
                    GridRow {
                        if snapshot.gpu != nil {
                            // The GPU has its own card with a graph above, so memory takes this spot.
                            stat("memorychip", "Memory", Format.bytes(snapshot.memory.used), red: snapshot.memoryStrained)
                        } else {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        }
                        if snapshot.battery.hasBattery {
                            stat(snapshot.battery.isCharging ? "battery.100percent.bolt" : "battery.75percent",
                                 "Battery", Format.percent(snapshot.battery.charge), red: snapshot.battery.low)
                        } else if let volume = snapshot.disk.volumes.first {
                            stat("externaldrive", "Free", Format.bytes(volume.available), red: snapshot.disk.nearlyFull)
                        }
                    }
                    if snapshot.thermal.chipHottest != nil {
                        GridRow {
                            stat("thermometer.medium", "Chip", units.temperature(snapshot.thermal.chipHottest),
                                 red: snapshot.thermal.throttling)
                            if let fan = snapshot.fans.first {
                                stat("fan", "Fan", "\(Int(fan.rpm)) rpm")
                            } else {
                                stat("flame", "Heat", snapshot.thermal.throttling ? "Throttling" : "Normal",
                                     red: snapshot.thermal.throttling)
                            }
                        }
                    }
                }
            }
        }
    }

    private func stat(_ symbol: String, _ label: String, _ value: String, red: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16)
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().fontWeight(.medium).foregroundStyle(red ? .red : .primary)
        }
        .font(.callout)
        .frame(maxWidth: .infinity)
    }
}
