import AppKit
import SwiftUI
import HeartbeatKit

/// A row in the Apps table: an app group, or one of its processes.
struct AppRow: Identifiable {
    var id: String
    var name: String
    var kind: AppGroup.Kind
    var bundlePath: String?
    var pid: Int32?
    var processCount: Int
    var cpu: Double
    var memory: UInt64
    var power: Double
    var disk: Double
    var network: Double
    var restricted: Bool
    var children: [AppRow]?

    init(group: AppGroup) {
        id = group.id
        name = group.name
        kind = group.kind
        bundlePath = group.bundlePath
        processCount = group.processes.count
        cpu = group.cpu
        memory = group.memory
        power = group.power
        disk = group.diskReadRate + group.diskWriteRate
        network = group.networkReceiveRate + group.networkSendRate
        restricted = false
        children = group.processes.count > 1 ? group.processes.map { AppRow(process: $0, kind: group.kind, bundlePath: group.bundlePath) } : nil
        if group.processes.count == 1 { pid = group.processes[0].pid }
    }

    init(process: ProcessSample, kind: AppGroup.Kind, bundlePath: String?) {
        id = "pid:\(process.pid)"
        name = process.name
        self.kind = kind
        self.bundlePath = bundlePath
        pid = process.pid
        processCount = 1
        cpu = process.cpu
        memory = process.memory
        power = process.power
        disk = process.diskReadRate + process.diskWriteRate
        network = process.networkReceiveRate + process.networkSendRate
        restricted = process.restricted
        children = nil
    }
}

struct AppsView: View {
    @Environment(MonitorStore.self) private var store
    @State private var sortOrder = [KeyPathComparator(\AppRow.cpu, order: .reverse)]
    @State private var selection = Set<AppRow.ID>()
    @State private var search = ""
    @State private var inspecting: InspectTarget?
    @Environment(\.units) private var units

    struct InspectTarget: Identifiable {
        var pid: Int32
        var id: Int32 { pid }
    }

    private var rows: [AppRow] {
        let groups = store.snapshot?.apps ?? []
        let query = search.trimmingCharacters(in: .whitespaces)
        return groups
            .filter { group in
                query.isEmpty
                    || group.name.localizedCaseInsensitiveContains(query)
                    || group.processes.contains { $0.name.localizedCaseInsensitiveContains(query) || String($0.pid) == query }
            }
            .map { group in
                var row = AppRow(group: group)
                row.children = row.children?.sorted(using: sortOrder)
                return row
            }
            .sorted(using: sortOrder)
    }

    var body: some View {
        let snapshot = store.snapshot
        Table(rows, children: \.children, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { row in
                HStack(spacing: 6) {
                    if row.pid == nil || row.children != nil || row.processCount > 0 {
                        AppIconView(kind: row.kind, bundlePath: row.bundlePath, size: 16)
                    }
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                    if row.children != nil {
                        Text("\(row.processCount)").font(.caption).foregroundStyle(.secondary)
                    } else if let pid = row.pid {
                        Text("\(pid)").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            .width(min: 220, ideal: 320)

            TableColumn("CPU", value: \.cpu) { row in
                Text(row.restricted ? "–" : units.appCPU(row.cpu)).monospacedDigit()
            }
            .width(min: 60, ideal: 70)

            TableColumn("Memory", value: \.memory) { row in
                Text(row.memory > 0 ? Format.bytes(row.memory) : "–").monospacedDigit()
            }
            .width(min: 70, ideal: 90)

            TableColumn("Power", value: \.power) { row in
                Text(Format.watts(row.power)).monospacedDigit()
            }
            .width(min: 60, ideal: 70)

            TableColumn("Disk", value: \.disk) { row in
                Text(Format.rate(row.disk)).monospacedDigit()
            }
            .width(min: 70, ideal: 90)

            TableColumn("Network", value: \.network) { row in
                Text(units.network(row.network)).monospacedDigit()
            }
            .width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: AppRow.ID.self) { ids in
            if let id = ids.first, let snapshot {
                contextMenu(for: id, in: snapshot)
            }
        } primaryAction: { ids in
            if let id = ids.first, let pid = pid(for: id, in: snapshot) { inspecting = InspectTarget(pid: pid) }
        }
        .sheet(item: $inspecting) { target in InspectorView(pid: target.pid) }
        .toolbar {
            ToolbarItem {
                Button { exportCSV() } label: { Label("Export CSV", systemImage: "square.and.arrow.up") }
                    .help("Save this list as a CSV file")
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search apps or PID")
        .navigationTitle("Apps")
        .navigationSubtitle(snapshot.map { "\($0.apps.count) apps · \($0.processes.count) processes" } ?? "")
    }

    @ViewBuilder
    private func contextMenu(for id: AppRow.ID, in snapshot: SystemSnapshot) -> some View {
        if let group = snapshot.apps.first(where: { $0.id == id }) {
            if let pid = group.processes.first?.pid {
                Button("Inspect…") { inspecting = InspectTarget(pid: pid) }
                Divider()
            }
            Button("Quit \(group.name)…") { ProcessActions.quit(group, force: false) }
                .disabled(group.kind == .system)
            Button("Force Quit \(group.name)…") { ProcessActions.quit(group, force: true) }
                .disabled(group.kind == .system)
            if let bundle = group.bundlePath {
                Divider()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: bundle)])
                }
            }
        } else if id.hasPrefix("pid:"), let pid = Int32(id.dropFirst(4)),
                  let process = snapshot.processes.first(where: { $0.pid == pid }) {
            Button("Inspect…") { inspecting = InspectTarget(pid: process.pid) }
            Divider()
            Button("Quit \(process.name)…") { ProcessActions.quit(process, force: false) }
            Button("Force Quit \(process.name)…") { ProcessActions.quit(process, force: true) }
            if let path = process.path {
                Divider()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(path, forType: .string)
                }
            }
        }
    }

    private func pid(for id: AppRow.ID, in snapshot: SystemSnapshot?) -> Int32? {
        if id.hasPrefix("pid:") { return Int32(id.dropFirst(4)) }
        return snapshot?.apps.first { $0.id == id }?.processes.first?.pid
    }

    private func exportCSV() {
        guard let snapshot = store.snapshot else { return }
        func field(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["App,Process,PID,CPU %,Memory bytes,Power W,Disk bytes/s,Network bytes/s"]
        for group in snapshot.apps {
            for process in group.processes {
                lines.append([field(group.name), field(process.name), "\(process.pid)",
                              String(format: "%.2f", process.cpu * 100), "\(process.memory)",
                              String(format: "%.3f", process.power),
                              String(format: "%.0f", process.diskReadRate + process.diskWriteRate),
                              String(format: "%.0f", process.networkReceiveRate + process.networkSendRate)].joined(separator: ","))
            }
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Heartbeat apps \(snapshot.date.formatted(.iso8601.year().month().day())).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
