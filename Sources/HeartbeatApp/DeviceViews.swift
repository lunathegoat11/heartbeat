import AppKit
import Charts
import SwiftUI
import HeartbeatKit

struct DiskView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let disk = store.snapshot?.disk {
                    Card(title: "Activity") {
                        Legend(items: [("Read", theme.incoming, Format.rate(disk.readRate)),
                                       ("Write", theme.outgoing, Format.rate(disk.writeRate))])
                        RateChart(first: store.diskReadHistory, second: store.diskWriteHistory, labels: ("Read", "Write"),
                                  colors: (theme.incoming, theme.outgoing), format: Format.rate, height: 160)
                    }
                    Card(title: "Drives") {
                        ForEach(disk.volumes) { volume in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: volume.isInternal ? "internaldrive" : "externaldrive")
                                    Text(volume.name).fontWeight(.medium)
                                    Spacer()
                                    Text("\(Format.bytes(volume.available)) free of \(Format.bytes(volume.total))")
                                        .foregroundStyle(.secondary).monospacedDigit()
                                }
                                ProgressView(value: volume.usedFraction)
                                    .tint(volume.usedFraction > 0.9 ? .red : theme.accent)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                AppRanking(title: "Using the disk most", metric: { $0.diskReadRate + $0.diskWriteRate }, format: Format.rate)
                ForEach(store.snapshot?.disk.volumes.filter { !$0.isInternal } ?? []) { volume in
                    DriveUsersCard(volume: volume)
                }
            }
            .padding()
        }
        .navigationTitle("Disk")
    }
}

struct NetworkView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.units) private var units

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let network = store.snapshot?.network {
                    Card(title: "Traffic", trailing: "Since startup: \(Format.bytes(network.totalReceived)) in · \(Format.bytes(network.totalSent)) out") {
                        Legend(items: [("In", theme.incoming, units.network(network.receiveRate)),
                                       ("Out", theme.outgoing, units.network(network.sendRate))])
                        RateChart(first: store.networkInHistory, second: store.networkOutHistory, labels: ("In", "Out"),
                                  colors: (theme.incoming, theme.outgoing), format: units.network, height: 160)
                    }
                }
                AppRanking(title: "Using the network most",
                           metric: { $0.networkReceiveRate + $0.networkSendRate },
                           format: units.network)
            }
            .padding()
        }
        .navigationTitle("Network")
    }
}

struct GPUView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let gpu = store.snapshot?.gpu {
                    Card(title: gpu.name.isEmpty ? "GPU" : gpu.name, trailing: "Memory in use: \(Format.bytes(gpu.memoryInUse))") {
                        BigNumber(value: Format.percent(gpu.utilization), caption: "busy", strained: gpu.utilization >= 0.9)
                        HistoryChart(values: store.gpuHistory, color: gpu.utilization >= 0.9 ? .red : theme.gpu, height: 160)
                    }
                    Card(title: "Which apps use the GPU") {
                        Text("macOS doesn't share per-app GPU use without admin rights. Apps with many graphics-heavy windows (browsers, games, video and 3D tools) are usually the ones driving it.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ContentUnavailableView("No GPU readings", systemImage: "square.stack.3d.up.slash",
                                           description: Text("This Mac didn't report GPU statistics."))
                }
            }
            .padding()
        }
        .navigationTitle("GPU")
    }
}

struct BatteryView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let battery = store.snapshot?.battery, battery.hasBattery {
                    Card(title: "Battery", trailing: status(battery)) {
                        BigNumber(value: Format.percent(battery.charge), caption: timeText(battery), strained: battery.low)
                        ProgressView(value: battery.charge).tint(battery.low ? .red : theme.accent)
                    }
                    Card(title: "Health") {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                            if let health = battery.health {
                                row("Capacity", Format.percent(health), "Compared with when it was new")
                            }
                            if let cycles = battery.cycleCount {
                                row("Charge cycles", "\(cycles)", "Most Mac batteries are rated for 1,000")
                            }
                            if let temperature = battery.temperatureCelsius {
                                row("Temperature", String(format: "%.1f °C", temperature), "")
                            }
                            if let power = battery.power {
                                row(power >= 0 ? "Draining at" : "Charging at", Format.watts(abs(power)), "")
                            }
                        }
                    }
                    Card(title: "Keeping your Mac awake") {
                        if battery.sleepBlockers.isEmpty {
                            Text("Nothing is stopping your Mac from sleeping.").foregroundStyle(.secondary).font(.callout)
                        }
                        ForEach(battery.sleepBlockers) { blocker in
                            HStack(alignment: .firstTextBaseline) {
                                Text(blocker.processName).fontWeight(.medium)
                                Text(blocker.kind).foregroundStyle(.secondary)
                                Spacer()
                                Text(blocker.reason).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                            }
                            .font(.callout)
                        }
                    }
                    AppRanking(title: "Using the most energy", metric: { $0.power }, format: Format.watts)
                } else {
                    ContentUnavailableView("No battery", systemImage: "powerplug",
                                           description: Text("This Mac runs on mains power."))
                }
            }
            .padding()
        }
        .navigationTitle("Battery")
    }

    private func status(_ battery: BatterySnapshot) -> String {
        if battery.isCharging { return "Charging" }
        return battery.onExternalPower ? "On power adapter" : "On battery"
    }

    private func timeText(_ battery: BatterySnapshot) -> String? {
        guard let minutes = battery.minutesRemaining else { return nil }
        return battery.isCharging ? "full in \(Format.duration(minutes: minutes))" : "\(Format.duration(minutes: minutes)) left"
    }

    private func row(_ name: String, _ value: String, _ note: String) -> some View {
        GridRow {
            Text(name)
            Text(value).monospacedDigit().fontWeight(.medium)
            Text(note).foregroundStyle(.secondary)
        }
    }
}

// MARK: - History

struct HistoryView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.units) private var units
    @State private var range: HistoryRange = .day
    @State private var points: [HistoryPoint] = []
    @State private var apps: [AppHistoryRow] = []
    @State private var selectedApp: String?
    @State private var appSeries: [(date: Date, cpu: Double, memory: Double)] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Range", selection: $range) {
                    ForEach(HistoryRange.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)

                if points.isEmpty {
                    ContentUnavailableView("Collecting history", systemImage: "clock",
                                           description: Text("Heartbeat saves one reading a minute. Check back shortly."))
                } else {
                    Card(title: "CPU and memory") {
                        Chart {
                            ForEach(points) { point in
                                LineMark(x: .value("Time", point.date), y: .value("Use", point.cpu), series: .value("", "CPU"))
                                    .foregroundStyle(theme.cpu)
                                LineMark(x: .value("Time", point.date), y: .value("Use", point.memory), series: .value("", "Memory"))
                                    .foregroundStyle(theme.memory)
                            }
                        }
                        .chartYScale(domain: 0...1)
                        .chartYAxis { AxisMarks(values: [0, 0.5, 1]) { v in AxisGridLine(); AxisValueLabel { Text(Format.percent(v.as(Double.self) ?? 0)) } } }
                        .frame(height: 150)
                        Legend(items: [("CPU", theme.cpu, average(\.cpu) { Format.percent($0) }),
                                       ("Memory", theme.memory, average(\.memory) { Format.percent($0) })])
                    }
                    HStack(alignment: .top, spacing: 12) {
                        historyRates(title: "Network", in: \.networkIn, out: \.networkOut, format: units.network)
                        historyRates(title: "Disk", in: \.diskRead, out: \.diskWrite, format: Format.rate)
                    }
                    Card(title: "Busiest apps (\(range.rawValue) average)") {
                        ForEach(apps) { app in
                            Button {
                                selectedApp = selectedApp == app.name ? nil : app.name
                            } label: {
                                HStack {
                                    Image(systemName: selectedApp == app.name ? "chevron.down" : "chevron.right")
                                        .foregroundStyle(.tertiary).frame(width: 12)
                                    Text(app.name)
                                    Spacer()
                                    Text(units.appCPU(app.cpu)).monospacedDigit().frame(width: 70, alignment: .trailing)
                                    Text(Format.bytes(UInt64(app.memory))).monospacedDigit().foregroundStyle(.secondary)
                                        .frame(width: 80, alignment: .trailing)
                                    Text(Format.watts(app.power)).monospacedDigit().foregroundStyle(.secondary)
                                        .frame(width: 60, alignment: .trailing)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .font(.callout)
                            if selectedApp == app.name {
                                Chart {
                                    ForEach(Array(appSeries.enumerated()), id: \.offset) { _, point in
                                        AreaMark(x: .value("Time", point.date), y: .value("CPU", point.cpu))
                                            .foregroundStyle(theme.cpu.opacity(0.3).gradient)
                                        LineMark(x: .value("Time", point.date), y: .value("CPU", point.cpu))
                                            .foregroundStyle(theme.cpu)
                                    }
                                }
                                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text(units.appCPU(v.as(Double.self) ?? 0)) } } }
                                .frame(height: 90)
                                .padding(.leading, 20)
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("History")
        .task(id: range) { await load() }
        .task(id: selectedApp) { await loadApp() }
    }

    private func historyRates(title: String, in incoming: KeyPath<HistoryPoint, Double>, out outgoing: KeyPath<HistoryPoint, Double>,
                              format: @escaping (Double) -> String) -> some View {
        Card(title: title) {
            Chart {
                ForEach(points) { point in
                    LineMark(x: .value("Time", point.date), y: .value("Rate", point[keyPath: incoming]), series: .value("", "in"))
                        .foregroundStyle(theme.incoming)
                    LineMark(x: .value("Time", point.date), y: .value("Rate", point[keyPath: outgoing]), series: .value("", "out"))
                        .foregroundStyle(theme.outgoing)
                }
            }
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { v in AxisGridLine(); AxisValueLabel { Text(format(v.as(Double.self) ?? 0)) } } }
            .frame(height: 100)
        }
    }

    private func average(_ key: KeyPath<HistoryPoint, Double>, _ format: (Double) -> String) -> String {
        guard !points.isEmpty else { return "–" }
        return "avg " + format(points.map { $0[keyPath: key] }.reduce(0, +) / Double(points.count))
    }

    private func load() async {
        guard let history = store.history else { return }
        let range = self.range
        let result = await Task.detached { (history.points(in: range), history.topApps(in: range)) }.value
        points = result.0
        apps = result.1
        await loadApp()
    }

    private func loadApp() async {
        guard let history = store.history, let name = selectedApp else { appSeries = []; return }
        let range = self.range
        appSeries = await Task.detached { history.appSeries(name, in: range) }.value
    }
}
