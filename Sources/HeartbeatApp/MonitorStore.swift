import Foundation
import Observation
import HeartbeatKit

/// Samples the Mac on a background queue and publishes results to the UI.
@MainActor
@Observable
final class MonitorStore {
    static let historyLength = 120

    private(set) var snapshot: SystemSnapshot?
    private(set) var cpuHistory: [Double] = []
    private(set) var memoryHistory: [Double] = []
    private(set) var gpuHistory: [Double] = []
    private(set) var networkInHistory: [Double] = []
    private(set) var networkOutHistory: [Double] = []
    private(set) var diskReadHistory: [Double] = []
    private(set) var diskWriteHistory: [Double] = []
    private(set) var chipTemperatureHistory: [Double] = []
    /// A tab asked for by a heartbeat:// link; the window switches to it.
    var requestedSection: String?

    /// Every 2 seconds while a window is open, every 5 seconds otherwise.
    var fastMode = false {
        didSet { if fastMode != oldValue { schedule() } }
    }

    @ObservationIgnored var onUpdate: (() -> Void)?
    @ObservationIgnored var onAlerts: (([AlertEvent]) -> Void)?
    @ObservationIgnored let history: HistoryStore?
    @ObservationIgnored private let monitor = SystemMonitor()
    @ObservationIgnored private let alerts = AlertEngine()
    @ObservationIgnored private let queue = DispatchQueue(label: "heartbeat.sampler", qos: .utility)
    @ObservationIgnored private var timer: Timer?

    init() {
        history = try? HistoryStore(url: HistoryStore.defaultURL)
    }

    func start() {
        tick()
        // The first reading only primes the counters; take a real one shortly after.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.tick() }
        schedule()
    }

    var interval: TimeInterval { fastMode ? 2 : 5 }

    private func schedule() {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let monitor = self.monitor
        let alerts = self.alerts
        let history = self.history
        let settings = Preferences.current
        history?.retentionDays = settings.retentionDays
        // Per-app network costs a `nettop` run, so only measure it while someone is looking.
        let wantsProcessNetwork = fastMode
        queue.async { [weak self] in
            let snapshot = monitor.sample(includeProcessNetwork: wantsProcessNetwork)
            history?.record(snapshot)
            let events = settings.alertsEnabled ? alerts.evaluate(snapshot, rules: settings.alertRules) : []
            Task { @MainActor in self?.apply(snapshot, events: events) }
        }
    }

    private func apply(_ snapshot: SystemSnapshot, events: [AlertEvent]) {
        self.snapshot = snapshot
        append(&cpuHistory, snapshot.cpu.total)
        append(&memoryHistory, snapshot.memory.usedFraction)
        append(&gpuHistory, snapshot.gpu?.utilization ?? 0)
        append(&networkInHistory, snapshot.network.receiveRate)
        append(&networkOutHistory, snapshot.network.sendRate)
        append(&diskReadHistory, snapshot.disk.readRate)
        append(&diskWriteHistory, snapshot.disk.writeRate)
        if let chip = snapshot.thermal.chipHottest { append(&chipTemperatureHistory, chip) }
        onUpdate?()
        if !events.isEmpty { onAlerts?(events) }
    }

    private func append(_ series: inout [Double], _ value: Double) {
        series.append(value)
        if series.count > Self.historyLength { series.removeFirst(series.count - Self.historyLength) }
    }
}

/// Settings read on the sampling path, from UserDefaults.
struct Preferences: Sendable {
    var alertsEnabled: Bool
    var alertRules: AlertRules
    var retentionDays: Int

    static var current: Preferences {
        let defaults = UserDefaults.standard
        var rules = AlertRules()
        rules.cpuThreshold = defaults.double(forKey: "alertCPUThreshold") / 100
        rules.cpuDuration = defaults.double(forKey: "alertCPUMinutes") * 60
        rules.memoryGrowth = UInt64(defaults.double(forKey: "alertMemoryGrowthGB") * 1_000_000_000)
        if !defaults.bool(forKey: "alertDisk") { rules.diskRate = .infinity }
        if !defaults.bool(forKey: "alertNetwork") { rules.networkRate = .infinity }
        if !defaults.bool(forKey: "alertMemory") { rules.memoryGrowth = .max }
        if !defaults.bool(forKey: "alertCPU") { rules.cpuThreshold = .infinity }
        return Preferences(alertsEnabled: defaults.bool(forKey: "alertsEnabled"),
                           alertRules: rules,
                           retentionDays: max(defaults.integer(forKey: "historyRetentionDays"), 1))
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            "alertsEnabled": true,
            "alertCPU": true, "alertMemory": true, "alertDisk": true, "alertNetwork": true,
            "alertCPUThreshold": 90.0,
            "alertCPUMinutes": 2.0,
            "alertMemoryGrowthGB": 1.5,
            "historyRetentionDays": 30,
            "networkUnits": "bytes",
            "cpuScale": "core",
            "theme": Theme.classic.rawValue,
            "temperatureUnit": "celsius",
        ])
    }
}
