import Foundation
import SQLite3

public enum HistoryRange: String, CaseIterable, Sendable, Identifiable {
    case hour = "1h", day = "24h", week = "7d", month = "30d", year = "1y"

    public var id: String { rawValue }
    public var seconds: Int64 {
        switch self {
        case .hour: 3_600
        case .day: 86_400
        case .week: 604_800
        case .month: 2_592_000
        case .year: 31_536_000
        }
    }
    /// Points are averaged into buckets this long so every range draws ~100-300 points.
    public var bucket: Int64 {
        switch self {
        case .hour: 60
        case .day: 300
        case .week: 1_800
        case .month: 7_200
        case .year: 86_400
        }
    }
}

public struct HistoryPoint: Sendable, Identifiable, Equatable {
    public var date: Date
    public var cpu: Double
    public var memory: Double
    public var networkIn: Double
    public var networkOut: Double
    public var diskRead: Double
    public var diskWrite: Double
    public var gpu: Double
    public var power: Double
    public var id: Date { date }
}

public struct AppHistoryRow: Sendable, Identifiable, Equatable {
    public var name: String
    public var cpu: Double
    public var memory: Double
    public var power: Double
    public var id: String { name }
}

/// Keeps one averaged reading per minute in a small SQLite file, plus the busiest apps of each minute.
public final class HistoryStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "heartbeat.history")
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct Accumulator {
        var minute: Int64 = 0
        var count = 0
        var cpu = 0.0, memory = 0.0, networkIn = 0.0, networkOut = 0.0
        var diskRead = 0.0, diskWrite = 0.0, gpu = 0.0, power = 0.0
        var apps: [String: (cpu: Double, memory: Double, power: Double)] = [:]
    }
    private var pending = Accumulator()

    /// Days of history to keep; older minutes are deleted.
    public var retentionDays: Int = 30
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            throw NSError(domain: "HistoryStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not open \(url.path)"])
        }
        exec("PRAGMA journal_mode=WAL")
        exec("""
            CREATE TABLE IF NOT EXISTS samples (
                ts INTEGER PRIMARY KEY, cpu REAL, mem REAL, net_in REAL, net_out REAL,
                disk_r REAL, disk_w REAL, gpu REAL, power REAL)
            """)
        exec("CREATE TABLE IF NOT EXISTS app_samples (ts INTEGER, app TEXT, cpu REAL, mem REAL, power REAL)")
        exec("CREATE INDEX IF NOT EXISTS app_samples_ts ON app_samples(ts)")
    }

    deinit { sqlite3_close(db) }

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Heartbeat/history.sqlite")
    }

    public var fileSize: UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.uint64Value ?? 0
    }

    // MARK: Writing

    public func record(_ snapshot: SystemSnapshot) {
        queue.sync {
            let minute = Int64(snapshot.date.timeIntervalSince1970) / 60 * 60
            if pending.count > 0 && minute != pending.minute { flush() }
            pending.minute = minute
            pending.count += 1
            pending.cpu += snapshot.cpu.total
            pending.memory += snapshot.memory.usedFraction
            pending.networkIn += snapshot.network.receiveRate
            pending.networkOut += snapshot.network.sendRate
            pending.diskRead += snapshot.disk.readRate
            pending.diskWrite += snapshot.disk.writeRate
            pending.gpu += snapshot.gpu?.utilization ?? 0
            pending.power += snapshot.appPower
            for app in snapshot.apps.prefix(40) {
                let existing = pending.apps[app.name] ?? (0, 0, 0)
                pending.apps[app.name] = (existing.cpu + app.cpu, existing.memory + Double(app.memory), existing.power + app.power)
            }
        }
    }

    private func flush() {
        let n = Double(pending.count)
        guard n > 0 else { return }
        exec("BEGIN")
        if let statement = prepare("INSERT OR REPLACE INTO samples VALUES (?,?,?,?,?,?,?,?,?)") {
            sqlite3_bind_int64(statement, 1, pending.minute)
            let values = [pending.cpu, pending.memory, pending.networkIn, pending.networkOut,
                          pending.diskRead, pending.diskWrite, pending.gpu, pending.power]
            for (index, value) in values.enumerated() { sqlite3_bind_double(statement, Int32(index + 2), value / n) }
            sqlite3_step(statement)
            sqlite3_finalize(statement)
        }
        // Keep the apps that mattered this minute: the 15 busiest and the 5 largest.
        let averaged = pending.apps.map { (name: $0.key, cpu: $0.value.cpu / n, memory: $0.value.memory / n, power: $0.value.power / n) }
        let busiest = averaged.sorted { $0.cpu > $1.cpu }.prefix(15)
        let largest = averaged.sorted { $0.memory > $1.memory }.prefix(5)
        var kept = Set<String>()
        if let statement = prepare("INSERT INTO app_samples VALUES (?,?,?,?,?)") {
            for app in busiest + largest where kept.insert(app.name).inserted {
                sqlite3_reset(statement)
                sqlite3_bind_int64(statement, 1, pending.minute)
                sqlite3_bind_text(statement, 2, app.name, -1, Self.transient)
                sqlite3_bind_double(statement, 3, app.cpu)
                sqlite3_bind_double(statement, 4, app.memory)
                sqlite3_bind_double(statement, 5, app.power)
                sqlite3_step(statement)
            }
            sqlite3_finalize(statement)
        }
        exec("COMMIT")
        if pending.minute % 3_600 == 0 { pruneLocked() }
        pending = Accumulator()
    }

    private func pruneLocked() {
        let cutoff = Int64(Date().timeIntervalSince1970) - Int64(retentionDays) * 86_400
        exec("DELETE FROM samples WHERE ts < \(cutoff)")
        exec("DELETE FROM app_samples WHERE ts < \(cutoff)")
    }

    public func prune() { queue.sync { pruneLocked() } }

    // MARK: Reading

    public func points(in range: HistoryRange, now: Date = Date()) -> [HistoryPoint] {
        queue.sync {
            flushIfStale(now: now)
            let since = Int64(now.timeIntervalSince1970) - range.seconds
            let sql = """
                SELECT (ts / \(range.bucket)) * \(range.bucket) AS b, AVG(cpu), AVG(mem), AVG(net_in), AVG(net_out),
                       AVG(disk_r), AVG(disk_w), AVG(gpu), AVG(power)
                FROM samples WHERE ts >= \(since) GROUP BY b ORDER BY b
                """
            guard let statement = prepare(sql) else { return [] }
            defer { sqlite3_finalize(statement) }
            var points: [HistoryPoint] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                func d(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
                points.append(HistoryPoint(date: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 0))),
                                           cpu: d(1), memory: d(2), networkIn: d(3), networkOut: d(4),
                                           diskRead: d(5), diskWrite: d(6), gpu: d(7), power: d(8)))
            }
            return points
        }
    }

    /// Average use per app over the range, counting minutes an app wasn't running as zero.
    public func topApps(in range: HistoryRange, limit: Int = 15, now: Date = Date()) -> [AppHistoryRow] {
        queue.sync {
            let since = Int64(now.timeIntervalSince1970) - range.seconds
            var minutes = 1.0
            if let count = prepare("SELECT COUNT(*) FROM samples WHERE ts >= \(since)") {
                if sqlite3_step(count) == SQLITE_ROW { minutes = max(1, sqlite3_column_double(count, 0)) }
                sqlite3_finalize(count)
            }
            let sql = """
                SELECT app, SUM(cpu) / \(minutes), AVG(mem), SUM(power) / \(minutes)
                FROM app_samples WHERE ts >= \(since) GROUP BY app ORDER BY 2 DESC LIMIT \(limit)
                """
            guard let statement = prepare(sql) else { return [] }
            defer { sqlite3_finalize(statement) }
            var rows: [AppHistoryRow] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                rows.append(AppHistoryRow(name: String(cString: sqlite3_column_text(statement, 0)),
                                          cpu: sqlite3_column_double(statement, 1),
                                          memory: sqlite3_column_double(statement, 2),
                                          power: sqlite3_column_double(statement, 3)))
            }
            return rows
        }
    }

    /// One app's CPU and memory over the range.
    public func appSeries(_ name: String, in range: HistoryRange, now: Date = Date()) -> [(date: Date, cpu: Double, memory: Double)] {
        queue.sync {
            let since = Int64(now.timeIntervalSince1970) - range.seconds
            let sql = """
                SELECT (ts / \(range.bucket)) * \(range.bucket) AS b, AVG(cpu), AVG(mem)
                FROM app_samples WHERE ts >= \(since) AND app = ? GROUP BY b ORDER BY b
                """
            guard let statement = prepare(sql) else { return [] }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, name, -1, Self.transient)
            var series: [(Date, Double, Double)] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                series.append((Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 0))),
                               sqlite3_column_double(statement, 1), sqlite3_column_double(statement, 2)))
            }
            return series
        }
    }

    /// Write the minute in progress once it has ended, so charts include it.
    private func flushIfStale(now: Date) {
        if pending.count > 0 && Int64(now.timeIntervalSince1970) / 60 * 60 != pending.minute { flush() }
    }

    public func eraseAll() {
        queue.sync {
            exec("DELETE FROM samples")
            exec("DELETE FROM app_samples")
            exec("VACUUM")
            pending = Accumulator()
        }
    }

    // MARK: SQLite helpers

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var statement: OpaquePointer?
        return sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK ? statement : nil
    }
}
