import Darwin
import Foundation

public struct NetworkSnapshot: Sendable, Codable, Equatable {
    /// Bytes per second across all interfaces except loopback.
    public var receiveRate: Double
    public var sendRate: Double
    public var totalReceived: UInt64
    public var totalSent: UInt64

    public static let zero = NetworkSnapshot(receiveRate: 0, sendRate: 0, totalReceived: 0, totalSent: 0)
}

/// Whole-machine network throughput from the kernel's 64-bit interface counters.
public final class NetworkSampler {
    private var previous: (received: UInt64, sent: UInt64, time: UInt64)?

    public init() {}

    public func sample() -> NetworkSnapshot {
        guard let totals = Self.interfaceTotals() else { return .zero }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        defer { previous = (totals.received, totals.sent, now) }
        guard let before = previous, now > before.time else {
            return NetworkSnapshot(receiveRate: 0, sendRate: 0, totalReceived: totals.received, totalSent: totals.sent)
        }
        let seconds = Double(now - before.time) / 1e9
        return NetworkSnapshot(
            receiveRate: totals.received >= before.received ? Double(totals.received - before.received) / seconds : 0,
            sendRate: totals.sent >= before.sent ? Double(totals.sent - before.sent) / seconds : 0,
            totalReceived: totals.received,
            totalSent: totals.sent)
    }

    static func interfaceTotals() -> (received: UInt64, sent: UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }

        var received: UInt64 = 0, sent: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2,
                   offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if message.ifm_flags & IFF_LOOPBACK == 0 {
                        received &+= message.ifm_data.ifi_ibytes
                        sent &+= message.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return (received, sent)
    }
}

/// Per-process network use, read from `nettop` (the only public route; it takes ~15 ms).
public final class ProcessNetworkSampler {
    private var previous: [Int32: (received: UInt64, sent: UInt64)] = [:]
    private var previousTime: UInt64?

    public init() {}

    /// Bytes per second received and sent, by PID, since the previous call.
    public func sample() -> [Int32: (receiveRate: Double, sendRate: Double)] {
        guard let output = Self.runNettop() else { return [:] }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let seconds = previousTime.map { Double(now - $0) / 1e9 } ?? 0
        previousTime = now

        let current = Self.parse(output)
        var rates: [Int32: (Double, Double)] = [:]
        if seconds > 0 {
            for (pid, totals) in current {
                guard let before = previous[pid] else { continue }
                let receive = totals.received >= before.received ? Double(totals.received - before.received) / seconds : 0
                let send = totals.sent >= before.sent ? Double(totals.sent - before.sent) / seconds : 0
                if receive > 0 || send > 0 { rates[pid] = (receive, send) }
            }
        }
        previous = current
        return rates
    }

    /// Lines look like `Safari.1234,5678,910,` after a header line.
    static func parse(_ output: String) -> [Int32: (received: UInt64, sent: UInt64)] {
        var result: [Int32: (UInt64, UInt64)] = [:]
        for line in output.split(separator: "\n").dropFirst() {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3,
                  let dot = fields[0].lastIndex(of: "."),
                  let pid = Int32(fields[0][fields[0].index(after: dot)...]),
                  let received = UInt64(fields[1]),
                  let sent = UInt64(fields[2]) else { continue }
            let existing = result[pid] ?? (0, 0)
            result[pid] = (existing.0 + received, existing.1 + sent)
        }
        return result
    }

    private static func runNettop() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
