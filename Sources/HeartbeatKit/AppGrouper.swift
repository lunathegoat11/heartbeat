import Foundation

/// Every process that belongs to one app, summed into one row.
public struct AppGroup: Sendable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        /// A `.app` bundle, with its helpers and XPC services folded in.
        case app
        /// A command-line program with no app around it.
        case command
        /// macOS's own daemons and the kernel.
        case system
    }

    public var id: String
    public var name: String
    public var kind: Kind
    public var bundlePath: String?
    public var processes: [ProcessSample]
    public var cpu: Double
    public var memory: UInt64
    public var power: Double
    public var diskReadRate: Double
    public var diskWriteRate: Double
    public var networkReceiveRate: Double = 0
    public var networkSendRate: Double = 0
}

public enum AppGrouper {
    static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"]

    /// macOS processes worth their own row instead of hiding inside "macOS".
    static let notableSystemProcesses: [String: String] = [
        "kernel_task": "kernel_task",
        "WindowServer": "WindowServer",
        "mds": "Spotlight", "mds_stores": "Spotlight", "mdworker": "Spotlight",
        "mdworker_shared": "Spotlight", "mdsync": "Spotlight", "corespotlightd": "Spotlight",
        "backupd": "Time Machine", "backupd-helper": "Time Machine",
        "cloudd": "iCloud", "bird": "iCloud", "fileproviderd": "iCloud",
        "photoanalysisd": "Photos analysis", "mediaanalysisd": "Photos analysis",
        "softwareupdated": "Software Update",
        "coreaudiod": "Core Audio",
        "launchd": "launchd",
    ]

    /// The outermost `.app` bundle in a path, so nested helper apps roll up to their parent.
    /// `/Applications/Google Chrome.app/Contents/Frameworks/…/Google Chrome Helper.app/…`
    /// gives `/Applications/Google Chrome.app`.
    public static func appBundlePath(for path: String) -> String? {
        var components: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: false) {
            components.append(String(component))
            if component.hasSuffix(".app") {
                return components.joined(separator: "/")
            }
        }
        return nil
    }

    public static func displayName(forBundle path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.hasSuffix(".app") ? String(last.dropLast(4)) : last
    }

    static func isSystem(_ process: ProcessSample) -> Bool {
        guard let path = process.path else { return true }
        return systemPrefixes.contains { path.hasPrefix($0) }
    }

    /// Which group a process belongs to: its responsible app first, then its own bundle,
    /// then macOS, then its own command name.
    public static func key(for process: ProcessSample, responsible: ProcessSample?) -> (id: String, name: String, kind: AppGroup.Kind, bundle: String?) {
        for candidate in [responsible?.path, process.path].compactMap({ $0 }) {
            if let bundle = appBundlePath(for: candidate) {
                return ("app:" + bundle, displayName(forBundle: bundle), .app, bundle)
            }
        }
        if isSystem(process) {
            if let notable = notableSystemProcesses[process.name] {
                return ("system:" + notable, notable, .system, nil)
            }
            return ("system", "macOS", .system, nil)
        }
        return ("cmd:" + process.name, process.name, .command, nil)
    }

    public static func group(_ processes: [ProcessSample]) -> [AppGroup] {
        var byPid: [Int32: ProcessSample] = [:]
        for process in processes { byPid[process.pid] = process }

        var groups: [String: AppGroup] = [:]
        for process in processes {
            let responsible = process.responsiblePid != process.pid ? byPid[process.responsiblePid] : nil
            let key = key(for: process, responsible: responsible)
            var group = groups[key.id] ?? AppGroup(id: key.id, name: key.name, kind: key.kind, bundlePath: key.bundle,
                                                   processes: [], cpu: 0, memory: 0, power: 0,
                                                   diskReadRate: 0, diskWriteRate: 0)
            group.processes.append(process)
            group.cpu += process.cpu
            group.memory += process.memory
            group.power += process.power
            group.diskReadRate += process.diskReadRate
            group.diskWriteRate += process.diskWriteRate
            group.networkReceiveRate += process.networkReceiveRate
            group.networkSendRate += process.networkSendRate
            groups[key.id] = group
        }

        return groups.values
            .map { group in
                var sorted = group
                sorted.processes.sort { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.memory > $1.memory }
                return sorted
            }
            .sorted { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.memory > $1.memory }
    }
}
