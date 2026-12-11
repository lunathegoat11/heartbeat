import SwiftUI
import HeartbeatKit

struct SensorsView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.units) private var units
    @State private var showAll = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let snapshot = store.snapshot {
                    let thermal = snapshot.thermal
                    if thermal.throttling {
                        Label("macOS is slowing your Mac down to cool it. Quitting busy apps helps.", systemImage: "flame")
                            .foregroundStyle(.red)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }
                    if thermal.sensors.isEmpty {
                        ContentUnavailableView("No temperature sensors", systemImage: "thermometer.slash",
                                               description: Text("This Mac didn't report any sensors Heartbeat can read."))
                    } else {
                        Card(title: "Chip temperature", trailing: "Heat: \(stateText(thermal.state))") {
                            BigNumber(value: units.temperature(thermal.chipHottest),
                                      caption: "hottest · \(units.temperature(thermal.chipAverage)) average",
                                      strained: thermal.throttling)
                            HistoryChart(values: store.chipTemperatureHistory.map { min($0 / 110, 1) },
                                         color: thermal.throttling ? .red : theme.accent, height: 120,
                                         label: { units.temperature($0 * 110) })
                        }
                        HStack(alignment: .top, spacing: 12) {
                            Card(title: "SSD") { BigNumber(value: units.temperature(thermal.ssd), caption: nil) }
                            Card(title: "Battery") { BigNumber(value: units.temperature(thermal.battery), caption: nil) }
                        }
                    }
                    fansCard(snapshot.fans)
                    powerCard(snapshot)
                    if !thermal.sensors.isEmpty {
                        Card(title: "All sensors", trailing: "\(thermal.sensors.count)") {
                            DisclosureGroup(showAll ? "Hide" : "Show every sensor", isExpanded: $showAll) {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], alignment: .leading, spacing: 4) {
                                    ForEach(thermal.sensors) { sensor in
                                        HStack {
                                            Text(sensor.name).foregroundStyle(.secondary)
                                            Spacer()
                                            Text(units.temperature(sensor.celsius)).monospacedDigit()
                                        }
                                        .font(.callout)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Sensors")
    }

    @ViewBuilder
    private func fansCard(_ fans: [FanReading]) -> some View {
        Card(title: "Fans") {
            if fans.isEmpty {
                Text("This Mac has no fans, or doesn't report them. Fanless Macs, like the MacBook Air, slow down a little instead when they get hot.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(fans) { fan in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: "fan")
                        Text("Fan \(fan.index + 1)")
                        Spacer()
                        Text("\(Int(fan.rpm)) rpm").monospacedDigit().fontWeight(.medium)
                        Text("of \(Int(fan.maximum))").foregroundStyle(.secondary)
                    }
                    ProgressView(value: fan.fraction).tint(theme.accent)
                }
                .font(.callout)
            }
        }
    }

    private func powerCard(_ snapshot: SystemSnapshot) -> some View {
        Card(title: "Power") {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                GridRow {
                    Text("All apps")
                    Text(Format.watts(snapshot.appPower)).monospacedDigit().fontWeight(.medium)
                    Text("Sum of every app's energy use").foregroundStyle(.secondary)
                }
                if let gpu = snapshot.chipPower.gpuWatts {
                    GridRow {
                        Text("GPU")
                        Text(Format.watts(gpu)).monospacedDigit().fontWeight(.medium)
                        Text("Graphics, video and games").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("Neural Engine")
                    Text(snapshot.chipPower.neuralEngineWatts.map(Format.watts) ?? "–").monospacedDigit().fontWeight(.medium)
                    Text(snapshot.chipPower.neuralEngineWatts == nil
                         ? "macOS doesn't share this with apps on this Mac"
                         : "On-device AI: dictation, Live Text, Apple Intelligence")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
    }

    private func stateText(_ state: String) -> String {
        switch state {
        case "fair": "Warm"
        case "serious": "Hot, slowing down"
        case "critical": "Very hot, slowing down"
        default: "Normal"
        }
    }
}
