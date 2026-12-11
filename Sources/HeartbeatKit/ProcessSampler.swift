import Darwin
import Foundation

/// One process at one moment. Rates are measured since the previous sample.
public struct ProcessSample: Sendable, Codable, Identifiable, Hashable {
    public var pid: Int32
    public var ppid: Int32
    /// The process macOS holds responsible for this one (e.g. Chrome for its helpers).
    public var responsiblePid: Int32
    public var uid: UInt32
    public var name: String
    public var path: String?
    /// CPU use where 1.0 is one full core (Activity Monitor's convention).
    public var cpu: Double
    /// Physical footprint in bytes.
    public var memory: UInt64
    /// Estimated power in watts, from the energy macOS attributes to the process.
    public var power: Double
    public var diskReadRate: Double
    public var diskWriteRate: Double
    /// Bytes per second; only measured while Heartbeat's window is open.
    public var networkReceiveRate: Double = 0
    public var networkSendRate: Double = 0
    public var peakMemory: UInt64 = 0
    public var startTime: Date?
    /// True when macOS would not let us read this process's usage (other users' processes).
    public var restricted: Bool

    public var id: Int32 { pid }
}

public final class ProcessSampler {
    private struct Counters {
        var cpuNanos: UInt64
        var energyNJ: UInt64
        var diskRead: UInt64
        var diskWrite: UInt64
    }

    private struct Identity {
        var start: UInt64
        var path: String?
        var name: String
        var responsible: Int32
    }

    private var previous: [Int32: Counters] = [:]
    private var previousTime: UInt64?
    /// Path, name and owner don't change while a process lives, so look them up once.
    private var identities: [Int32: Identity] = [:]

    public init() {}

    public func sample() -> [ProcessSample] {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let elapsed = previousTime.map { Double(now &- $0) / 1e9 } ?? 0
        previousTime = now

        var next: [Int32: Counters] = [:]
        var samples: [ProcessSample] = []
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        var seen: [Int32: Identity] = [:]

        for pid in Self.allPids() {
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize else { continue }

            let start = bsd.pbi_start_tvsec &* 1_000_000 &+ bsd.pbi_start_tvusec
            let identity: Identity
            if let known = identities[pid], known.start == start {
                identity = known
            } else {
                let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
                let path = pathLength > 0 ? String(cString: pathBuffer) : nil
                var name = path.map { ($0 as NSString).lastPathComponent } ?? ""
                if name.isEmpty { name = Self.string(fromTuple: bsd.pbi_name) }
                if name.isEmpty { name = Self.string(fromTuple: bsd.pbi_comm) }
                if name.isEmpty { name = pid == 0 ? "kernel_task" : "pid \(pid)" }
                identity = Identity(start: start, path: path, name: name,
                                    responsible: Responsibility.responsiblePid(for: pid))
            }
            seen[pid] = identity
            let path = identity.path
            let name = identity.name

            var counters: Counters?
            var memory: UInt64 = 0
            var peak: UInt64 = 0

            var usage = rusage_info_v6()
            let usageResult = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            if usageResult == 0 {
                counters = Counters(cpuNanos: Timebase.nanos(usage.ri_user_time &+ usage.ri_system_time),
                                    energyNJ: usage.ri_energy_nj,
                                    diskRead: usage.ri_diskio_bytesread,
                                    diskWrite: usage.ri_diskio_byteswritten)
                memory = usage.ri_phys_footprint
                peak = usage.ri_lifetime_max_phys_footprint
            } else {
                var task = proc_taskinfo()
                let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
                if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize {
                    counters = Counters(cpuNanos: Timebase.nanos(task.pti_total_user &+ task.pti_total_system),
                                        energyNJ: 0, diskRead: 0, diskWrite: 0)
                    memory = task.pti_resident_size
                }
            }

            var cpu = 0.0, power = 0.0, readRate = 0.0, writeRate = 0.0
            if let current = counters {
                next[pid] = current
                if let before = previous[pid], elapsed > 0 {
                    cpu = Self.rate(current.cpuNanos, before.cpuNanos, elapsed) / 1e9
                    power = Self.rate(current.energyNJ, before.energyNJ, elapsed) / 1e9
                    readRate = Self.rate(current.diskRead, before.diskRead, elapsed)
                    writeRate = Self.rate(current.diskWrite, before.diskWrite, elapsed)
                }
            }

            samples.append(ProcessSample(
                pid: pid,
                ppid: Int32(bitPattern: bsd.pbi_ppid),
                responsiblePid: identity.responsible,
                uid: bsd.pbi_uid,
                name: name,
                path: path,
                cpu: cpu,
                memory: memory,
                power: power,
                diskReadRate: readRate,
                diskWriteRate: writeRate,
                peakMemory: peak,
                startTime: Date(timeIntervalSince1970: TimeInterval(bsd.pbi_start_tvsec)),
                restricted: counters == nil
            ))
        }

        previous = next
        identities = seen
        return samples
    }

    private static func rate(_ now: UInt64, _ before: UInt64, _ seconds: Double) -> Double {
        now >= before ? Double(now - before) / seconds : 0
    }

    static func allPids() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) * 2)
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Int(count)))
    }

    static func string<T>(fromTuple tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

enum Timebase {
    private static let ratio: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(info.denom, 1)))
    }()

    /// Converts Mach absolute-time ticks to nanoseconds (they differ on Apple silicon).
    static func nanos(_ ticks: UInt64) -> UInt64 {
        ticks.multipliedReportingOverflow(by: ratio.numer).partialValue / ratio.denom
    }
}

/// Wraps the private `responsibility_get_pid_responsible_for_pid`, looked up at
/// runtime so a future macOS that removes it only loses grouping, not the app.
enum Responsibility {
    private typealias Function = @convention(c) (pid_t) -> pid_t

    private static let function: Function? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(rtldDefault, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: Function.self)
    }()

    static func responsiblePid(for pid: Int32) -> Int32 {
        guard let function, pid > 0 else { return pid }
        let responsible = function(pid)
        return responsible > 0 ? responsible : pid
    }
}
