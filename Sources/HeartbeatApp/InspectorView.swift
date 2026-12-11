import AppKit
import SwiftUI
import HeartbeatKit

/// Everything about one process: what it is, who signed it, what it has open.
struct InspectorView: View {
    let pid: Int32
    @Environment(\.dismiss) private var dismiss
    @State private var details: ProcessDetails?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(details?.name ?? "Process \(pid)").font(.title3.weight(.semibold))
                Text("PID \(pid)").foregroundStyle(.secondary)
                Spacer()
                Button("Copy as Text") { copy() }.disabled(details == nil)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            if let details {
                ScrollView { content(details).padding() }
            } else if loaded {
                ContentUnavailableView("Process ended", systemImage: "xmark.circle",
                                       description: Text("Process \(pid) is no longer running."))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 620, height: 560)
        .task {
            let pid = self.pid
            details = await Task.detached { ProcessInspector.details(for: pid) }.value
            loaded = true
        }
    }

    @ViewBuilder
    private func content(_ d: ProcessDetails) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if d.restricted {
                Label("This process belongs to another user (often macOS itself), so some details are hidden.",
                      systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
            }
            section("Process") {
                field("Path", d.path ?? "–", copyable: true)
                field("Parent", "\(d.parentName ?? "?") (\(d.parentPid))")
                field("User", d.user)
                field("Started", d.startTime.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "–")
                if let cwd = d.workingDirectory { field("Working folder", cwd, copyable: true) }
                if !d.arguments.isEmpty { field("Command", d.arguments.joined(separator: " "), copyable: true) }
            }
            section("Usage") {
                field("CPU time", String(format: "%.1f s user · %.1f s system", d.userTime, d.systemTime))
                field("Memory", "\(Format.bytes(d.memory)) now · \(Format.bytes(d.peakMemory)) peak")
                if let threads = d.threads { field("Threads", "\(threads)") }
            }
            if let signature = d.signature {
                section("Code signature") {
                    field("Status", signatureSummary(signature))
                    if let identifier = signature.identifier { field("Identifier", identifier) }
                    if let team = signature.teamID { field("Team ID", team) }
                    field("Hardened runtime", signature.hardenedRuntime ? "Yes" : "No")
                    field("App Sandbox", signature.sandboxed ? "Yes" : "No")
                }
            }
            section("Network") {
                field("Listening on", d.listeningPorts.isEmpty ? "No ports" : d.listeningPorts.map { "\($0.proto) \($0.port)" }.joined(separator: ", "))
                field("Open connections", "\(d.connectionCount)")
            }
            section("Open files (\(d.openFiles.count))") {
                if d.openFiles.isEmpty {
                    Text(d.restricted ? "Hidden" : "None").foregroundStyle(.secondary)
                }
                ForEach(d.openFiles.prefix(200), id: \.self) { file in
                    Text(file).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    private func signatureSummary(_ s: CodeSignature) -> String {
        if !s.isValid { return "⚠️ Not validly signed" }
        if s.isAppleSigned { return "Signed by Apple" }
        if s.isAdHoc { return "Signed locally (ad hoc), not by a known developer" }
        return "Signed by a registered developer"
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
    }

    private func field(_ name: String, _ value: String, copyable: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            Text(value).textSelection(.enabled).lineLimit(copyable ? 4 : 2)
        }
        .font(.callout)
    }

    private func copy() {
        guard let d = details else { return }
        var lines = ["\(d.name) (PID \(d.pid))", "Path: \(d.path ?? "–")", "Parent: \(d.parentName ?? "?") (\(d.parentPid))",
                     "User: \(d.user)", "Command: \(d.arguments.joined(separator: " "))",
                     "Memory: \(Format.bytes(d.memory)) (peak \(Format.bytes(d.peakMemory)))"]
        if let s = d.signature {
            lines.append("Signature: \(signatureSummary(s)), team \(s.teamID ?? "–"), id \(s.identifier ?? "–")")
        }
        lines.append("Ports: \(d.listeningPorts.map { "\($0.proto) \($0.port)" }.joined(separator: ", "))")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
