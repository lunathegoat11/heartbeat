import Darwin

/// Whole-machine CPU load, as fractions of total capacity (0...1).
public struct CPUSnapshot: Sendable, Codable, Equatable {
    public var user: Double
    public var system: Double
    public var perCore: [Double]

    public var total: Double { user + system }

    public init(user: Double, system: Double, perCore: [Double]) {
        self.user = user
        self.system = system
        self.perCore = perCore
    }
}

/// Reads per-core tick counters and reports load since the previous call.
/// The first call reports the average since boot.
public final class CPUSampler {
    private struct Ticks {
        var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
        static let zero = Ticks(user: 0, system: 0, idle: 0, nice: 0)
    }

    private var previous: [Ticks] = []
    private let host = mach_host_self()

    public init() {}

    public func sample() -> CPUSnapshot? {
        var cpuCount: natural_t = 0
        var infoArray: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &infoArray, &infoCount) == KERN_SUCCESS,
              let info = infoArray else { return nil }
        defer {
            vm_deallocate(mach_task_self_,
                          vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        let stride = Int(CPU_STATE_MAX)
        var current: [Ticks] = []
        current.reserveCapacity(Int(cpuCount))
        for core in 0..<Int(cpuCount) {
            func ticks(_ state: Int32) -> UInt32 { UInt32(bitPattern: info[core * stride + Int(state)]) }
            current.append(Ticks(user: ticks(CPU_STATE_USER),
                                 system: ticks(CPU_STATE_SYSTEM),
                                 idle: ticks(CPU_STATE_IDLE),
                                 nice: ticks(CPU_STATE_NICE)))
        }

        let base = previous.count == current.count ? previous : Array(repeating: .zero, count: current.count)
        previous = current

        var perCore: [Double] = []
        var userSum = 0.0, systemSum = 0.0, allSum = 0.0
        for (now, before) in zip(current, base) {
            // Counters are 32-bit and can wrap, so subtract with overflow.
            let user = Double(now.user &- before.user) + Double(now.nice &- before.nice)
            let system = Double(now.system &- before.system)
            let idle = Double(now.idle &- before.idle)
            let all = user + system + idle
            perCore.append(all > 0 ? (user + system) / all : 0)
            userSum += user
            systemSum += system
            allSum += all
        }
        guard allSum > 0 else { return CPUSnapshot(user: 0, system: 0, perCore: perCore) }
        return CPUSnapshot(user: userSum / allSum, system: systemSum / allSum, perCore: perCore)
    }
}
