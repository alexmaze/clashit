import ClashL10n
import Darwin
import Foundation
import Network
import SQLite3

public struct UsageDelta: Sendable {
    let dimension: String
    let key: String
    let down: Int64
    let up: Int64
    let count: Int
}

public enum HistoryRange: String, Sendable, CaseIterable {
    case today
    case week
    case month
    case all

    public var title: String {
        switch self {
        case .today: L10n.t("history.range.today")
        case .week: L10n.t("history.range.week")
        case .month: L10n.t("history.range.month")
        case .all: L10n.t("history.range.all")
        }
    }
    func start(_ now: Date, _ calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        let earliest = calendar.date(byAdding: .day, value: -29, to: today)!
        switch self {
        case .today: return today
        case .week: return calendar.date(byAdding: .day, value: -6, to: today)!
        case .month: return max(earliest, calendar.dateInterval(of: .month, for: now)!.start)
        case .all: return earliest
        }
    }
}

public struct TrafficHistory: Sendable {
    public struct Point: Identifiable, Sendable {
        public let id: Date
        public let download: Int64
        public let upload: Int64
    }
    public var points: [Point] = []
    public var rows: [Usage] = []
    public var download: Int64 { points.reduce(0) { $0 + $1.download } }
    public var upload: Int64 { points.reduce(0) { $0 + $1.upload } }
    public init() {}
}

// All statements and connection lifetime are confined to one serial queue.
// No individual connection, path, subscription URL or query string is stored.
public final class HistoryStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.clashit.history", qos: .utility)
    private let file: URL
    private var db: OpaquePointer?
    private var expiredBefore: Date?
    private var lastError: Error?
    public init(directory: URL) {
        file = directory.appendingPathComponent("traffic.sqlite3")
    }
    deinit { sqlite3_close(db) }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw Problem(L10n.t("error.history.readFailed"))
        }
        return stmt
    }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw Problem(L10n.t("error.history.writeFailed"))
        }
    }
    private func open(now: Date, calendar: Calendar) throws {
        if db == nil {
            do {
                try Engine.directory(file.deletingLastPathComponent())
                guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK
                else { throw Problem(L10n.t("error.history.openFailed")) }
                chmod(file.path, 0o600)
                sqlite3_busy_timeout(db, 2000)
                try execute(
                    """
                    PRAGMA secure_delete=ON;
                    CREATE TABLE IF NOT EXISTS usage (
                        profile TEXT NOT NULL, hour INTEGER NOT NULL, dimension TEXT NOT NULL,
                        label TEXT NOT NULL, down INTEGER NOT NULL, up INTEGER NOT NULL, samples INTEGER NOT NULL,
                        PRIMARY KEY (profile, hour, dimension, label)
                    ) WITHOUT ROWID;
                    """)
            } catch {
                sqlite3_close(db)
                db = nil
                throw error
            }
        }
        let cutoff = HistoryRange.all.start(now, calendar)
        if expiredBefore != cutoff {
            let stmt = try prepare("DELETE FROM usage WHERE hour < ?")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(cutoff.timeIntervalSince1970))
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw Problem(L10n.t("error.history.pruneFailed")) }
            expiredBefore = cutoff
        }
    }

    public func prune(now: Date = .now) {
        queue.async { [self] in
            do { try open(now: now, calendar: .current) } catch { lastError = error }
        }
    }
    public func record(_ deltas: [UsageDelta], profile: UUID, time: Date) {
        guard !deltas.isEmpty else { return }
        queue.async { [self] in
            do {
                let cal = Calendar.current
                try open(now: time, calendar: cal)
                let hour = Int64((cal.dateInterval(of: .hour, for: time)?.start ?? time).timeIntervalSince1970)
                let statement = try prepare(
                    """
                    INSERT INTO usage VALUES(?,?,?,?,?,?,?)
                    ON CONFLICT(profile,hour,dimension,label) DO UPDATE SET
                    down=down+excluded.down, up=up+excluded.up, samples=samples+excluded.samples
                    """)
                defer { sqlite3_finalize(statement) }
                let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                try execute("BEGIN IMMEDIATE")
                for row in deltas {
                    sqlite3_reset(statement)
                    sqlite3_bind_text(statement, 1, profile.uuidString, -1, copy)
                    sqlite3_bind_int64(statement, 2, hour)
                    sqlite3_bind_text(statement, 3, row.dimension, -1, copy)
                    sqlite3_bind_text(statement, 4, row.key, -1, copy)
                    sqlite3_bind_int64(statement, 5, row.down)
                    sqlite3_bind_int64(statement, 6, row.up)
                    sqlite3_bind_int64(statement, 7, Int64(row.count))
                    guard sqlite3_step(statement) == SQLITE_DONE else {
                        throw Problem(L10n.t("error.history.recordFailed"))
                    }
                }
                try execute("COMMIT")
            } catch {
                try? execute("ROLLBACK")
                lastError = error
            }
        }
    }
    public func flush() { queue.sync {} }
    public func clear() throws {
        try queue.sync {
            try open(now: .now, calendar: .current)
            try execute("DELETE FROM usage")
            lastError = nil
        }
    }
    public func read(profile: UUID, range: HistoryRange, dimension: TrafficDimension, now: Date = .now) async throws
        -> TrafficHistory
    {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    let cal = Calendar.current
                    try open(now: now, calendar: cal)
                    lastError = nil
                    let since = Int64(range.start(now, cal).timeIntervalSince1970)
                    let until = Int64(now.timeIntervalSince1970)
                    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                    var history = TrafficHistory()
                    let stmt = try prepare(
                        "SELECT hour,down,up FROM usage WHERE profile=? AND hour BETWEEN ? AND ? AND dimension='total' ORDER BY hour"
                    )
                    defer { sqlite3_finalize(stmt) }
                    sqlite3_bind_text(stmt, 1, profile.uuidString, -1, copy)
                    sqlite3_bind_int64(stmt, 2, since)
                    sqlite3_bind_int64(stmt, 3, until)
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0)))
                        let day = range == .today ? date : cal.startOfDay(for: date)
                        let last = history.points.last?.id == day ? history.points.removeLast() : nil
                        history.points.append(
                            .init(
                                id: day, download: (last?.download ?? 0) + sqlite3_column_int64(stmt, 1),
                                upload: (last?.upload ?? 0) + sqlite3_column_int64(stmt, 2)))
                    }
                    let ranked = try prepare(
                        "SELECT label,sum(down),sum(up),sum(samples) FROM usage WHERE profile=? AND hour BETWEEN ? AND ? AND dimension=? GROUP BY label ORDER BY sum(down+up) DESC,label"
                    )
                    defer { sqlite3_finalize(ranked) }
                    sqlite3_bind_text(ranked, 1, profile.uuidString, -1, copy)
                    sqlite3_bind_int64(ranked, 2, since)
                    sqlite3_bind_int64(ranked, 3, until)
                    sqlite3_bind_text(ranked, 4, dimension.rawValue, -1, copy)
                    while sqlite3_step(ranked) == SQLITE_ROW {
                        let label = sqlite3_column_text(ranked, 0).map { String(cString: $0) } ?? TrafficLabel.unknown
                        history.rows.append(
                            Usage(
                                id: label, download: sqlite3_column_int64(ranked, 1),
                                upload: sqlite3_column_int64(ranked, 2), count: Int(sqlite3_column_int64(ranked, 3))
                            ))
                    }
                    continuation.resume(returning: history)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

extension TrafficDimension {
    func archiveKey(_ c: Statistics.Connection) -> String {
        if self == .host {
            guard let host = c.metadata.host?.lowercased(), !host.isEmpty,
                host.rangeOfCharacter(from: CharacterSet(charactersIn: "/:?#@")) == nil,
                IPv4Address(host) == nil, IPv6Address(host) == nil
            else { return TrafficLabel.unknownDomain }
            return String(host.prefix(253))
        }
        return String(key(c).prefix(255))
    }
}
