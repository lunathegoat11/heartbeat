import Darwin
import Foundation

// MARK: - Ports

/// A process that is listening on one or more ports.
public struct PortOwner: Sendable, Identifiable {
    public enum Kind: String, Sendable { case devServer, app, system }

    public var pid: Int32
    public var name: String
    public var path: String?
    public var command: String
    public var sockets: [ListeningSocket]
    public var kind: Kind
    /// The project folder the process runs in (nearest folder with .git, package.json and the like).
    public var projectPath: String?
    public var cpu: Double
    public var memory: UInt64
    public var startTime: Date?

    public var id: Int32 { pid }
    public var projectName: String? { projectPath.map { ($0 as NSString).lastPathComponent } }
    public var tcpPorts: [UInt16] { sockets.filter { $0.proto == "TCP" }.map(\.port) }
    /// Reachable from other devices on the network, not just this Mac.
    public var exposed: Bool { sockets.contains { $0.proto == "TCP" && !$0.localOnly } }
}

public enum PortScanner {
    /// Every process of the current user that listens on a port, dev servers first.
    public static func scan(_ processes: [ProcessSample]) -> [PortOwner] {
        let me = getuid()
        var owners: [PortOwner] = []
        for process in processes where process.uid == me && process.pid != getpid() {
            guard let info = Descriptors.read(process.pid, files: false), !info.listening.isEmpty else { continue }
            let kind: PortOwner.Kind
            if let path = process.path, !path.contains(".framework/"), AppGrouper.appBundlePath(for: path) != nil {
                kind = .app
            } else if AppGrouper.isSystem(process) {
                kind = .system
            } else {
                kind = .devServer
            }
            let cwd = ProcessInspector.workingDirectory(of: process.pid)
            let arguments = ProcessInspector.arguments(of: process.pid)
            owners.append(PortOwner(
                pid: process.pid, name: process.name, path: process.path,
                command: arguments.isEmpty ? process.name : arguments.map(shortArgument).joined(separator: " "),
                sockets: info.listening, kind: kind,
                projectPath: kind == .devServer ? ProjectFinder.root(for: cwd) : nil,
                cpu: process.cpu, memory: process.memory, startTime: process.startTime))
        }
        let order: [PortOwner.Kind: Int] = [.devServer: 0, .app: 1, .system: 2]
        return owners.sorted {
            (order[$0.kind]!, $0.tcpPorts.first ?? .max) < (order[$1.kind]!, $1.tcpPorts.first ?? .max)
        }
    }

    /// Shows `/Users/me/project/node_modules/.bin/vite` as `vite`.
    static func shortArgument(_ argument: String) -> String {
        argument.hasPrefix("/") ? (argument as NSString).lastPathComponent : argument
    }
}

/// Finds the project a folder belongs to.
public enum ProjectFinder {
    static let markers = [".git", "package.json", "Package.swift", "Cargo.toml", "go.mod", "pyproject.toml",
                          "Gemfile", "composer.json", "pom.xml", "build.gradle", "deno.json", "requirements.txt"]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String?] = [:]

    public static func root(for directory: String?) -> String? {
        guard let directory, directory != "/" else { return nil }
        let home = NSHomeDirectory()
        if directory == home { return nil }
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[directory] { return cached }
        var current = directory
        var found: String?
        while current != "/" && current != home && !current.isEmpty {
            if markers.contains(where: { FileManager.default.fileExists(atPath: current + "/" + $0) }) {
                found = current
                break
            }
            current = (current as NSString).deletingLastPathComponent
        }
        let temporary = directory.hasPrefix("/private/var/folders/") || directory.hasPrefix("/var/folders/")
            || directory.hasPrefix("/private/tmp") || directory.hasPrefix("/tmp")
        let result = found ?? (temporary ? nil : directory)
        cache[directory] = result
        return result
    }
}

// MARK: - Coding agents

/// One running coding-agent session (Claude Code, Codex, Gemini CLI…).
public struct AgentSession: Sendable, Identifiable {
    public var pid: Int32
    public var tool: String
    public var projectPath: String?
    public var startTime: Date?
    /// CPU and memory of the agent plus everything it started (shells, builds, tests).
    public var cpu: Double
    public var memory: UInt64
    public var childCount: Int

    public var id: Int32 { pid }
    public var projectName: String { projectPath.map { ($0 as NSString).lastPathComponent } ?? "Home folder" }
}

public enum AgentDetector {
    struct Rule {
        var tool: String
        var names: Set<String>
        var argumentHints: [String]
    }

    static let rules: [Rule] = [
        Rule(tool: "Claude Code", names: ["claude"], argumentHints: ["@anthropic-ai/claude-code", "/claude-code/cli"]),
        Rule(tool: "Codex", names: ["codex"], argumentHints: ["@openai/codex"]),
        Rule(tool: "Gemini CLI", names: ["gemini"], argumentHints: ["@google/gemini-cli"]),
        Rule(tool: "Aider", names: ["aider"], argumentHints: ["/bin/aider", "aider-chat"]),
        Rule(tool: "Cursor Agent", names: ["cursor-agent"], argumentHints: ["cursor-agent"]),
        Rule(tool: "opencode", names: ["opencode"], argumentHints: ["opencode-ai"]),
        Rule(tool: "Goose", names: ["goose"], argumentHints: []),
        Rule(tool: "Amp", names: ["amp"], argumentHints: ["@sourcegraph/amp"]),
        Rule(tool: "Copilot CLI", names: ["copilot"], argumentHints: ["@github/copilot"]),
    ]
    static let interpreters: Set<String> = ["node", "bun", "deno", "python", "python3", "Python"]

    public static func detect(_ processes: [ProcessSample]) -> [AgentSession] {
        let me = getuid()
        var tools: [Int32: String] = [:]
        for process in processes where process.uid == me {
            if let rule = rules.first(where: { $0.names.contains(process.name) }) {
                tools[process.pid] = rule.tool
            } else if interpreters.contains(process.name) {
                let arguments = ProcessInspector.arguments(of: process.pid).prefix(4).joined(separator: " ")
                if let rule = rules.first(where: { rule in rule.argumentHints.contains { arguments.contains($0) } }) {
                    tools[process.pid] = rule.tool
                }
            }
        }
        guard !tools.isEmpty else { return [] }

        let byPid = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var children: [Int32: [Int32]] = [:]
        for process in processes { children[process.ppid, default: []].append(process.pid) }

        var sessions: [AgentSession] = []
        for (pid, tool) in tools {
            // A wrapper's child that is the same agent counts once, as the outer process.
            if let parent = byPid[pid]?.ppid, tools[parent] == tool { continue }
            guard let process = byPid[pid] else { continue }
            var cpu = 0.0, memory: UInt64 = 0, count = 0
            var stack = [pid]
            while let next = stack.popLast() {
                if let sample = byPid[next] {
                    cpu += sample.cpu
                    memory += sample.memory
                    count += 1
                }
                stack.append(contentsOf: children[next] ?? [])
            }
            sessions.append(AgentSession(
                pid: pid, tool: tool,
                projectPath: ProjectFinder.root(for: ProcessInspector.workingDirectory(of: pid)),
                startTime: process.startTime, cpu: cpu, memory: memory, childCount: count - 1))
        }
        return sessions.sorted { ($0.startTime ?? .distantPast) > ($1.startTime ?? .distantPast) }
    }
}

// MARK: - Open files per drive

/// A process with files open on a drive, which stops the drive from ejecting.
public struct VolumeUser: Sendable, Identifiable {
    public var pid: Int32
    public var name: String
    public var path: String?
    public var files: [String]
    public var id: Int32 { pid }
}

public enum VolumeUsage {
    /// Processes of the current user with files open under `volumePath`.
    public static func users(of volumePath: String, processes: [ProcessSample]) -> [VolumeUser] {
        let prefix = volumePath.hasSuffix("/") ? volumePath : volumePath + "/"
        let me = getuid()
        var users: [VolumeUser] = []
        for process in processes where process.uid == me && process.pid != getpid() {
            guard let info = Descriptors.read(process.pid) else { continue }
            let files = info.files.filter { $0.hasPrefix(prefix) || $0 == volumePath }
            if !files.isEmpty {
                users.append(VolumeUser(pid: process.pid, name: process.name, path: process.path, files: files))
            }
        }
        return users.sorted { $0.files.count > $1.files.count }
    }

    /// Unmounts and ejects a drive. Calls back with nil on success.
    public static func eject(_ url: URL, completion: @escaping @Sendable (Error?) -> Void) {
        FileManager.default.unmountVolume(at: url, options: [.allPartitionsAndEjectDisk], completionHandler: completion)
    }
}
