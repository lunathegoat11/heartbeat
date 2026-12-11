import Foundation
import Testing
@testable import HeartbeatKit

@Suite struct AppGroupingTests {
    @Test func nestedHelperRollsUpToOutermostApp() {
        let path = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        #expect(AppGrouper.appBundlePath(for: path) == "/Applications/Google Chrome.app")
    }

    @Test func plainBinaryHasNoBundle() {
        #expect(AppGrouper.appBundlePath(for: "/opt/homebrew/bin/node") == nil)
    }

    @Test func displayNameDropsExtension() {
        #expect(AppGrouper.displayName(forBundle: "/Applications/Visual Studio Code.app") == "Visual Studio Code")
    }

    @Test func helpersGroupUnderResponsibleApp() {
        let app = sample(pid: 100, responsible: 100, name: "Code", path: "/Applications/Visual Studio Code.app/Contents/MacOS/Code", cpu: 0.2)
        let helper = sample(pid: 101, responsible: 100, name: "Code Helper", path: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", cpu: 0.5)
        // A shell started by VS Code's terminal: no bundle of its own, but VS Code is responsible.
        let shell = sample(pid: 102, responsible: 100, name: "zsh", path: "/bin/zsh", cpu: 0.1)
        let daemon = sample(pid: 50, responsible: 50, name: "mds", path: "/System/Library/Frameworks/CoreServices.framework/mds", cpu: 0.3)
        let tool = sample(pid: 200, responsible: 200, name: "node", path: "/opt/homebrew/bin/node", cpu: 0.05)

        let groups = AppGrouper.group([app, helper, shell, daemon, tool])
        let code = groups.first { $0.name == "Visual Studio Code" }
        #expect(code?.processes.count == 3)
        #expect(abs((code?.cpu ?? 0) - 0.8) < 0.0001)
        #expect(groups.first { $0.kind == .system }?.processes.map(\.pid) == [50])
        #expect(groups.first { $0.kind == .command }?.name == "node")
        #expect(groups.first?.name == "Visual Studio Code", "sorted by CPU, busiest first")
    }

    private func sample(pid: Int32, responsible: Int32, name: String, path: String?, cpu: Double) -> ProcessSample {
        ProcessSample(pid: pid, ppid: 1, responsiblePid: responsible, uid: 501, name: name, path: path,
                      cpu: cpu, memory: 1_000_000, power: 0, diskReadRate: 0, diskWriteRate: 0, restricted: false)
    }
}

@Suite struct LiveSamplerTests {
    @Test func cpuIsAFraction() throws {
        let sampler = CPUSampler()
        _ = sampler.sample()
        Thread.sleep(forTimeInterval: 0.2)
        let snapshot = try #require(sampler.sample())
        #expect(!snapshot.perCore.isEmpty)
        #expect((0...1).contains(snapshot.total))
        #expect(snapshot.perCore.allSatisfy { (0...1).contains($0) })
    }

    @Test func memoryAddsUp() throws {
        let memory = try #require(MemorySampler.sample())
        #expect(memory.total > 0)
        #expect(memory.used > 0)
        #expect(memory.used <= memory.total)
    }

    @Test func findsOwnProcessWithUsage() throws {
        let sampler = ProcessSampler()
        _ = sampler.sample()
        // Burn a little CPU so the second sample has something to measure.
        var x = 0.0
        for i in 0..<3_000_000 { x += sin(Double(i)) }
        #expect(x.isFinite)
        let me = try #require(sampler.sample().first { $0.pid == getpid() })
        #expect(!me.restricted)
        #expect(me.memory > 0)
        #expect(me.cpu > 0)
    }
}
