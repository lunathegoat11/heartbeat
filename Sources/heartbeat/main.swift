import Foundation
import HeartbeatKit

let usage = """
usage: heartbeat [apps|processes|summary|ports|agents|sensors|audio|bluetooth|ai|mcp] [--json] [--limit N]

  apps        busiest apps, with helpers folded into their app (default)
  processes   busiest individual processes
  summary     CPU, memory, network, disk, GPU and battery
  ports       dev servers and what they listen on (--all for apps too)
  agents      running coding-agent sessions (Claude Code, Codex, …)
  sensors     temperatures, fans and chip power
  audio       apps playing sound or using the microphone
  bluetooth   battery levels of connected Bluetooth devices
  ai          Claude Code and Codex plan usage, from their logs on this Mac
  mcp         run as an MCP server for AI assistants (read-only, over stdio)

  --json      print JSON instead of a table
  --limit N   show N rows (default 15)
"""

let arguments = Array(CommandLine.arguments.dropFirst())
let wantsJSON = arguments.contains("--json")
var limit = 15
if let index = arguments.firstIndex(of: "--limit"), index + 1 < arguments.count, let value = Int(arguments[index + 1]) {
    limit = max(1, value)
}
let command = arguments.first { !$0.hasPrefix("-") && Int($0) == nil } ?? "apps"

guard ["apps", "processes", "ps", "summary", "ports", "agents", "sensors", "audio", "bluetooth", "ai", "mcp"].contains(command) else {
    print(usage)
    exit(command == "help" ? 0 : 1)
}
if arguments.contains("-h") || arguments.contains("--help") {
    print(usage)
    exit(0)
}

if command == "mcp" {
    MCPServer().run()
    exit(0)
}
if command == "ai" {
    let usage = AIUsageReader().read()
    let claude = usage.claudeCode, codex = usage.codex
    if wantsJSON {
        var result: [String: String] = [
            "claude_code_session_tokens": "\(claude.session.total)", "claude_code_today_tokens": "\(claude.today.total)",
            "claude_code_7d_tokens": "\(claude.lastSevenDays.total)",
        ]
        if let resets = claude.sessionResets { result["claude_code_session_resets"] = ISO8601DateFormatter().string(from: resets) }
        if let p = codex.primary { result["codex_primary_used_percent"] = "\(p.usedPercent)" }
        if let s = codex.secondary { result["codex_weekly_used_percent"] = "\(s.usedPercent)" }
        printJSON(result)
    } else {
        if claude.found {
            let resets = claude.sessionResets.map { "resets " + $0.formatted(date: .omitted, time: .shortened) } ?? "no session running"
            print(pad("Claude Code", 14) + "session \(TokenCount.short(claude.session.total)) tokens (\(resets)), today \(TokenCount.short(claude.today.total)), 7 days \(TokenCount.short(claude.lastSevenDays.total))")
        } else {
            print(pad("Claude Code", 14) + "not used on this Mac")
        }
        if !codex.found {
            // Only shown to people who use Codex.
        } else if codex.primary == nil && codex.secondary == nil {
            print(pad("Codex", 14) + "no limits reported yet")
        } else {
            let parts = [codex.primary.map { "short window \(Int($0.usedPercent))%" }, codex.secondary.map { "weekly \(Int($0.usedPercent))%" }]
            print(pad("Codex", 14) + parts.compactMap { $0 }.joined(separator: ", "))
        }
    }
    exit(0)
}
if command == "audio" || command == "bluetooth" {
    if command == "audio" {
        let users = AudioActivity.users()
        if wantsJSON {
            printJSON(users.map { ["pid": "\($0.pid)", "name": $0.name, "playing": "\($0.playing)", "microphone": "\($0.recording)"] })
        } else if users.isEmpty {
            print("Nothing is playing sound or using a microphone.")
        } else {
            for user in users {
                print(pad(user.name, 30) + [user.playing ? "playing" : nil, user.recording ? "MICROPHONE" : nil].compactMap { $0 }.joined(separator: ", "))
            }
        }
    } else {
        let devices = BluetoothBatteries.devices()
        if wantsJSON {
            printJSON(devices)
        } else if devices.isEmpty {
            print("No connected Bluetooth devices report a battery.")
        } else {
            for device in devices {
                let levels = device.levels.sorted { $0.key < $1.key }.map { "\($0.key == "Main" ? "" : $0.key + " ")\(Format.percent($0.value))" }
                print(pad(device.name, 30) + levels.joined(separator: ", "))
            }
        }
    }
    exit(0)
}

// CPU and rates are measured between two readings.
let monitor = SystemMonitor()
_ = monitor.sample()
Thread.sleep(forTimeInterval: 1)
let snapshot = monitor.sample()

struct Row: Encodable {
    var name: String
    var pid: Int32?
    var processes: Int?
    var cpuPercent: Double
    var memoryBytes: UInt64
    var powerWatts: Double
    var diskReadBytesPerSecond: Double
    var diskWriteBytesPerSecond: Double
}

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
        print(text)
    }
}

func pad(_ text: String, _ width: Int, right: Bool = false) -> String {
    let clipped = text.count > width ? String(text.prefix(width - 1)) + "…" : text
    let space = String(repeating: " ", count: max(0, width - clipped.count))
    return right ? space + clipped : clipped + space
}

func printTable(_ rows: [Row], firstColumn: String) {
    print(pad(firstColumn, 34) + pad("CPU", 8, right: true) + pad("MEMORY", 11, right: true)
          + pad("POWER", 8, right: true) + pad("DISK", 12, right: true))
    for row in rows {
        let label = row.pid.map { "\(row.name) (\($0))" } ?? "\(row.name) [\(row.processes ?? 0)]"
        print(pad(label, 34)
              + pad(String(format: "%.1f%%", row.cpuPercent), 8, right: true)
              + pad(Format.bytes(row.memoryBytes), 11, right: true)
              + pad(Format.watts(row.powerWatts), 8, right: true)
              + pad(Format.rate(row.diskReadBytesPerSecond + row.diskWriteBytesPerSecond), 12, right: true))
    }
}

switch command {
case "sensors":
    struct SensorReport: Encodable {
        var thermalState: String
        var temperatures: [String: Double]
        var fans: [[String: Double]]
        var gpuWatts: Double?
        var neuralEngineWatts: Double?
        var appsWatts: Double
    }
    let t = snapshot.thermal
    if wantsJSON {
        printJSON(SensorReport(
            thermalState: t.state,
            temperatures: Dictionary(t.sensors.map { ($0.name, $0.celsius) }, uniquingKeysWith: { a, _ in a }),
            fans: snapshot.fans.map { ["rpm": $0.rpm, "min": $0.minimum, "max": $0.maximum] },
            gpuWatts: snapshot.chipPower.gpuWatts, neuralEngineWatts: snapshot.chipPower.neuralEngineWatts,
            appsWatts: snapshot.appPower))
    } else {
        func c(_ v: Double?) -> String { v.map { String(format: "%.1f °C", $0) } ?? "–" }
        print("Thermal  \(t.state)\(t.throttling ? " (macOS is slowing the Mac to cool it)" : "")")
        print("Chip     \(c(t.chipHottest)) hottest, \(c(t.chipAverage)) average")
        print("SSD      \(c(t.ssd))")
        print("Battery  \(c(t.battery))")
        if snapshot.fans.isEmpty {
            print("Fans     none (this Mac is fanless or doesn't report them)")
        }
        for fan in snapshot.fans {
            print("Fan \(fan.index + 1)    \(Int(fan.rpm)) rpm (\(Int(fan.minimum))–\(Int(fan.maximum)))")
        }
        print("Power    apps \(Format.watts(snapshot.appPower)), GPU \(snapshot.chipPower.gpuWatts.map(Format.watts) ?? "–"), Neural Engine \(snapshot.chipPower.neuralEngineWatts.map(Format.watts) ?? "not readable")")
        if arguments.contains("--all") {
            print("")
            for sensor in t.sensors { print(pad(sensor.name, 26) + pad(sensor.group, 9) + c(sensor.celsius)) }
        }
    }

case "ports":
    struct PortRow: Encodable {
        var pid: Int32; var name: String; var ports: [UInt16]; var exposedToNetwork: Bool
        var project: String?; var command: String; var kind: String
    }
    let owners = PortScanner.scan(snapshot.processes).filter { arguments.contains("--all") || $0.kind == .devServer }
    if wantsJSON {
        printJSON(owners.map { PortRow(pid: $0.pid, name: $0.name, ports: $0.sockets.map(\.port).removingDuplicates(),
                                       exposedToNetwork: $0.exposed, project: $0.projectPath, command: $0.command,
                                       kind: $0.kind.rawValue) })
    } else if owners.isEmpty {
        print("No dev servers listening. Use --all to include apps.")
    } else {
        print(pad("PORT", 14) + pad("PID", 8) + pad("PROJECT", 20) + "COMMAND")
        for owner in owners.prefix(limit) {
            let ports = owner.tcpPorts.map(String.init).removingDuplicates().joined(separator: ",") + (owner.exposed ? " *" : "")
            print(pad(ports, 14) + pad("\(owner.pid)", 8) + pad(owner.projectName ?? owner.name, 20) + owner.command)
        }
        if owners.contains(where: \.exposed) { print("\n* reachable from other devices on your network") }
    }

case "agents":
    struct AgentRow: Encodable {
        var pid: Int32; var tool: String; var project: String?; var started: Date?
        var cpuPercent: Double; var memoryBytes: UInt64; var helperProcesses: Int
    }
    let sessions = AgentDetector.detect(snapshot.processes)
    if wantsJSON {
        printJSON(sessions.map { AgentRow(pid: $0.pid, tool: $0.tool, project: $0.projectPath, started: $0.startTime,
                                          cpuPercent: $0.cpu * 100, memoryBytes: $0.memory, helperProcesses: $0.childCount) })
    } else if sessions.isEmpty {
        print("No coding agents running.")
    } else {
        print(pad("TOOL", 14) + pad("PID", 8) + pad("PROJECT", 24) + pad("CPU", 8, right: true) + pad("MEMORY", 11, right: true))
        for session in sessions.prefix(limit) {
            print(pad(session.tool, 14) + pad("\(session.pid)", 8) + pad(session.projectName, 24)
                  + pad(Format.percent(session.cpu, decimals: 1), 8, right: true) + pad(Format.bytes(session.memory), 11, right: true))
        }
    }

case "summary":
    struct Summary: Encodable {
        var cpu: CPUSnapshot
        var memory: MemorySnapshot
        var processCount: Int
        var appCount: Int
    }
    let summary = Summary(cpu: snapshot.cpu, memory: snapshot.memory,
                          processCount: snapshot.processes.count, appCount: snapshot.apps.count)
    if wantsJSON {
        printJSON(summary)
    } else {
        let m = snapshot.memory
        print("CPU      \(Format.percent(snapshot.cpu.total)) (user \(Format.percent(snapshot.cpu.user)), system \(Format.percent(snapshot.cpu.system))) across \(snapshot.cpu.perCore.count) cores")
        print("Memory   \(Format.bytes(m.used)) of \(Format.bytes(m.total)) used, pressure \(m.pressure.rawValue)")
        print("         app \(Format.bytes(m.app)), wired \(Format.bytes(m.wired)), compressed \(Format.bytes(m.compressed)), swap \(Format.bytes(m.swapUsed))")
        print("Running  \(snapshot.processes.count) processes in \(snapshot.apps.count) apps")
        print("Network  \(Format.rate(snapshot.network.receiveRate)) in, \(Format.rate(snapshot.network.sendRate)) out")
        print("Disk     \(Format.rate(snapshot.disk.readRate)) read, \(Format.rate(snapshot.disk.writeRate)) write")
        if let gpu = snapshot.gpu { print("GPU      \(Format.percent(gpu.utilization)) busy") }
        if snapshot.battery.hasBattery {
            print("Battery  \(Format.percent(snapshot.battery.charge))\(snapshot.battery.isCharging ? ", charging" : "")\(snapshot.battery.cycleCount.map { ", \($0) cycles" } ?? "")")
        }
    }

case "processes", "ps":
    let rows = snapshot.processes
        .sorted { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.memory > $1.memory }
        .prefix(limit)
        .map { Row(name: $0.name, pid: $0.pid, processes: nil, cpuPercent: $0.cpu * 100, memoryBytes: $0.memory,
                   powerWatts: $0.power, diskReadBytesPerSecond: $0.diskReadRate, diskWriteBytesPerSecond: $0.diskWriteRate) }
    wantsJSON ? printJSON(Array(rows)) : printTable(Array(rows), firstColumn: "PROCESS (PID)")

default:
    let rows = snapshot.apps.prefix(limit).map {
        Row(name: $0.name, pid: nil, processes: $0.processes.count, cpuPercent: $0.cpu * 100, memoryBytes: $0.memory,
            powerWatts: $0.power, diskReadBytesPerSecond: $0.diskReadRate, diskWriteBytesPerSecond: $0.diskWriteRate)
    }
    wantsJSON ? printJSON(Array(rows)) : printTable(Array(rows), firstColumn: "APP [PROCESSES]")
}

extension Array where Element: Hashable {
    func removingDuplicates() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
