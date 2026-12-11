import Darwin
import Foundation
import Security

public struct CodeSignature: Sendable, Equatable {
    public var identifier: String?
    public var teamID: String?
    public var isValid: Bool
    public var isAppleSigned: Bool
    public var isAdHoc: Bool
    public var hardenedRuntime: Bool
    public var sandboxed: Bool
}

public struct ListeningPort: Sendable, Equatable, Identifiable {
    public var proto: String
    public var port: UInt16
    public var id: String { "\(proto)/\(port)" }
}

/// Everything about one process that's too slow to read every few seconds.
public struct ProcessDetails: Sendable {
    public var pid: Int32
    public var name: String
    public var path: String?
    public var parentPid: Int32
    public var parentName: String?
    public var user: String
    public var arguments: [String]
    public var workingDirectory: String?
    public var startTime: Date?
    public var userTime: TimeInterval
    public var systemTime: TimeInterval
    public var memory: UInt64
    public var peakMemory: UInt64
    public var threads: Int?
    public var signature: CodeSignature?
    public var openFiles: [String]
    public var listeningPorts: [ListeningPort]
    public var connectionCount: Int
    /// Some details are only readable for your own processes.
    public var restricted: Bool
}

public enum ProcessInspector {
    public static func details(for pid: Int32) -> ProcessDetails? {
        var bsd = proc_bsdinfo()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize else { return nil }

        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let path = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 ? String(cString: pathBuffer) : nil
        let name = path.map { ($0 as NSString).lastPathComponent } ?? ProcessSampler.string(fromTuple: bsd.pbi_comm)

        var parentName: String?
        var parent = proc_bsdinfo()
        if proc_pidinfo(Int32(bitPattern: bsd.pbi_ppid), PROC_PIDTBSDINFO, 0, &parent, bsdSize) == bsdSize {
            parentName = ProcessSampler.string(fromTuple: parent.pbi_comm)
        }

        var details = ProcessDetails(
            pid: pid, name: name, path: path,
            parentPid: Int32(bitPattern: bsd.pbi_ppid), parentName: parentName,
            user: getpwuid(bsd.pbi_uid).map { String(cString: $0.pointee.pw_name) } ?? "\(bsd.pbi_uid)",
            arguments: arguments(of: pid),
            workingDirectory: workingDirectory(of: pid),
            startTime: Date(timeIntervalSince1970: TimeInterval(bsd.pbi_start_tvsec)),
            userTime: 0, systemTime: 0, memory: 0, peakMemory: 0, threads: nil,
            signature: path.map { signature(forPath: AppGrouper.appBundlePath(for: $0) ?? $0) },
            openFiles: [], listeningPorts: [], connectionCount: 0, restricted: false)

        var usage = rusage_info_v6()
        let usageResult = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        if usageResult == 0 {
            details.userTime = Double(Timebase.nanos(usage.ri_user_time)) / 1e9
            details.systemTime = Double(Timebase.nanos(usage.ri_system_time)) / 1e9
            details.memory = usage.ri_phys_footprint
            details.peakMemory = usage.ri_lifetime_max_phys_footprint
        } else {
            details.restricted = true
        }
        var task = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize {
            details.threads = Int(task.pti_threadnum)
        }

        readDescriptors(of: pid, into: &details)
        return details
    }

    // MARK: Pieces

    /// The command line, via KERN_PROCARGS2 (only for processes you own).
    static func arguments(of pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argMax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argMax, &size, nil, 0) == 0, argMax > 0 else { return [] }

        var buffer = [UInt8](repeating: 0, count: Int(argMax))
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }

        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size && buffer[index] != 0 { index += 1 }   // executable path
        while index < size && buffer[index] == 0 { index += 1 }   // padding
        var arguments: [String] = []
        while arguments.count < argc && index < size {
            let start = index
            while index < size && buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }

    static func workingDirectory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = ProcessSampler.string(fromTuple: info.pvi_cdir.vip_path)
        return path.isEmpty ? nil : path
    }

    static func readDescriptors(of pid: Int32, into details: inout ProcessDetails) {
        guard let info = Descriptors.read(pid) else { return }
        details.openFiles = info.files
        details.connectionCount = info.connections
        var seen = Set<String>()
        details.listeningPorts = info.listening
            .map { ListeningPort(proto: $0.proto, port: $0.port) }
            .filter { seen.insert($0.id).inserted }
    }

    public static func signature(forPath path: String) -> CodeSignature {
        var result = CodeSignature(identifier: nil, teamID: nil, isValid: false, isAppleSigned: false,
                                   isAdHoc: false, hardenedRuntime: false, sandboxed: false)
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else { return result }

        result.isValid = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil) == errSecSuccess

        var unmanaged: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &unmanaged) == errSecSuccess,
              let info = unmanaged as? [String: Any] else { return result }
        result.identifier = info[kSecCodeInfoIdentifier as String] as? String
        result.teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        result.hardenedRuntime = flags & 0x10000 != 0
        result.isAdHoc = flags & 0x2 != 0
        if let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] {
            result.sandboxed = entitlements["com.apple.security.app-sandbox"] as? Bool ?? false
        }

        var requirement: SecRequirement?
        if SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess, let requirement {
            result.isAppleSigned = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
        }
        return result
    }
}
