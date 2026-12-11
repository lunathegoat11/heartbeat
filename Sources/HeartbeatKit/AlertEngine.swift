import Foundation

public struct AlertRules: Sendable, Equatable {
    /// An app using at least this much CPU (1.0 = one full core)…
    public var cpuThreshold: Double = 0.9
    /// …for this long.
    public var cpuDuration: TimeInterval = 120
    /// An app whose memory grows by this many bytes…
    public var memoryGrowth: UInt64 = 1_500_000_000
    /// …within this window.
    public var memoryWindow: TimeInterval = 600
    /// Sustained disk or network use, in bytes per second, for `ioDuration`.
    public var diskRate: Double = 80_000_000
    public var networkRate: Double = 20_000_000
    public var ioDuration: TimeInterval = 60
    /// Don't repeat an alert about the same app for this long.
    public var cooldown: TimeInterval = 3_600

    public init() {}
}

public struct AlertEvent: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable { case cpu, memory, disk, network }

    public var id: String { "\(appID)|\(kind.rawValue)" }
    public var appID: String
    public var appName: String
    public var bundlePath: String?
    public var kind: Kind
    public var message: String
}

/// Watches app groups across samples and reports apps that stay busy.
/// System processes and Heartbeat itself are never reported.
public final class AlertEngine: @unchecked Sendable {
    private var busySince: [String: Date] = [:]
    private var memoryHistory: [String: [(date: Date, bytes: UInt64)]] = [:]
    private var lastFired: [String: Date] = [:]

    public init() {}

    public func evaluate(_ snapshot: SystemSnapshot, rules: AlertRules) -> [AlertEvent] {
        let now = snapshot.date
        let ownPid = getpid()
        var events: [AlertEvent] = []
        var present = Set<String>()

        for app in snapshot.apps where app.kind != .system && !app.processes.contains(where: { $0.pid == ownPid }) {
            present.insert(app.id)

            func sustained(_ kind: AlertEvent.Kind, _ condition: Bool, for duration: TimeInterval, _ message: () -> String) {
                let key = "\(app.id)|\(kind.rawValue)"
                guard condition else { busySince[key] = nil; return }
                let since = busySince[key] ?? now
                busySince[key] = since
                if now.timeIntervalSince(since) >= duration { fire(key, kind, message()) }
            }

            func fire(_ key: String, _ kind: AlertEvent.Kind, _ message: String) {
                if let last = lastFired[key], now.timeIntervalSince(last) < rules.cooldown { return }
                lastFired[key] = now
                events.append(AlertEvent(appID: app.id, appName: app.name, bundlePath: app.bundlePath, kind: kind, message: message))
            }

            sustained(.cpu, app.cpu >= rules.cpuThreshold, for: rules.cpuDuration) {
                "\(app.name) has used \(Format.percent(app.cpu)) CPU for over \(Int(rules.cpuDuration / 60)) minutes."
            }
            sustained(.disk, app.diskReadRate + app.diskWriteRate >= rules.diskRate, for: rules.ioDuration) {
                "\(app.name) is reading and writing \(Format.rate(app.diskReadRate + app.diskWriteRate)) on disk."
            }
            if snapshot.hasProcessNetwork {
                sustained(.network, app.networkReceiveRate + app.networkSendRate >= rules.networkRate, for: rules.ioDuration) {
                    "\(app.name) is using \(Format.rate(app.networkReceiveRate + app.networkSendRate)) of network."
                }
            }

            var history = memoryHistory[app.id, default: []].filter { now.timeIntervalSince($0.date) <= rules.memoryWindow }
            history.append((now, app.memory))
            memoryHistory[app.id] = history
            if let oldest = history.first, app.memory > oldest.bytes, app.memory - oldest.bytes >= rules.memoryGrowth {
                fire("\(app.id)|memory", .memory,
                     "\(app.name) grew by \(Format.bytes(app.memory - oldest.bytes)) in \(Int(rules.memoryWindow / 60)) minutes, to \(Format.bytes(app.memory)).")
            }
        }

        // Forget apps that quit.
        memoryHistory = memoryHistory.filter { present.contains($0.key) }
        busySince = busySince.filter { present.contains(String($0.key.split(separator: "|")[0])) }
        return events
    }
}
