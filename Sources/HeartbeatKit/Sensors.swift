import Foundation
import IOKit

// MARK: - Temperatures

public struct TemperatureReading: Sendable, Identifiable, Equatable {
    public var name: String
    public var group: String
    public var celsius: Double
    public var id: String { name }
}

public struct ThermalSnapshot: Sendable, Equatable {
    /// Hottest chip sensor, in °C.
    public var chipHottest: Double?
    public var chipAverage: Double?
    public var ssd: Double?
    public var battery: Double?
    public var sensors: [TemperatureReading]
    /// macOS's own verdict: nominal, fair, serious or critical.
    public var state: String

    public static let empty = ThermalSnapshot(chipHottest: nil, chipAverage: nil, ssd: nil, battery: nil, sensors: [], state: "nominal")
    /// macOS is slowing the Mac down to cool it.
    public var throttling: Bool { state == "serious" || state == "critical" }
}

/// Reads Apple silicon temperature sensors through the HID event system (private API, loaded at run time).
public final class TemperatureSampler: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double

    private static let temperatureEvent: Int64 = 15
    private var services: [(name: String, service: AnyObject)] = []
    private var copyEvent: CopyEventFn?
    private var getFloat: GetFloatFn?

    public init() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let matchingSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let servicesSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let propertySym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let eventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let floatSym = dlsym(handle, "IOHIDEventGetFloatValue") else { return }
        let create = unsafeBitCast(createSym, to: CreateFn.self)
        let setMatching = unsafeBitCast(matchingSym, to: SetMatchingFn.self)
        let copyServices = unsafeBitCast(servicesSym, to: CopyServicesFn.self)
        let copyProperty = unsafeBitCast(propertySym, to: CopyPropertyFn.self)
        copyEvent = unsafeBitCast(eventSym, to: CopyEventFn.self)
        getFloat = unsafeBitCast(floatSym, to: GetFloatFn.self)

        guard let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        // Usage page 0xff00, usage 5: Apple's vendor-defined temperature sensors.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let list = copyServices(client)?.takeRetainedValue() as? [AnyObject] ?? []
        var counts: [String: Int] = [:]
        for service in list {
            var name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String ?? "Sensor"
            counts[name, default: 0] += 1
            if counts[name]! > 1 { name += " \(counts[name]!)" }
            services.append((name, service))
        }
        withExtendedLifetime(client) {}
        retainedClient = client
    }
    private var retainedClient: AnyObject?

    public var isAvailable: Bool { !services.isEmpty }

    public func sample() -> ThermalSnapshot {
        var readings: [TemperatureReading] = []
        if let copyEvent, let getFloat {
            for (name, service) in services {
                guard let event = copyEvent(service, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { continue }
                let value = getFloat(event, Int32(Self.temperatureEvent << 16))
                guard value > 1, value < 130, !name.hasSuffix("tcal") else { continue }
                readings.append(TemperatureReading(name: name, group: Self.group(for: name), celsius: value))
            }
        }
        func values(_ group: String) -> [Double] { readings.filter { $0.group == group }.map(\.celsius) }
        let chip = values("Chip")
        return ThermalSnapshot(
            chipHottest: chip.max(),
            chipAverage: chip.isEmpty ? nil : chip.reduce(0, +) / Double(chip.count),
            ssd: values("SSD").max(),
            battery: values("Battery").max(),
            sensors: readings.sorted { $0.group != $1.group ? $0.group < $1.group : $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            state: Self.thermalState())
    }

    static func group(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("tdie") || lower.contains("soc") || lower.contains("cpu") || lower.contains("gpu") { return "Chip" }
        if lower.contains("nand") || lower.contains("ssd") { return "SSD" }
        if lower.contains("battery") || lower.contains("gas gauge") { return "Battery" }
        return "Other"
    }

    static func thermalState() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "nominal"
        }
    }
}

// MARK: - Fans (SMC, read-only)

public struct FanReading: Sendable, Identifiable, Equatable {
    public var index: Int
    public var rpm: Double
    public var minimum: Double
    public var maximum: Double
    public var id: Int { index }
    public var fraction: Double { maximum > minimum ? min(max((rpm - minimum) / (maximum - minimum), 0), 1) : 0 }
}

/// Reads keys from the System Management Controller. Heartbeat only reads; it never changes fan speeds.
public final class SMC: @unchecked Sendable {
    private struct KeyData {
        var key: UInt32 = 0
        var versionMajor: UInt8 = 0, versionMinor: UInt8 = 0, versionBuild: UInt8 = 0, versionReserved: UInt8 = 0
        var versionRelease: UInt16 = 0
        var padVersion: UInt16 = 0 // the C limit struct is 4-byte aligned
        var limitVersion: UInt16 = 0, limitLength: UInt16 = 0
        var cpuLimit: UInt32 = 0, gpuLimit: UInt32 = 0, memoryLimit: UInt32 = 0
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        var padInfo1: UInt8 = 0, padInfo2: UInt8 = 0, padInfo3: UInt8 = 0 // key info is padded to 12 bytes
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var padCommand: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
            = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private var connection: io_connect_t = 0
    private let lock = NSLock()

    public init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
    }

    deinit { IOServiceClose(connection) }

    static func code(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func call(_ input: inout KeyData) -> KeyData? {
        var output = KeyData()
        var outputSize = MemoryLayout<KeyData>.stride
        let result = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<KeyData>.stride, &output, &outputSize)
        return result == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    /// Reads a key as a number, decoding the SMC's type (flt, fpe2, ui8, ui16, ui32, sp78).
    public func read(_ key: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        var info = KeyData()
        info.key = Self.code(key)
        info.command = 9 // get key info
        guard let described = call(&info), described.dataSize > 0 else { return nil }
        var request = KeyData()
        request.key = Self.code(key)
        request.dataSize = described.dataSize
        request.command = 5 // read key
        guard let answer = call(&request) else { return nil }
        let bytes = withUnsafeBytes(of: answer.bytes) { Array($0.prefix(Int(described.dataSize))) }
        let type = String(bytes: withUnsafeBytes(of: described.dataType.bigEndian) { Array($0) }, encoding: .ascii) ?? ""
        switch type {
        case "flt " where bytes.count >= 4:
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        case "fpe2" where bytes.count >= 2:
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case "sp78" where bytes.count >= 2:
            return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case "ui8 " where bytes.count >= 1:
            return Double(bytes[0])
        case "ui16" where bytes.count >= 2:
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case "ui32" where bytes.count >= 4:
            return Double(bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        default:
            return nil
        }
    }

    public func fans() -> [FanReading] {
        let count = Int(read("FNum") ?? 0)
        return (0..<min(count, 8)).compactMap { index in
            guard let rpm = read("F\(index)Ac") else { return nil }
            return FanReading(index: index, rpm: rpm,
                              minimum: read("F\(index)Mn") ?? 0, maximum: read("F\(index)Mx") ?? 0)
        }
    }
}

// MARK: - Chip power (IOReport)

public struct ChipPowerSnapshot: Sendable, Equatable {
    public var gpuWatts: Double?
    public var neuralEngineWatts: Double?
    public var dramWatts: Double?
    public var cpuWatts: Double?
}

/// Reads Apple silicon's energy counters through IOReport (private, loaded at run time).
/// Some macOS versions freeze some counters for apps without admin rights; frozen ones are reported as nil.
public final class ChipPowerSampler: @unchecked Sendable {
    private typealias CopyGroupFn = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias CreateSubscriptionFn = @convention(c) (UnsafeRawPointer?, CFMutableDictionary,
                                                              UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<AnyObject>?
    private typealias CreateSamplesFn = @convention(c) (AnyObject, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias StringFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?

    private var subscription: AnyObject?
    private var subscribed: CFMutableDictionary?
    private var createSamples: CreateSamplesFn?
    private var channelName: StringFn?
    private var unitLabel: StringFn?
    private var last: (date: Date, values: [String: Double])?
    /// Counters seen to change at least once; the rest may be frozen.
    private var moving: Set<String> = []
    private var firstSeen: [String: Double] = [:]
    private let lock = NSLock()

    static let wanted = ["CPU Energy", "GPU Energy", "ANE", "DRAM"]

    public init() {
        guard let handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW),
              let groupSym = dlsym(handle, "IOReportCopyChannelsInGroup"),
              let subscriptionSym = dlsym(handle, "IOReportCreateSubscription"),
              let samplesSym = dlsym(handle, "IOReportCreateSamples"),
              let nameSym = dlsym(handle, "IOReportChannelGetChannelName"),
              let unitSym = dlsym(handle, "IOReportChannelGetUnitLabel") else { return }
        let copyGroup = unsafeBitCast(groupSym, to: CopyGroupFn.self)
        let createSubscription = unsafeBitCast(subscriptionSym, to: CreateSubscriptionFn.self)
        createSamples = unsafeBitCast(samplesSym, to: CreateSamplesFn.self)
        channelName = unsafeBitCast(nameSym, to: StringFn.self)
        unitLabel = unsafeBitCast(unitSym, to: StringFn.self)
        guard let channels = copyGroup("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let mutable = CFDictionaryCreateMutableCopy(nil, 0, channels) else { return }
        var out: Unmanaged<CFMutableDictionary>?
        subscription = createSubscription(nil, mutable, &out, 0, nil)?.takeRetainedValue()
        subscribed = out?.takeRetainedValue()
    }

    /// Cumulative energy per counter, in joules.
    private func readCounters() -> [String: Double]? {
        guard let subscription, let subscribed, let createSamples, let channelName, let unitLabel,
              let sample = createSamples(subscription, subscribed, nil)?.takeRetainedValue(),
              let channels = (sample as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return nil }
        var result: [String: Double] = [:]
        for channel in channels {
            let dictionary = channel as CFDictionary
            guard let name = channelName(dictionary)?.takeUnretainedValue() as String?, Self.wanted.contains(name),
                  let raw = channel["RawElements"] as? Data, raw.count >= 40 else { continue }
            let value = raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 32, as: Int64.self) }
            let unit = unitLabel(dictionary)?.takeUnretainedValue() as String? ?? "mJ"
            let scale: Double = switch unit { case "nJ": 1e-9; case "uJ", "µJ": 1e-6; case "J": 1; default: 1e-3 }
            result[name] = Double(value) * scale
        }
        return result
    }

    public func sample() -> ChipPowerSnapshot {
        lock.lock(); defer { lock.unlock() }
        guard let now = readCounters() else { return ChipPowerSnapshot() }
        let date = Date()
        for (name, value) in now {
            if let first = firstSeen[name] {
                if value != first { moving.insert(name) }
            } else {
                firstSeen[name] = value
            }
        }
        defer { last = (date, now) }
        guard let last, date.timeIntervalSince(last.date) > 0.2 else { return ChipPowerSnapshot() }
        let seconds = date.timeIntervalSince(last.date)
        func watts(_ name: String) -> Double? {
            guard moving.contains(name), let a = last.values[name], let b = now[name], b >= a else { return nil }
            return (b - a) / seconds
        }
        // The Neural Engine is often idle, so its counter not moving proves nothing on its own:
        // trust it when the CPU counter (never idle) moves too.
        let cpu = watts("CPU Energy")
        let groupLive = moving.contains("CPU Energy")
        var ane = watts("ANE")
        if ane == nil && groupLive, let a = last.values["ANE"], let b = now["ANE"], b >= a { ane = (b - a) / seconds }
        return ChipPowerSnapshot(gpuWatts: watts("GPU Energy"), neuralEngineWatts: ane, dramWatts: watts("DRAM"), cpuWatts: cpu)
    }
}
