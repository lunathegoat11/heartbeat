import Foundation
import HeartbeatKit

/// `heartbeat mcp`: a Model Context Protocol server over stdin/stdout, so AI assistants can ask about this Mac.
/// Every tool only reads. Nothing can quit, stop or change anything through it.
final class MCPServer {
    private let monitor = SystemMonitor()
    private var lastSample = Date.distantPast
    private var cached: SystemSnapshot?
    private lazy var history = try? HistoryStore(url: HistoryStore.defaultURL)
    private let aiReader = AIUsageReader()

    struct Tool {
        var name: String
        var description: String
        var properties: [String: Any] = [:]
    }

    let tools: [Tool] = [
        Tool(name: "get_summary", description: "CPU, memory, network, disk, GPU, battery and temperature for the whole Mac right now."),
        Tool(name: "list_apps", description: "The busiest apps right now, with helper processes folded into their app. CPU is percent of one core.",
             properties: ["limit": ["type": "integer", "description": "How many apps (default 15)"],
                          "sort": ["type": "string", "enum": ["cpu", "memory", "power"], "description": "Sort order (default cpu)"]]),
        Tool(name: "list_processes", description: "The busiest individual processes right now.",
             properties: ["limit": ["type": "integer", "description": "How many processes (default 20)"]]),
        Tool(name: "list_ports", description: "Dev servers and other processes of this user listening on network ports, with their project folders.",
             properties: ["include_apps": ["type": "boolean", "description": "Also list apps and system services (default false)"]]),
        Tool(name: "list_agents", description: "Running coding-agent sessions (Claude Code, Codex, Gemini CLI…), by project."),
        Tool(name: "get_sensors", description: "Temperatures, fan speeds, macOS thermal state and chip power."),
        Tool(name: "get_history", description: "Averages from Heartbeat's history (recorded while the Heartbeat app runs) and the busiest apps over a time range.",
             properties: ["range": ["type": "string", "enum": HistoryRange.allCases.map(\.rawValue), "description": "Time range (default 24h)"]]),
        Tool(name: "get_ai_usage", description: "Claude Code token use for the current 5-hour session, today and the last 7 days, and the Codex plan limits Codex records. Read from local logs; Claude's exact plan percentage isn't available."),
        Tool(name: "list_audio", description: "Apps playing sound or using the microphone right now."),
        Tool(name: "list_bluetooth_batteries", description: "Battery levels of connected Bluetooth devices."),
    ]

    func run() {
        _ = monitor.sample()
        lastSample = Date()
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty, let data = line.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                if !line.isEmpty { send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]]) }
                continue
            }
            handle(message)
        }
    }

    private func handle(_ message: [String: Any]) {
        let method = message["method"] as? String ?? ""
        guard let id = message["id"] else { return } // notifications need no reply
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? "2025-06-18"
            reply(id, ["protocolVersion": requested,
                       "capabilities": ["tools": [:] as [String: Any]],
                       "serverInfo": ["name": "heartbeat", "version": version],
                       "instructions": "Read-only facts about this Mac from Heartbeat. CPU percentages are of one core unless noted."])
        case "ping":
            reply(id, [:])
        case "tools/list":
            reply(id, ["tools": tools.map { tool in
                ["name": tool.name, "description": tool.description,
                 "inputSchema": ["type": "object", "properties": tool.properties],
                 "annotations": ["readOnlyHint": true, "openWorldHint": false]] as [String: Any]
            }])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard tools.contains(where: { $0.name == name }) else {
                send(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool \(name)"]])
                return
            }
            let result = call(name, arguments)
            let data = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
            reply(id, ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": false])
        default:
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.5.0"
    }

    /// A fresh snapshot, at most once a second, always at least half a second after the last so rates are real.
    private func snapshot() -> SystemSnapshot {
        let age = Date().timeIntervalSince(lastSample)
        if let cached, age < 1 { return cached }
        if age < 0.5 { Thread.sleep(forTimeInterval: 0.5 - age) }
        let fresh = monitor.sample()
        lastSample = Date()
        cached = fresh
        return fresh
    }

    /// Rounded, and as a decimal so JSON shows 26.8 rather than 26.800000000000001.
    private func round(_ value: Double, _ places: Double = 1) -> NSDecimalNumber {
        let scale = pow(10, places)
        return NSDecimalNumber(string: "\((value * scale).rounded() / scale)")
    }

    private func call(_ name: String, _ arguments: [String: Any]) -> Any {
        switch name {
        case "get_summary":
            let s = snapshot()
            var result: [String: Any] = [
                "cpu_percent": round(s.cpu.total * 100), "cores": s.cpu.perCore.count,
                "memory": ["used": Format.bytes(s.memory.used), "total": Format.bytes(s.memory.total),
                           "swap": Format.bytes(s.memory.swapUsed), "pressure": s.memory.pressure.rawValue],
                "network": ["in": Format.rate(s.network.receiveRate), "out": Format.rate(s.network.sendRate)],
                "disk": ["read": Format.rate(s.disk.readRate), "write": Format.rate(s.disk.writeRate),
                         "volumes": s.disk.volumes.map { ["name": $0.name, "free": Format.bytes($0.available), "total": Format.bytes($0.total)] }],
                "processes": s.processes.count, "apps": s.apps.count,
                "thermal_state": s.thermal.state,
            ]
            if let gpu = s.gpu { result["gpu_percent"] = round(gpu.utilization * 100) }
            if let chip = s.thermal.chipHottest { result["chip_celsius"] = round(chip) }
            if s.battery.hasBattery {
                var battery: [String: Any] = ["percent": round(s.battery.charge * 100, 0), "charging": s.battery.isCharging]
                if let cycles = s.battery.cycleCount { battery["cycles"] = cycles }
                if let health = s.battery.health { battery["health_percent"] = round(health * 100, 0) }
                if let minutes = s.battery.minutesRemaining { battery["minutes_remaining"] = minutes }
                result["battery"] = battery
            }
            return result

        case "list_apps":
            let limit = arguments["limit"] as? Int ?? 15
            let sort = arguments["sort"] as? String ?? "cpu"
            let apps = snapshot().apps.sorted {
                switch sort {
                case "memory": $0.memory > $1.memory
                case "power": $0.power > $1.power
                default: $0.cpu > $1.cpu
                }
            }
            return apps.prefix(max(1, limit)).map {
                ["name": $0.name, "processes": $0.processes.count, "cpu_percent": round($0.cpu * 100),
                 "memory": Format.bytes($0.memory), "power_watts": round($0.power, 2)] as [String: Any]
            }

        case "list_processes":
            let limit = arguments["limit"] as? Int ?? 20
            return snapshot().processes.sorted { $0.cpu > $1.cpu }.prefix(max(1, limit)).map {
                ["pid": $0.pid, "name": $0.name, "cpu_percent": round($0.cpu * 100), "memory": Format.bytes($0.memory)] as [String: Any]
            }

        case "list_ports":
            let includeApps = arguments["include_apps"] as? Bool ?? false
            return PortScanner.scan(snapshot().processes).filter { includeApps || $0.kind == .devServer }.map { owner in
                var row: [String: Any] = ["pid": owner.pid, "name": owner.name, "command": owner.command, "kind": owner.kind.rawValue,
                                          "ports": owner.sockets.map { ["port": Int($0.port), "protocol": $0.proto, "local_only": $0.localOnly] }]
                if let project = owner.projectPath { row["project"] = project }
                return row
            }

        case "list_agents":
            return AgentDetector.detect(snapshot().processes).map { session in
                var row: [String: Any] = ["pid": session.pid, "tool": session.tool, "cpu_percent": round(session.cpu * 100),
                                          "memory": Format.bytes(session.memory), "helper_processes": session.childCount]
                if let project = session.projectPath { row["project"] = project }
                if let start = session.startTime { row["started"] = ISO8601DateFormatter().string(from: start) }
                return row
            }

        case "get_sensors":
            let s = snapshot()
            var result: [String: Any] = [
                "thermal_state": s.thermal.state,
                "temperatures_celsius": Dictionary(s.thermal.sensors.map { ($0.name, round($0.celsius)) }, uniquingKeysWith: { a, _ in a }),
                "fans": s.fans.map { ["rpm": Int($0.rpm), "min_rpm": Int($0.minimum), "max_rpm": Int($0.maximum)] },
                "apps_power_watts": round(s.appPower, 2),
            ]
            if let gpu = s.chipPower.gpuWatts { result["gpu_power_watts"] = round(gpu, 2) }
            if let ane = s.chipPower.neuralEngineWatts { result["neural_engine_power_watts"] = round(ane, 2) }
            return result

        case "get_history":
            let range = HistoryRange(rawValue: arguments["range"] as? String ?? "24h") ?? .day
            guard let history else { return ["error": "No history yet. Open the Heartbeat app to start recording."] }
            let points = history.points(in: range)
            guard !points.isEmpty else { return ["error": "No history for this range yet. The Heartbeat app records one reading a minute while it runs."] }
            func average(_ key: KeyPath<HistoryPoint, Double>) -> Double { points.map { $0[keyPath: key] }.reduce(0, +) / Double(points.count) }
            return [
                "range": range.rawValue, "points": points.count,
                "average_cpu_percent": round(average(\.cpu) * 100), "peak_cpu_percent": round((points.map(\.cpu).max() ?? 0) * 100),
                "average_memory_percent": round(average(\.memory) * 100),
                "average_network_in": Format.rate(average(\.networkIn)), "average_network_out": Format.rate(average(\.networkOut)),
                "busiest_apps": history.topApps(in: range, limit: 10).map {
                    ["name": $0.name, "average_cpu_percent": round($0.cpu * 100), "average_memory": Format.bytes(UInt64($0.memory))] as [String: Any]
                },
            ] as [String: Any]

        case "get_ai_usage":
            let usage = aiReader.read()
            let claude = usage.claudeCode
            var claudeResult: [String: Any] = ["used_on_this_mac": claude.found,
                                               "session_tokens": claude.session.total, "today_tokens": claude.today.total,
                                               "last_7_days_tokens": claude.lastSevenDays.total, "session_by_model": claude.sessionByModel]
            if let resets = claude.sessionResets { claudeResult["session_resets"] = ISO8601DateFormatter().string(from: resets) }
            func limit(_ value: CodexLimit?) -> Any {
                guard let value else { return NSNull() }
                var row: [String: Any] = ["used_percent": round(value.usedPercent)]
                if let minutes = value.windowMinutes { row["window_minutes"] = minutes }
                if let resets = value.resets { row["resets"] = ISO8601DateFormatter().string(from: resets) }
                return row
            }
            return ["claude_code": claudeResult,
                    "codex": ["used_on_this_mac": usage.codex.found, "short_window": limit(usage.codex.primary),
                              "weekly": limit(usage.codex.secondary)] as [String: Any]]

        case "list_audio":
            return AudioActivity.users().map { ["pid": $0.pid, "name": $0.name, "playing": $0.playing, "using_microphone": $0.recording] as [String: Any] }

        case "list_bluetooth_batteries":
            return BluetoothBatteries.devices().map { device in
                ["name": device.name, "kind": device.kind,
                 "percent": device.levels.mapValues { round($0 * 100, 0) }] as [String: Any]
            }

        default:
            return [:] as [String: Any]
        }
    }

    private func reply(_ id: Any, _ result: Any) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }
}
