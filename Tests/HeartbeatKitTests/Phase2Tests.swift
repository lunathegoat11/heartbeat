import Foundation
import Testing
@testable import HeartbeatKit

private func app(_ name: String, cpu: Double, memory: UInt64 = 100_000_000, disk: Double = 0) -> AppGroup {
    let process = ProcessSample(pid: Int32(abs(name.hashValue % 30_000) + 1_000), ppid: 1, responsiblePid: 0, uid: 501,
                                name: name, path: "/Applications/\(name).app/Contents/MacOS/\(name)",
                                cpu: cpu, memory: memory, power: 0.5, diskReadRate: disk, diskWriteRate: 0, restricted: false)
    return AppGroup(id: "app:\(name)", name: name, kind: .app, bundlePath: "/Applications/\(name).app",
                    processes: [process], cpu: cpu, memory: memory, power: 0.5, diskReadRate: disk, diskWriteRate: 0)
}

private func snapshot(at date: Date, cpu: Double, apps: [AppGroup]) -> SystemSnapshot {
    SystemSnapshot(date: date,
                   cpu: CPUSnapshot(user: cpu, system: 0, perCore: [cpu]),
                   memory: MemorySnapshot(total: 16, used: 8, app: 4, wired: 2, compressed: 2, cached: 0, swapUsed: 0, pressure: .normal),
                   network: NetworkSnapshot(receiveRate: 1_000, sendRate: 500, totalReceived: 0, totalSent: 0),
                   disk: .zero, gpu: nil, battery: .none, processes: apps.flatMap(\.processes), apps: apps,
                   hasProcessNetwork: false)
}

@Suite struct NettopParsingTests {
    @Test func sumsByPid() {
        let output = """
        ,bytes_in,bytes_out,
        Safari.123,1000,200,
        Google Chrome He.456,50,60,
        Safari.123,10,20,
        garbage line
        """
        let parsed = ProcessNetworkSampler.parse(output)
        #expect(parsed[123]?.received == 1010)
        #expect(parsed[123]?.sent == 220)
        #expect(parsed[456]?.sent == 60)
        #expect(parsed.count == 2)
    }
}

@Suite struct HistoryStoreTests {
    @Test func averagesMinutesAndRanksApps() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("heartbeat-test-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try HistoryStore(url: url)

        let base = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 - 600)
        store.record(snapshot(at: base, cpu: 0.2, apps: [app("Busy", cpu: 1.0), app("Calm", cpu: 0.1)]))
        store.record(snapshot(at: base.addingTimeInterval(30), cpu: 0.4, apps: [app("Busy", cpu: 0.6)]))
        store.record(snapshot(at: base.addingTimeInterval(60), cpu: 0.9, apps: [app("Calm", cpu: 0.3)]))

        let points = store.points(in: .hour)
        #expect(points.count == 2)
        #expect(abs((points.first?.cpu ?? 0) - 0.3) < 0.0001)
        #expect(abs((points.last?.cpu ?? 0) - 0.9) < 0.0001)

        let top = store.topApps(in: .hour)
        #expect(top.first?.name == "Busy")
        // Busy averaged 0.8 in minute one and wasn't running in minute two: 0.4 over the range.
        #expect(abs((top.first?.cpu ?? 0) - 0.4) < 0.0001)
    }
}

@Suite struct AlertEngineTests {
    @Test func firesAfterSustainedCPUOnlyOnce() {
        let engine = AlertEngine()
        var rules = AlertRules()
        rules.cpuDuration = 60
        let start = Date()
        #expect(engine.evaluate(snapshot(at: start, cpu: 1, apps: [app("Hog", cpu: 1.5)]), rules: rules).isEmpty)
        #expect(engine.evaluate(snapshot(at: start.addingTimeInterval(30), cpu: 1, apps: [app("Hog", cpu: 1.5)]), rules: rules).isEmpty)
        let fired = engine.evaluate(snapshot(at: start.addingTimeInterval(61), cpu: 1, apps: [app("Hog", cpu: 1.5)]), rules: rules)
        #expect(fired.map(\.kind) == [.cpu])
        #expect(engine.evaluate(snapshot(at: start.addingTimeInterval(90), cpu: 1, apps: [app("Hog", cpu: 1.5)]), rules: rules).isEmpty,
                "cooldown stops repeats")
    }

    @Test func resetsWhenAppCalmsDown() {
        let engine = AlertEngine()
        var rules = AlertRules()
        rules.cpuDuration = 60
        let start = Date()
        _ = engine.evaluate(snapshot(at: start, cpu: 1, apps: [app("Spiky", cpu: 1.5)]), rules: rules)
        _ = engine.evaluate(snapshot(at: start.addingTimeInterval(40), cpu: 0, apps: [app("Spiky", cpu: 0.1)]), rules: rules)
        #expect(engine.evaluate(snapshot(at: start.addingTimeInterval(70), cpu: 1, apps: [app("Spiky", cpu: 1.5)]), rules: rules).isEmpty)
    }

    @Test func memoryGrowth() {
        let engine = AlertEngine()
        let rules = AlertRules()
        let start = Date()
        _ = engine.evaluate(snapshot(at: start, cpu: 0, apps: [app("Leaky", cpu: 0, memory: 500_000_000)]), rules: rules)
        let fired = engine.evaluate(snapshot(at: start.addingTimeInterval(300), cpu: 0, apps: [app("Leaky", cpu: 0, memory: 2_500_000_000)]), rules: rules)
        #expect(fired.map(\.kind) == [.memory])
    }
}

@Suite struct LivePhase2Tests {
    @Test func inspectsOwnProcess() throws {
        let details = try #require(ProcessInspector.details(for: getpid()))
        #expect(!details.arguments.isEmpty)
        #expect(details.memory > 0)
        #expect(details.user == NSUserName())
    }

    @Test func networkCountersExist() {
        let totals = NetworkSampler.interfaceTotals()
        #expect(totals != nil)
        #expect((totals?.received ?? 0) > 0)
    }

    @Test func diskHasStartupVolume() {
        let disk = DiskSampler().sample()
        #expect(disk.volumes.contains { $0.path == "/" })
    }

    @Test func appleAppsAreAppleSigned() {
        let signature = ProcessInspector.signature(forPath: "/System/Applications/Calculator.app")
        #expect(signature.isValid)
        #expect(signature.isAppleSigned)
    }
}
