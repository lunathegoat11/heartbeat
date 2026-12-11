import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

// MARK: - Disk

public struct VolumeInfo: Sendable, Codable, Identifiable, Equatable {
    public var path: String
    public var name: String
    public var total: UInt64
    public var available: UInt64
    public var isInternal: Bool
    public var id: String { path }
    public var usedFraction: Double { total > 0 ? Double(total - min(available, total)) / Double(total) : 0 }
}

public struct DiskSnapshot: Sendable, Codable, Equatable {
    public var readRate: Double
    public var writeRate: Double
    public var volumes: [VolumeInfo]

    public static let zero = DiskSnapshot(readRate: 0, writeRate: 0, volumes: [])
    /// The startup disk is nearly full (under 10% free).
    public var nearlyFull: Bool { volumes.first.map { $0.usedFraction > 0.9 } ?? false }
}

public final class DiskSampler {
    private var previous: (read: UInt64, written: UInt64, time: UInt64)?
    private var cachedVolumes: [VolumeInfo] = []
    private var volumesReadAt: UInt64 = 0

    public init() {}

    public func sample() -> DiskSnapshot {
        let totals = Self.blockStorageTotals()
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var readRate = 0.0, writeRate = 0.0
        if let before = previous, now > before.time {
            let seconds = Double(now - before.time) / 1e9
            readRate = totals.read >= before.read ? Double(totals.read - before.read) / seconds : 0
            writeRate = totals.written >= before.written ? Double(totals.written - before.written) / seconds : 0
        }
        previous = (totals.read, totals.written, now)

        // Free space changes slowly; read it every 30 seconds.
        if cachedVolumes.isEmpty || now - volumesReadAt > 30_000_000_000 {
            cachedVolumes = Self.volumes()
            volumesReadAt = now
        }
        return DiskSnapshot(readRate: readRate, writeRate: writeRate, volumes: cachedVolumes)
    }

    static func blockStorageTotals() -> (read: UInt64, written: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, written: UInt64 = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            read &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            written &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (read, written)
    }

    static func volumes() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let total = values.volumeTotalCapacity, total > 0 else { return nil }
            return VolumeInfo(path: url.path,
                              name: values.volumeName ?? url.lastPathComponent,
                              total: UInt64(total),
                              available: UInt64(max(values.volumeAvailableCapacityForImportantUsage ?? 0, 0)),
                              isInternal: values.volumeIsInternal ?? false)
        }
        .sorted { ($0.path == "/" ? 0 : 1, $0.name) < ($1.path == "/" ? 0 : 1, $1.name) }
    }
}

// MARK: - GPU

public struct GPUSnapshot: Sendable, Codable, Equatable {
    /// 0...1
    public var utilization: Double
    public var memoryInUse: UInt64
    public var name: String

    public static let none = GPUSnapshot(utilization: 0, memoryInUse: 0, name: "")
}

public enum GPUSampler {
    public static func sample() -> GPUSnapshot? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var best: GPUSnapshot?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            let utilization = ((stats["Device Utilization %"] as? NSNumber)?.doubleValue ?? 0) / 100
            let memory = (stats["In use system memory"] as? NSNumber)?.uint64Value
                ?? (stats["vramUsedBytes"] as? NSNumber)?.uint64Value ?? 0
            let name = (IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String) ?? "GPU"
            let snapshot = GPUSnapshot(utilization: min(max(utilization, 0), 1), memoryInUse: memory, name: name)
            if best == nil || snapshot.utilization > best!.utilization { best = snapshot }
        }
        return best
    }
}

// MARK: - Battery

public struct SleepBlocker: Sendable, Codable, Identifiable, Equatable {
    public var pid: Int32
    public var processName: String
    public var reason: String
    public var kind: String
    public var id: String { "\(pid)-\(kind)-\(reason)" }
}

public struct BatterySnapshot: Sendable, Codable, Equatable {
    public var hasBattery: Bool
    /// 0...1
    public var charge: Double
    public var isCharging: Bool
    public var onExternalPower: Bool
    public var minutesRemaining: Int?
    public var cycleCount: Int?
    /// Full-charge capacity as a fraction of the design capacity.
    public var health: Double?
    /// Watts flowing out of (positive) or into (negative) the battery.
    public var power: Double?
    public var temperatureCelsius: Double?
    public var sleepBlockers: [SleepBlocker]

    public static let none = BatterySnapshot(hasBattery: false, charge: 0, isCharging: false, onExternalPower: true,
                                             minutesRemaining: nil, cycleCount: nil, health: nil, power: nil,
                                             temperatureCelsius: nil, sleepBlockers: [])
    /// Battery is at 20% or less and not charging.
    public var low: Bool { hasBattery && !onExternalPower && charge <= 0.2 }
}

public enum BatterySampler {
    public static func sample() -> BatterySnapshot {
        var snapshot = BatterySnapshot.none
        snapshot.sleepBlockers = sleepBlockers()

        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
                snapshot.hasBattery = true
                let current = (description[kIOPSCurrentCapacityKey] as? Int) ?? 0
                let maximum = max((description[kIOPSMaxCapacityKey] as? Int) ?? 100, 1)
                snapshot.charge = Double(current) / Double(maximum)
                snapshot.isCharging = (description[kIOPSIsChargingKey] as? Bool) ?? false
                snapshot.onExternalPower = (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
                if let minutes = description[kIOPSTimeToEmptyKey] as? Int, minutes > 0, !snapshot.onExternalPower {
                    snapshot.minutesRemaining = minutes
                } else if let minutes = description[kIOPSTimeToFullChargeKey] as? Int, minutes > 0, snapshot.isCharging {
                    snapshot.minutesRemaining = minutes
                }
            }
        }
        guard snapshot.hasBattery else { return snapshot }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return snapshot }
        defer { IOObjectRelease(service) }
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any] else { return snapshot }

        func int(_ key: String, in dictionary: [String: Any]) -> Int? { (dictionary[key] as? NSNumber)?.intValue }
        let data = properties["BatteryData"] as? [String: Any] ?? [:]

        snapshot.cycleCount = int("CycleCount", in: properties)
        let design = int("DesignCapacity", in: properties) ?? int("DesignCapacity", in: data)
        let full = int("NominalChargeCapacity", in: properties) ?? int("NominalChargeCapacity", in: data)
            ?? int("AppleRawMaxCapacity", in: properties)
        if let design, let full, design > 0 { snapshot.health = min(Double(full) / Double(design), 1.2) }
        if let millivolts = int("Voltage", in: properties),
           let milliamps = int("InstantAmperage", in: properties) ?? int("Amperage", in: properties), milliamps != 0 {
            snapshot.power = -Double(millivolts) * Double(milliamps) / 1_000_000
        }
        if let centi = int("Temperature", in: properties) ?? int("VirtualTemperature", in: properties) {
            snapshot.temperatureCelsius = Double(centi) / 100
        }
        return snapshot
    }

    /// Apps holding power assertions that keep the Mac (or its display) awake.
    static func sleepBlockers() -> [SleepBlocker] {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let byProcess = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        let keepsAwake: Set<String> = ["PreventUserIdleSystemSleep", "PreventUserIdleDisplaySleep",
                                       "PreventSystemSleep", "NoIdleSleepAssertion", "NoDisplaySleepAssertion"]
        var blockers: [SleepBlocker] = []
        for (pid, assertions) in byProcess {
            for assertion in assertions {
                guard let kind = assertion["AssertType"] as? String, keepsAwake.contains(kind) else { continue }
                let name = (assertion["Process Name"] as? String)
                    ?? Self.processName(pid.int32Value)
                blockers.append(SleepBlocker(pid: pid.int32Value,
                                             processName: name,
                                             reason: (assertion["AssertName"] as? String) ?? "",
                                             kind: kind.contains("Display") ? "Keeps the display on" : "Keeps the Mac awake"))
            }
        }
        return blockers.sorted { $0.processName < $1.processName }
    }

    private static func processName(_ pid: Int32) -> String {
        var info = proc_bsdinfo()
        _ = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        return ProcessSampler.string(fromTuple: info.pbi_comm)
    }
}
