import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers
import HeartbeatKit

// MARK: - Icons

@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(kind: AppGroup.Kind, bundlePath: String?) -> NSImage {
        let key = bundlePath ?? kind.rawValue
        if let cached = cache[key] { return cached }
        let image: NSImage
        switch kind {
        case .app:
            image = NSWorkspace.shared.icon(forFile: bundlePath ?? "/")
        case .command:
            image = NSWorkspace.shared.icon(for: .unixExecutable)
        case .system:
            image = NSImage(systemSymbolName: "apple.logo", accessibilityDescription: "macOS") ?? NSImage()
        }
        cache[key] = image
        return image
    }
}

struct AppIconView: View {
    var kind: AppGroup.Kind
    var bundlePath: String?
    var size: CGFloat = 18

    var body: some View {
        Image(nsImage: IconCache.icon(kind: kind, bundlePath: bundlePath))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Cards

struct Card<Content: View>: View {
    var title: String
    var trailing: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(firstTextBaseline: true) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                Spacer()
                if let trailing {
                    Text(trailing).font(.caption).foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

private extension HStack {
    init(firstTextBaseline: Bool, @ViewBuilder content: () -> Content) {
        self.init(alignment: .firstTextBaseline, spacing: 6, content: content)
    }
}

/// An area chart of fractions (0...1), newest on the right.
struct HistoryChart: View {
    var values: [Double]
    var color: Color
    var height: CGFloat = 60
    /// Axis label for a value between 0 and 1.
    var label: (Double) -> String = { Format.percent($0) }

    var body: some View {
        Chart {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                AreaMark(x: .value("Sample", index), y: .value("Load", value))
                    .foregroundStyle(color.opacity(0.25).gradient)
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Sample", index), y: .value("Load", value))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.monotone)
            }
        }
        .chartXScale(domain: 0...max(MonitorStore.historyLength - 1, values.count - 1))
        .chartYScale(domain: 0...1)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: [0, 0.5, 1]) { value in
                AxisGridLine()
                AxisValueLabel { Text(label(value.as(Double.self) ?? 0)) }
            }
        }
        .frame(height: height)
    }
}

struct CPUCard: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme
    var chartHeight: CGFloat = 60

    var body: some View {
        let cpu = store.snapshot?.cpu
        let strained = store.snapshot?.cpuStrained ?? false
        Card(title: "CPU", trailing: cpu.map { "\($0.perCore.count) cores" }) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.percent(cpu?.total ?? 0))
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(strained ? .red : .primary)
                Text("user \(Format.percent(cpu?.user ?? 0)) · system \(Format.percent(cpu?.system ?? 0))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HistoryChart(values: store.cpuHistory, color: strained ? .red : theme.cpu, height: chartHeight)
            if let cores = cpu?.perCore, !cores.isEmpty {
                CoreBars(cores: cores, color: theme.cpu)
            }
        }
    }
}

struct CoreBars: View {
    var cores: [Double]
    var color: Color = .accentColor

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(cores.enumerated()), id: \.offset) { index, load in
                ZStack(alignment: .bottom) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(load >= 0.9 ? Color.red : color)
                        .frame(height: max(2, 22 * load))
                }
                .frame(height: 22)
                .help("Core \(index + 1): \(Format.percent(load))")
            }
        }
    }
}

struct GPUCard: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme
    var chartHeight: CGFloat = 60

    var body: some View {
        let gpu = store.snapshot?.gpu
        let strained = store.snapshot?.gpuStrained ?? false
        Card(title: "GPU", trailing: gpu.flatMap { $0.name.isEmpty ? nil : $0.name }) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.percent(gpu?.utilization ?? 0))
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(strained ? .red : .primary)
                if let used = gpu?.memoryInUse, used > 0 {
                    Text("\(Format.bytes(used)) of graphics memory").font(.caption).foregroundStyle(.secondary)
                }
            }
            HistoryChart(values: store.gpuHistory, color: strained ? .red : theme.gpu, height: chartHeight)
        }
    }
}

struct MemoryCard: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme
    var chartHeight: CGFloat = 60
    var showChart = true

    var body: some View {
        let memory = store.snapshot?.memory
        let strained = store.snapshot?.memoryStrained ?? false
        Card(title: "Memory", trailing: memory.map { "Pressure: \($0.pressure.rawValue)" }) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.bytes(memory?.used ?? 0))
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(strained ? .red : .primary)
                Text("of \(Format.bytes(memory?.total ?? 0))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if showChart {
                HistoryChart(values: store.memoryHistory, color: strained ? .red : theme.memory, height: chartHeight)
            }
            if let memory {
                MemoryBar(memory: memory)
            }
        }
    }
}

struct MemoryBar: View {
    var memory: MemorySnapshot

    private var parts: [(String, UInt64, Color)] {
        [("App", memory.app, .purple), ("Wired", memory.wired, .orange), ("Compressed", memory.compressed, .pink)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                HStack(spacing: 1) {
                    ForEach(parts, id: \.0) { _, bytes, color in
                        color.frame(width: geometry.size.width * fraction(bytes))
                    }
                    Color.secondary.opacity(0.2)
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            HStack(spacing: 12) {
                ForEach(parts, id: \.0) { name, bytes, color in
                    Label {
                        Text("\(name) \(Format.bytes(bytes))")
                    } icon: {
                        Circle().fill(color).frame(width: 7, height: 7)
                    }
                }
                if memory.swapUsed > 0 {
                    Text("Swap \(Format.bytes(memory.swapUsed))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func fraction(_ bytes: UInt64) -> CGFloat {
        memory.total > 0 ? CGFloat(Double(bytes) / Double(memory.total)) : 0
    }
}

struct TopAppsList: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.units) private var units
    var count = 6

    var body: some View {
        Card(title: "Busiest apps", trailing: store.snapshot.map { "\($0.apps.count) apps" }) {
            VStack(spacing: 6) {
                ForEach(Array((store.snapshot?.apps ?? []).prefix(count))) { app in
                    HStack(spacing: 8) {
                        AppIconView(kind: app.kind, bundlePath: app.bundlePath, size: 16)
                        Text(app.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(units.appCPU(app.cpu))
                            .monospacedDigit()
                            .frame(width: 56, alignment: .trailing)
                        Text(Format.bytes(app.memory))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .trailing)
                    }
                    .font(.callout)
                }
            }
        }
    }
}

/// Two rates over time (in/out, read/write) on an automatic scale.
struct RateChart: View {
    var first: [Double]
    var second: [Double]
    var labels: (String, String)
    var colors: (Color, Color)
    var format: (Double) -> String
    var height: CGFloat = 120

    var body: some View {
        Chart {
            ForEach(Array(first.enumerated()), id: \.offset) { index, value in
                LineMark(x: .value("Sample", index), y: .value("Rate", value), series: .value("Series", labels.0))
                    .foregroundStyle(colors.0)
                    .interpolationMethod(.monotone)
            }
            ForEach(Array(second.enumerated()), id: \.offset) { index, value in
                LineMark(x: .value("Sample", index), y: .value("Rate", value), series: .value("Series", labels.1))
                    .foregroundStyle(colors.1)
                    .interpolationMethod(.monotone)
            }
        }
        .chartXScale(domain: 0...max(MonitorStore.historyLength - 1, first.count - 1))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel { Text(format(value.as(Double.self) ?? 0)) }
            }
        }
        .chartLegend(.hidden)
        .frame(height: height)
    }
}

struct Legend: View {
    var items: [(String, Color, String)]

    var body: some View {
        HStack(spacing: 16) {
            ForEach(items, id: \.0) { name, color, value in
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(name).foregroundStyle(.secondary)
                    Text(value).monospacedDigit().fontWeight(.semibold)
                }
            }
        }
        .font(.callout)
    }
}

struct BigNumber: View {
    var value: String
    var caption: String?
    var strained = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(value)
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(strained ? .red : .primary)
            if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Quitting

@MainActor
enum ProcessActions {
    /// Quit or force quit every process in a group, always after asking.
    static func quit(_ group: AppGroup, force: Bool) {
        guard group.kind != .system else { return }
        let count = group.processes.count
        let detail = count == 1 ? "1 process" : "\(count) processes"
        guard confirm(
            title: force ? "Force quit \(group.name)?" : "Quit \(group.name)?",
            message: force
                ? "This stops \(detail) immediately. Unsaved work in \(group.name) will be lost."
                : "This asks \(group.name) to quit (\(detail)). It may ask you to save first.",
            button: force ? "Force Quit" : "Quit",
            destructive: force) else { return }

        if let bundle = group.bundlePath {
            let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == bundle }
            if !apps.isEmpty {
                for app in apps {
                    if force { app.forceTerminate() } else { app.terminate() }
                }
                return
            }
        }
        for process in group.processes {
            kill(process.pid, force ? SIGKILL : SIGTERM)
        }
    }

    static func quit(_ process: ProcessSample, force: Bool) {
        guard confirm(
            title: force ? "Force quit \(process.name)?" : "Quit \(process.name)?",
            message: "Process \(process.pid). " + (force ? "It stops immediately and unsaved work is lost." : "It is asked to quit."),
            button: force ? "Force Quit" : "Quit",
            destructive: force) else { return }
        kill(process.pid, force ? SIGKILL : SIGTERM)
    }

    /// Stops a process by PID after asking. Returns true if it was asked to stop.
    @discardableResult
    static func stop(pid: Int32, name: String, detail: String) -> Bool {
        guard confirm(title: "Stop \(name)?", message: detail, button: "Stop", destructive: false) else { return false }
        kill(pid, SIGTERM)
        return true
    }

    static func confirm(title: String, message: String, button: String, destructive: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = destructive ? .critical : .warning
        let action = alert.addButton(withTitle: button)
        action.hasDestructiveAction = destructive
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
