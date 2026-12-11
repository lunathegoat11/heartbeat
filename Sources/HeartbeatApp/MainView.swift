import SwiftUI
import HeartbeatKit

struct MainView: View {
    enum Section: String, CaseIterable, Identifiable {
        case overview = "Overview", apps = "Apps", cpu = "CPU", memory = "Memory"
        case disk = "Disk", network = "Network", gpu = "GPU", battery = "Battery", sensors = "Sensors", devices = "Devices", history = "History"
        case ports = "Ports", agents = "Agents", aiUsage = "AI Usage", docker = "Docker", homebrew = "Homebrew"

        static let developer: [Section] = [.ports, .agents, .aiUsage, .docker, .homebrew]

        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .overview: "gauge.with.dots.needle.33percent"
            case .apps: "square.grid.2x2"
            case .cpu: "cpu"
            case .memory: "memorychip"
            case .disk: "internaldrive"
            case .network: "network"
            case .gpu: "square.stack.3d.up"
            case .battery: "battery.75percent"
            case .history: "chart.xyaxis.line"
            case .sensors: "thermometer.medium"
            case .devices: "headphones"
            case .ports: "point.3.connected.trianglepath.dotted"
            case .agents: "sparkles"
            case .aiUsage: "gauge.with.dots.needle.50percent"
            case .docker: "shippingbox"
            case .homebrew: "mug"
            }
        }
    }

    @Environment(MonitorStore.self) private var store
    // @SceneStorage only works in windows SwiftUI creates; this one is an NSWindow, so keep it in @State.
    @AppStorage("mainSection") private var savedSection = Section.apps.rawValue
    @State private var selection: Section?
    @AppStorage("hiddenSections") private var hiddenSections = ""

    private var visibleSections: [Section] {
        let hidden = Set(hiddenSections.split(separator: ",").map(String.init))
        return Section.allCases.filter { section in
            !hidden.contains(section.rawValue)
                && (section != .battery || store.snapshot?.battery.hasBattery != false)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(visibleSections.filter { !Section.developer.contains($0) }) { section in
                    Label(section.rawValue, systemImage: section.symbol).tag(section)
                }
                let developer = visibleSections.filter { Section.developer.contains($0) }
                if !developer.isEmpty {
                    SwiftUI.Section("Developer") {
                        ForEach(developer) { section in
                            Label(section.rawValue, systemImage: section.symbol).tag(section)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 170)
        } detail: {
            switch selection ?? .apps {
            case .overview: OverviewView()
            case .apps: AppsView()
            case .cpu: CPUDetailView()
            case .memory: MemoryDetailView()
            case .disk: DiskView()
            case .network: NetworkView()
            case .gpu: GPUView()
            case .battery: BatteryView()
            case .history: HistoryView()
            case .sensors: SensorsView()
            case .devices: DevicesView()
            case .ports: PortsView()
            case .agents: AgentsView()
            case .aiUsage: AIUsageView()
            case .docker: DockerView()
            case .homebrew: HomebrewView()
            }
        }
        .frame(minWidth: 780, minHeight: 480)
        .onAppear {
            if selection == nil { selection = Section(rawValue: savedSection) ?? .apps }
        }
        .onChange(of: selection) { _, section in
            if let section { savedSection = section.rawValue }
        }
        .onChange(of: store.requestedSection, initial: true) { _, name in
            guard let name else { return }
            if let section = Section.allCases.first(where: { $0.rawValue.lowercased() == name.lowercased() }) {
                selection = section
            }
            store.requestedSection = nil
        }
    }
}

struct OverviewView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.units) private var units

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    CPUCard(chartHeight: 90)
                    MemoryCard(chartHeight: 90)
                }
                if let snapshot = store.snapshot {
                    HStack(alignment: .top, spacing: 12) {
                        Card(title: "Network") {
                            Legend(items: [("In", theme.incoming, units.network(snapshot.network.receiveRate)),
                                           ("Out", theme.outgoing, units.network(snapshot.network.sendRate))])
                            RateChart(first: store.networkInHistory, second: store.networkOutHistory, labels: ("In", "Out"),
                                      colors: (theme.incoming, theme.outgoing), format: units.network, height: 70)
                        }
                        Card(title: "Disk") {
                            Legend(items: [("Read", theme.incoming, Format.rate(snapshot.disk.readRate)),
                                           ("Write", theme.outgoing, Format.rate(snapshot.disk.writeRate))])
                            RateChart(first: store.diskReadHistory, second: store.diskWriteHistory, labels: ("Read", "Write"),
                                      colors: (theme.incoming, theme.outgoing), format: Format.rate, height: 70)
                        }
                    }
                }
                TopAppsList(count: 10)
            }
            .padding()
        }
        .navigationTitle("Overview")
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Copy Image") { if let s = store.snapshot { ShareImage.copy(s, theme: theme) } }
                    Button("Save Image…") { if let s = store.snapshot { ShareImage.save(s, theme: theme) } }
                } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    .help("Make an image of your Mac's vitals to share. It has no app names or personal details.")
            }
        }
    }
}

struct CPUDetailView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                CPUCard(chartHeight: 180)
                if let cores = store.snapshot?.cpu.perCore {
                    Card(title: "Cores") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10)], spacing: 10) {
                            ForEach(Array(cores.enumerated()), id: \.offset) { index, load in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Core \(index + 1)").font(.caption).foregroundStyle(.secondary)
                                    ProgressView(value: load)
                                        .tint(load >= 0.9 ? .red : theme.cpu)
                                    Text(Format.percent(load)).font(.caption.monospacedDigit())
                                }
                            }
                        }
                    }
                }
                AppRanking(title: "Using the most CPU", metric: { $0.cpu }, format: { _ in "" }, useCPUUnits: true)
            }
            .padding()
        }
        .navigationTitle("CPU")
    }
}

struct MemoryDetailView: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MemoryCard(chartHeight: 180)
                if let memory = store.snapshot?.memory {
                    Card(title: "Breakdown") {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                            row("Used", memory.used, "App + wired + compressed")
                            row("App memory", memory.app, "Memory apps are using")
                            row("Wired", memory.wired, "Kept in RAM for macOS, never compressed")
                            row("Compressed", memory.compressed, "Squeezed to make room")
                            row("Cached files", memory.cached, "Freed instantly when needed")
                            row("Swap", memory.swapUsed, "Written to disk; high values slow the Mac")
                        }
                    }
                }
                AppRanking(title: "Using the most memory", metric: { Double($0.memory) }, format: { Format.bytes(UInt64($0)) })
            }
            .padding()
        }
        .navigationTitle("Memory")
    }

    private func row(_ name: String, _ bytes: UInt64, _ note: String) -> some View {
        GridRow {
            Text(name)
            Text(Format.bytes(bytes)).monospacedDigit()
            Text(note).foregroundStyle(.secondary)
        }
    }
}

/// The top apps for one measure, with a bar showing each one's share.
struct AppRanking: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.units) private var units
    var title: String
    var metric: (AppGroup) -> Double
    var format: (Double) -> String
    var useCPUUnits = false
    var count = 8

    var body: some View {
        let apps = (store.snapshot?.apps ?? []).sorted { metric($0) > metric($1) }.prefix(count).filter { metric($0) > 0 }
        let top = apps.first.map(metric) ?? 1
        Card(title: title) {
            if apps.isEmpty {
                Text("Nothing right now.").foregroundStyle(.secondary).font(.callout)
            }
            ForEach(Array(apps)) { app in
                HStack(spacing: 8) {
                    AppIconView(kind: app.kind, bundlePath: app.bundlePath, size: 16)
                    Text(app.name).lineLimit(1).frame(width: 180, alignment: .leading)
                    GeometryReader { geometry in
                        Capsule().fill(theme.accent.opacity(0.7))
                            .frame(width: max(2, geometry.size.width * metric(app) / max(top, 0.000001)))
                    }
                    .frame(height: 6)
                    Text(useCPUUnits ? units.appCPU(metric(app)) : format(metric(app)))
                        .monospacedDigit()
                        .frame(width: 80, alignment: .trailing)
                }
                .font(.callout)
            }
        }
    }
}
