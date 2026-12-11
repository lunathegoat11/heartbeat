import AppKit
import SwiftUI
import HeartbeatKit

// MARK: - Ports

struct PortsView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.units) private var units
    @State private var owners: [PortOwner] = []
    @State private var loaded = false
    @State private var showApps = false
    @State private var inspecting: AppsView.InspectTarget?

    var body: some View {
        let shown = owners.filter { showApps || $0.kind == .devServer }
        Group {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty {
                ContentUnavailableView("No dev servers running", systemImage: "point.3.connected.trianglepath.dotted",
                                       description: Text("Start one (npm run dev, rails s, python -m http.server…) and it shows up here."))
            } else {
                Table(shown) {
                    TableColumn("Port") { owner in
                        HStack(spacing: 4) {
                            Text((owner.tcpPorts.isEmpty ? owner.sockets.map(\.port) : owner.tcpPorts).map(String.init).removingDuplicates().joined(separator: ", "))
                                .monospacedDigit().fontWeight(.medium)
                            if owner.exposed {
                                Image(systemName: "wifi").foregroundStyle(.orange)
                                    .help("Other devices on your network can reach this")
                            }
                        }
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn("Project") { owner in
                        Text(owner.projectName ?? (owner.kind == .devServer ? "–" : owner.name))
                            .help(owner.projectPath ?? "")
                    }
                    TableColumn("Command") { owner in
                        Text(owner.command).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            .help(owner.command)
                    }
                    .width(min: 160, ideal: 280)
                    TableColumn("Running for") { owner in
                        Text(owner.startTime.map { $0.formatted(.relative(presentation: .named)) } ?? "–")
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 80, ideal: 110)
                    TableColumn("CPU") { owner in Text(units.appCPU(owner.cpu)).monospacedDigit() }
                        .width(min: 50, ideal: 60)
                    TableColumn("Memory") { owner in Text(Format.bytes(owner.memory)).monospacedDigit() }
                        .width(min: 60, ideal: 80)
                    TableColumn("") { owner in
                        HStack(spacing: 6) {
                            if let port = owner.tcpPorts.first {
                                Button("Open") { NSWorkspace.shared.open(URL(string: "http://localhost:\(port)")!) }
                            }
                            Button("Stop…") { stop(owner) }
                        }
                        .controlSize(.small)
                    }
                    .width(110)
                }
                .contextMenu(forSelectionType: PortOwner.ID.self) { ids in
                    if let pid = ids.first, let owner = owners.first(where: { $0.pid == pid }) {
                        Button("Inspect…") { inspecting = .init(pid: pid) }
                        if let project = owner.projectPath {
                            Button("Show Project in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project) }
                            Button("Copy Project Path") { copy(project) }
                        }
                        Button("Copy Command") { copy(owner.command) }
                        Divider()
                        Button("Stop…") { stop(owner) }
                    }
                } primaryAction: { ids in
                    if let pid = ids.first { inspecting = .init(pid: pid) }
                }
            }
        }
        .navigationTitle("Ports")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem {
                Toggle(isOn: $showApps) { Label("Show apps", systemImage: "app.badge") }
                    .help("Also show apps and macOS services that listen on ports")
            }
        }
        .sheet(item: $inspecting) { InspectorView(pid: $0.pid) }
        .task(id: store.snapshot?.date) { await refresh() }
    }

    private var subtitle: String {
        let servers = owners.filter { $0.kind == .devServer }.count
        return servers == 1 ? "1 dev server" : "\(servers) dev servers"
    }

    private func refresh() async {
        guard let processes = store.snapshot?.processes else { return }
        owners = await Task.detached(priority: .utility) { PortScanner.scan(processes) }.value
        loaded = true
    }

    private func stop(_ owner: PortOwner) {
        let ports = owner.tcpPorts.map(String.init).joined(separator: ", ")
        if ProcessActions.stop(pid: owner.pid, name: owner.projectName ?? owner.name,
                               detail: "Stops \(owner.name) (PID \(owner.pid)) on port \(ports). Unsaved work in that server may be lost.") {
            owners.removeAll { $0.pid == owner.pid }
        }
    }
}

// MARK: - Agents

struct AgentsView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(\.units) private var units
    @State private var sessions: [AgentSession] = []
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if loaded && sessions.isEmpty {
                    ContentUnavailableView("No coding agents running", systemImage: "sparkles",
                                           description: Text("Heartbeat looks for Claude Code, Codex, Gemini CLI, Aider, Cursor Agent, opencode, Goose, Amp and Copilot CLI."))
                }
                ForEach(groupedByProject, id: \.0) { project, items in
                    Card(title: project, trailing: items.count == 1 ? "1 session" : "\(items.count) sessions") {
                        ForEach(items) { session in
                            HStack(spacing: 10) {
                                Image(systemName: "sparkles").foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.tool).fontWeight(.medium)
                                    Text(detail(session)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(units.appCPU(session.cpu)).monospacedDigit().frame(width: 60, alignment: .trailing)
                                Text(Format.bytes(session.memory)).monospacedDigit().foregroundStyle(.secondary)
                                    .frame(width: 80, alignment: .trailing)
                                Menu {
                                    if let path = session.projectPath {
                                        Button("Show Project in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) }
                                    }
                                    Button("Stop Session…") {
                                        ProcessActions.stop(pid: session.pid, name: "\(session.tool) in \(session.projectName)",
                                                            detail: "Stops this agent session and everything it started. Work it hasn't saved will be lost.")
                                    }
                                } label: { Image(systemName: "ellipsis.circle") }
                                    .menuStyle(.borderlessButton).fixedSize()
                            }
                            .font(.callout)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Agents")
        .navigationSubtitle(sessions.count == 1 ? "1 session" : "\(sessions.count) sessions")
        .task(id: store.snapshot?.date) {
            guard let processes = store.snapshot?.processes else { return }
            sessions = await Task.detached(priority: .utility) { AgentDetector.detect(processes) }.value
            loaded = true
        }
    }

    private var groupedByProject: [(String, [AgentSession])] {
        Dictionary(grouping: sessions, by: \.projectName)
            .map { ($0.key, $0.value) }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    private func detail(_ session: AgentSession) -> String {
        var parts = ["PID \(session.pid)"]
        if let start = session.startTime { parts.append("started \(start.formatted(.relative(presentation: .named)))") }
        if session.childCount > 0 { parts.append("\(session.childCount) helper process\(session.childCount == 1 ? "" : "es")") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Docker

struct DockerView: View {
    @State private var containers: [Container] = []
    @State private var error: String?
    @State private var busy: String?

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView(error, systemImage: "shippingbox",
                                       description: Text("Start Docker Desktop, OrbStack or Colima and this fills in."))
            } else if containers.isEmpty {
                ContentUnavailableView("No containers", systemImage: "shippingbox")
            } else {
                Table(containers) {
                    TableColumn("Name") { c in
                        HStack(spacing: 6) {
                            Circle().fill(c.isRunning ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                            Text(c.name).fontWeight(.medium)
                        }
                    }
                    TableColumn("Project") { c in Text(c.project ?? "–").foregroundStyle(.secondary) }
                    TableColumn("Image") { c in Text(c.Image).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                    TableColumn("Status") { c in Text(c.Status).foregroundStyle(.secondary) }
                    TableColumn("Ports") { c in Text(c.publishedPorts.map(String.init).joined(separator: ", ")).monospacedDigit() }
                        .width(min: 60, ideal: 90)
                    TableColumn("") { c in
                        HStack(spacing: 6) {
                            if busy == c.id {
                                ProgressView().controlSize(.small)
                            } else if c.isRunning {
                                Button("Restart") { act(.restart, c) }
                                Button("Stop…") { act(.stop, c) }
                            } else {
                                Button("Start") { act(.start, c) }
                            }
                        }
                        .controlSize(.small)
                    }
                    .width(130)
                }
            }
        }
        .navigationTitle("Docker")
        .navigationSubtitle(error == nil ? "\(containers.filter(\.isRunning).count) of \(containers.count) running" : "")
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func load() async {
        let result = await Task.detached { Result { try Docker.containers() } }.value
        switch result {
        case .success(let list):
            containers = list.sorted { ($0.isRunning ? 0 : 1, $0.name) < ($1.isRunning ? 0 : 1, $1.name) }
            error = nil
        case .failure(let failure):
            error = failure.localizedDescription
        }
    }

    private func act(_ action: Docker.Action, _ container: Container) {
        if action == .stop {
            guard ProcessActions.confirm(title: "Stop \(container.name)?",
                                         message: "The container stops. Data not in a volume may be lost.",
                                         button: "Stop", destructive: false) else { return }
        }
        busy = container.id
        Task {
            let result = await Task.detached { Result { try Docker.perform(action, on: container.Id) } }.value
            if case .failure(let failure) = result { showError(failure.localizedDescription) }
            busy = nil
            await load()
        }
    }
}

// MARK: - Homebrew

struct HomebrewView: View {
    @State private var packages: [BrewPackage] = []
    @State private var services: [BrewService] = []
    @State private var loading = true
    @State private var missing = false
    @State private var search = ""
    @State private var onlyOutdated = false
    @State private var busy: String?

    var body: some View {
        Group {
            if missing {
                ContentUnavailableView("Homebrew isn't installed", systemImage: "mug",
                                       description: Text("See brew.sh to install it."))
            } else if loading && packages.isEmpty {
                ProgressView("Reading Homebrew…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !services.isEmpty { servicesCard }
                        packagesCard
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("Homebrew")
        .navigationSubtitle(packages.isEmpty ? "" : "\(packages.count) installed · \(packages.filter(\.outdated).count) outdated")
        .searchable(text: $search, prompt: "Search packages")
        .toolbar {
            ToolbarItem {
                Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .disabled(loading)
            }
        }
        .task { await load() }
    }

    private var servicesCard: some View {
        Card(title: "Services") {
            ForEach(services) { service in
                HStack {
                    Circle().fill(service.isRunning ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                    Text(service.name).fontWeight(.medium)
                    Text(service.status).foregroundStyle(.secondary)
                    Spacer()
                    if busy == service.name {
                        ProgressView().controlSize(.small)
                    } else if service.isRunning {
                        Button("Restart") { act(.restart, service) }
                        Button("Stop…") { act(.stop, service) }
                    } else {
                        Button("Start") { act(.start, service) }
                    }
                }
                .font(.callout)
                .controlSize(.small)
            }
        }
    }

    private var packagesCard: some View {
        let outdated = packages.filter(\.outdated)
        let shown = packages.filter { package in
            (!onlyOutdated || package.outdated)
                && (search.isEmpty || package.name.localizedCaseInsensitiveContains(search)
                    || package.summary.localizedCaseInsensitiveContains(search))
        }
        return Card(title: "Packages") {
            HStack {
                Toggle("Only outdated", isOn: $onlyOutdated).toggleStyle(.checkbox)
                Spacer()
                if !outdated.isEmpty {
                    Button("Copy Upgrade Command") { copy("brew upgrade") }
                        .help("Copies `brew upgrade` so you can run it in Terminal")
                        .controlSize(.small)
                }
            }
            ForEach(shown) { package in
                HStack(alignment: .firstTextBaseline) {
                    Text(package.name).fontWeight(package.installedOnRequest ? .medium : .regular)
                    if package.isCask {
                        Text("app").font(.caption2).padding(.horizontal, 4).background(.quaternary, in: Capsule())
                    }
                    if !package.installedOnRequest {
                        Text("dependency").font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(package.summary).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if package.outdated {
                        Text("update available").font(.caption).foregroundStyle(.orange)
                    }
                    Text(package.version).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
    }

    private func load() async {
        guard Homebrew.executable != nil else { missing = true; return }
        loading = true
        async let packageResult = Task.detached(priority: .utility) { (try? Homebrew.packages()) ?? [] }.value
        async let serviceResult = Task.detached(priority: .utility) { (try? Homebrew.services()) ?? [] }.value
        packages = await packageResult
        services = await serviceResult
        loading = false
    }

    private func act(_ action: Homebrew.ServiceAction, _ service: BrewService) {
        if action == .stop {
            guard ProcessActions.confirm(title: "Stop \(service.name)?",
                                         message: "Homebrew stops the service and won't start it at login until you start it again.",
                                         button: "Stop", destructive: false) else { return }
        }
        busy = service.name
        Task {
            let name = service.name
            let result = await Task.detached { Result { try Homebrew.perform(action, service: name) } }.value
            if case .failure(let failure) = result { showError(failure.localizedDescription) }
            services = await Task.detached { (try? Homebrew.services()) ?? [] }.value
            busy = nil
        }
    }
}

// MARK: - Drives in use

/// Which apps have files open on a drive, with Quit Them and Eject.
struct DriveUsersCard: View {
    @Environment(MonitorStore.self) private var store
    var volume: VolumeInfo
    @State private var users: [VolumeUser]?
    @State private var ejecting = false

    var body: some View {
        Card(title: volume.name, trailing: "\(Format.bytes(volume.available)) free") {
            HStack {
                if let users {
                    Text(users.isEmpty ? "No apps have files open on this drive." :
                            "\(users.count) app\(users.count == 1 ? "" : "s") \(users.count == 1 ? "has" : "have") files open")
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                if let users, !users.isEmpty {
                    Button("Quit Them…") { quitAll(users) }
                }
                Button(ejecting ? "Ejecting…" : "Eject") { eject() }.disabled(ejecting)
            }
            .font(.callout)
            ForEach(users ?? []) { user in
                DisclosureGroup {
                    ForEach(user.files.prefix(50), id: \.self) { file in
                        Text(file).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                } label: {
                    HStack {
                        Text(user.name).fontWeight(.medium)
                        Text("\(user.files.count) file\(user.files.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
            }
        }
        .task(id: store.snapshot?.date) { await refresh() }
    }

    private func refresh() async {
        guard let processes = store.snapshot?.processes else { return }
        let path = volume.path
        users = await Task.detached(priority: .utility) { VolumeUsage.users(of: path, processes: processes) }.value
    }

    private func quitAll(_ users: [VolumeUser]) {
        let names = users.map(\.name).joined(separator: ", ")
        guard ProcessActions.confirm(title: "Quit apps using \(volume.name)?",
                                     message: "This asks \(names) to quit. They may ask you to save first.",
                                     button: "Quit Them", destructive: false) else { return }
        for user in users {
            if let app = NSRunningApplication(processIdentifier: user.pid) { app.terminate() } else { kill(user.pid, SIGTERM) }
        }
    }

    private func eject() {
        ejecting = true
        let name = volume.name
        VolumeUsage.eject(URL(fileURLWithPath: volume.path)) { error in
            Task { @MainActor in
                ejecting = false
                if let error { showError("Couldn't eject \(name): \(error.localizedDescription)") }
            }
        }
    }
}

// MARK: - Helpers

@MainActor
func showError(_ message: String) {
    let alert = NSAlert()
    alert.messageText = message
    alert.runModal()
}

func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

extension Array where Element: Hashable {
    func removingDuplicates() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
