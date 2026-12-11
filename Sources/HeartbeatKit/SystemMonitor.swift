import Foundation

public struct SystemSnapshot: Sendable {
    public var date: Date
    public var cpu: CPUSnapshot
    public var memory: MemorySnapshot
    public var network: NetworkSnapshot
    public var disk: DiskSnapshot
    public var gpu: GPUSnapshot?
    public var battery: BatterySnapshot
    public var processes: [ProcessSample]
    public var apps: [AppGroup]
    /// Whether per-app network figures were measured this time.
    public var hasProcessNetwork: Bool
    public var thermal: ThermalSnapshot = .empty
    public var fans: [FanReading] = []
    public var chipPower = ChipPowerSnapshot()

    /// CPU is busy enough that the menu bar should turn red.
    public var cpuStrained: Bool { cpu.total >= 0.9 }
    /// macOS itself reports memory pressure.
    public var memoryStrained: Bool { memory.pressure != .normal }
    public var gpuStrained: Bool { (gpu?.utilization ?? 0) >= 0.9 }
    /// Power used by every app together, in watts.
    public var appPower: Double { apps.reduce(0) { $0 + $1.power } }
}

/// Takes one full reading of the machine. Not thread-safe: call it from one queue.
public final class SystemMonitor: @unchecked Sendable {
    private let cpuSampler = CPUSampler()
    private let processSampler = ProcessSampler()
    private let networkSampler = NetworkSampler()
    private let processNetworkSampler = ProcessNetworkSampler()
    private let diskSampler = DiskSampler()
    private let temperatureSampler = TemperatureSampler()
    private let smc = SMC()
    private let chipPowerSampler = ChipPowerSampler()

    public init() {}

    /// - Parameter includeProcessNetwork: also measure network per app (runs `nettop`, ~15 ms).
    public func sample(includeProcessNetwork: Bool = false) -> SystemSnapshot {
        var processes = processSampler.sample()
        if includeProcessNetwork {
            let rates = processNetworkSampler.sample()
            for index in processes.indices {
                if let rate = rates[processes[index].pid] {
                    processes[index].networkReceiveRate = rate.receiveRate
                    processes[index].networkSendRate = rate.sendRate
                }
            }
        }
        var snapshot = SystemSnapshot(
            date: Date(),
            cpu: cpuSampler.sample() ?? CPUSnapshot(user: 0, system: 0, perCore: []),
            memory: MemorySampler.sample() ?? MemorySnapshot(total: 0, used: 0, app: 0, wired: 0, compressed: 0,
                                                             cached: 0, swapUsed: 0, pressure: .normal),
            network: networkSampler.sample(),
            disk: diskSampler.sample(),
            gpu: GPUSampler.sample(),
            battery: BatterySampler.sample(),
            processes: processes,
            apps: AppGrouper.group(processes),
            hasProcessNetwork: includeProcessNetwork
        )
        snapshot.thermal = temperatureSampler.sample()
        snapshot.fans = smc?.fans() ?? []
        snapshot.chipPower = chipPowerSampler.sample()
        return snapshot
    }
}

public enum Format {
    public static func percent(_ value: Double, decimals: Int = 0) -> String {
        String(format: "%.\(decimals)f%%", value * 100)
    }

    public static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
    }

    public static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond >= 1 else { return "–" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    public static func bits(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond >= 1 else { return "–" }
        let bits = bytesPerSecond * 8
        let units = ["bit/s", "Kbit/s", "Mbit/s", "Gbit/s"]
        var value = bits, unit = 0
        while value >= 1000 && unit < units.count - 1 { value /= 1000; unit += 1 }
        return String(format: unit == 0 ? "%.0f %@" : "%.1f %@", value, units[unit])
    }

    public static func duration(minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    public static func watts(_ value: Double) -> String {
        if value < 0.01 { return "–" }
        return String(format: value < 1 ? "%.2f W" : "%.1f W", value)
    }
}
