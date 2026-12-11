import CoreAudio
import Foundation
import IOKit

// MARK: - Audio activity

/// A process that is playing sound or recording from a microphone right now.
public struct AudioUser: Sendable, Identifiable, Equatable {
    public var pid: Int32
    public var name: String
    public var playing: Bool
    public var recording: Bool
    public var id: Int32 { pid }
}

public enum AudioActivity {
    /// Uses Core Audio's process objects (macOS 14+). Reads only; nothing is captured.
    public static func users() -> [AudioUser] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }

        var users: [AudioUser] = []
        for object in objects {
            let playing: UInt32 = read(object, kAudioProcessPropertyIsRunningOutput, 0)
            let recording: UInt32 = read(object, kAudioProcessPropertyIsRunningInput, 0)
            guard playing != 0 || recording != 0 else { continue }
            let pid: pid_t = read(object, kAudioProcessPropertyPID, -1)
            guard pid > 0 else { continue }
            var name = "Process \(pid)"
            if let path = executablePath(of: pid) {
                name = AppGrouper.appBundlePath(for: path).map { AppGrouper.displayName(forBundle: $0) }
                    ?? (path as NSString).lastPathComponent
            }
            users.append(AudioUser(pid: pid, name: name, playing: playing != 0, recording: recording != 0))
        }
        return users.sorted { ($0.recording ? 0 : 1, $0.name) < ($1.recording ? 0 : 1, $1.name) }
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T) -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : fallback
    }
}

// MARK: - Bluetooth batteries

public struct DeviceBattery: Sendable, Identifiable, Equatable, Codable {
    public var name: String
    public var kind: String
    /// Named levels from 0 to 1: "Main", or "Left", "Right" and "Case" for earbuds.
    public var levels: [String: Double]
    public var id: String { name }
    public var lowest: Double? { levels.values.min() }
}

public enum BluetoothBatteries {
    /// Connected devices that report a battery level. Reads `system_profiler` (AirPods, headphones)
    /// and the IORegistry (Magic Keyboard, Mouse, Trackpad). Takes about a tenth of a second.
    public static func devices() -> [DeviceBattery] {
        var result: [String: DeviceBattery] = [:]
        for device in fromRegistry() { result[device.name] = device }
        for device in fromSystemProfiler() { result[device.name] = device }
        return result.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func fromRegistry() -> [DeviceBattery] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"),
                                           &iterator) == kIOReturnSuccess else { return [] }
        defer { IOObjectRelease(iterator) }
        var devices: [DeviceBattery] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let percent = IORegistryEntryCreateCFProperty(service, "BatteryPercent" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? Int,
                  let name = IORegistryEntryCreateCFProperty(service, "Product" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String else { continue }
            devices.append(DeviceBattery(name: name, kind: kind(forName: name), levels: ["Main": Double(percent) / 100]))
        }
        return devices
    }

    static func fromSystemProfiler() -> [DeviceBattery] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "basic"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(data)
    }

    static func parse(_ data: Data) -> [DeviceBattery] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = json["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        let keys = ["device_batteryLevelMain": "Main", "device_batteryLevelLeft": "Left",
                    "device_batteryLevelRight": "Right", "device_batteryLevelCase": "Case",
                    "device_batteryLevel": "Main"]
        var devices: [DeviceBattery] = []
        for controller in controllers {
            for entry in controller["device_connected"] as? [[String: Any]] ?? [] {
                for (name, value) in entry {
                    guard let info = value as? [String: Any] else { continue }
                    var levels: [String: Double] = [:]
                    for (key, label) in keys {
                        if let text = info[key] as? String, let number = Double(text.filter(\.isNumber)) {
                            levels[label] = number / 100
                        }
                    }
                    guard !levels.isEmpty else { continue }
                    let kind = (info["device_minorType"] as? String) ?? kind(forName: name)
                    devices.append(DeviceBattery(name: name, kind: kind, levels: levels))
                }
            }
        }
        return devices
    }

    static func kind(forName name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("keyboard") { return "Keyboard" }
        if lower.contains("mouse") { return "Mouse" }
        if lower.contains("trackpad") { return "Trackpad" }
        if lower.contains("airpods") || lower.contains("beats") || lower.contains("buds") { return "Headphones" }
        return "Device"
    }
}
