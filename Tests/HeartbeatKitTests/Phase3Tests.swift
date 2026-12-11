import Foundation
import Testing
@testable import HeartbeatKit

@Suite struct DevToolsTests {
    @Test func findsProjectRootFromSubfolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hb-project-\(UUID())").resolvingSymlinksInPath()
        let nested = root.appendingPathComponent("src/components")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: root.appendingPathComponent("package.json").path, contents: Data("{}".utf8))
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(ProjectFinder.root(for: nested.path) == root.path)
    }

    @Test func homeAndRootAreNotProjects() {
        #expect(ProjectFinder.root(for: "/") == nil)
        #expect(ProjectFinder.root(for: NSHomeDirectory()) == nil)
    }

    @Test func findsOwnListeningSocket() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        #expect(bound == 0)
        #expect(listen(fd, 1) == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        let port = UInt16(bigEndian: address.sin_port)

        let info = try #require(Descriptors.read(getpid(), files: false))
        let socket = try #require(info.listening.first { $0.port == port })
        #expect(socket.proto == "TCP")
        #expect(socket.localOnly)
    }

    @Test func decodesDockerContainers() throws {
        let json = """
        [{"Id":"abc123","Names":["/web-1"],"Image":"nginx:latest","State":"running","Status":"Up 2 hours",
          "Ports":[{"PrivatePort":80,"PublicPort":8080,"Type":"tcp"},{"PrivatePort":80,"PublicPort":8080,"Type":"tcp"}],
          "Labels":{"com.docker.compose.project":"shop"}}]
        """
        let containers = try JSONDecoder().decode([Container].self, from: Data(json.utf8))
        #expect(containers.first?.name == "web-1")
        #expect(containers.first?.project == "shop")
        #expect(containers.first?.publishedPorts == [8080])
        #expect(containers.first?.isRunning == true)
    }

    @Test func agentChildIsCountedOnce() {
        func process(_ pid: Int32, parent: Int32, _ name: String, cpu: Double) -> ProcessSample {
            ProcessSample(pid: pid, ppid: parent, responsiblePid: 0, uid: getuid(), name: name, path: "/usr/local/bin/\(name)",
                          cpu: cpu, memory: 100, power: 0, diskReadRate: 0, diskWriteRate: 0, restricted: false)
        }
        let sessions = AgentDetector.detect([
            process(90_001, parent: 1, "claude", cpu: 0.1),
            process(90_002, parent: 90_001, "claude", cpu: 0.2),
            process(90_003, parent: 90_002, "zsh", cpu: 0.3),
        ])
        #expect(sessions.count == 1)
        #expect(sessions.first?.tool == "Claude Code")
        #expect(abs((sessions.first?.cpu ?? 0) - 0.6) < 0.0001)
        #expect(sessions.first?.childCount == 2)
    }
}

@Suite struct SensorTests {
    @Test(.disabled(if: ProcessInfo.processInfo.environment["CI"] != nil, "CI runners are virtual machines with no SMC"))
    func smcOpensAndReadsKeyCount() throws {
        let smc = try #require(SMC())
        #expect((smc.read("#KEY") ?? 0) > 10)
    }

    @Test func temperaturesAreSane() {
        let sampler = TemperatureSampler()
        guard sampler.isAvailable else { return }
        let thermal = sampler.sample()
        #expect(!thermal.sensors.isEmpty)
        #expect((20...110).contains(thermal.chipHottest ?? 0))
        #expect(thermal.sensors.allSatisfy { $0.celsius > 1 && $0.celsius < 130 })
    }

    @Test func groupsSensorNames() {
        #expect(TemperatureSampler.group(for: "PMU tdie3") == "Chip")
        #expect(TemperatureSampler.group(for: "NAND CH0 temp") == "SSD")
        #expect(TemperatureSampler.group(for: "gas gauge battery") == "Battery")
    }
}

@Suite struct PeripheralTests {
    @Test func parsesAirPodsAndKeyboardBatteries() {
        let json = """
        {"SPBluetoothDataType":[{"device_connected":[
          {"My AirPods":{"device_batteryLevelLeft":"80%","device_batteryLevelRight":"75%","device_batteryLevelCase":"40%","device_minorType":"Headphones"}},
          {"Speaker":{"device_minorType":"Speaker"}},
          {"Magic Keyboard":{"device_batteryLevelMain":"12%"}}
        ],"device_not_connected":[{"Old":{"device_batteryLevelMain":"50%"}}]}]}
        """
        let devices = BluetoothBatteries.parse(Data(json.utf8)).sorted { $0.name < $1.name }
        #expect(devices.map(\.name) == ["Magic Keyboard", "My AirPods"])
        #expect(devices.last?.levels == ["Left": 0.8, "Right": 0.75, "Case": 0.4])
        #expect(devices.first?.kind == "Keyboard")
        #expect(devices.first?.lowest == 0.12)
    }

    @Test func audioListDoesNotCrash() {
        _ = AudioActivity.users()
    }
}

@Suite struct AIUsageTests {
    @Test func countsClaudeCodeSessionsOnce() throws {
        let now = Date()
        let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-600))
        let line = #"{"type":"assistant","timestamp":"\#(stamp)","requestId":"r1","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":90,"cache_creation_input_tokens":100,"cache_read_input_tokens":5000}}}"#
        let data = Data("\(line)\n\(line)\n{\"type\":\"user\"}\n".utf8)
        let entries = AIUsageReader.parseClaudeLines(data)
        #expect(entries.count == 1)
        let usage = AIUsageReader.summarizeClaude(entries, now: now)
        #expect(usage.session.total == 200)
        #expect(usage.session.cacheRead == 5000)
        #expect(usage.sessionActive)
        #expect(usage.sessionByModel["Opus 5.5"] == 200)
    }

    @Test func readsCodexLimits() {
        let now = Date()
        let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-60))
        let line = #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":400,"output_tokens":50}},"rate_limits":{"primary":{"used_percent":42.5,"window_minutes":300,"resets_in_seconds":3600},"secondary":{"used_percent":12,"window_minutes":10080,"resets_at":\#(Int(now.timeIntervalSince1970) + 86400)}}}}"#
        let usage = AIUsageReader.summarizeCodex(AIUsageReader.parseCodexLines(Data(line.utf8)), now: now)
        #expect(usage.primary?.usedPercent == 42.5)
        #expect(usage.secondary?.windowMinutes == 10080)
        #expect(usage.lastSevenDays.input == 600)
        #expect(AIUsageReader.modelName("claude-sonnet-5-5-20261001") == "Sonnet 5.5")
    }

    @Test func expiredCodexWindowReadsAsEmpty() {
        let now = Date()
        let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-7200))
        let line = #"{"timestamp":"\#(stamp)","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":80,"window_minutes":60,"resets_in_seconds":600}}}}"#
        let usage = AIUsageReader.summarizeCodex(AIUsageReader.parseCodexLines(Data(line.utf8)), now: now)
        #expect(usage.primary?.usedPercent == 0)
    }
}
