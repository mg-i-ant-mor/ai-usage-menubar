import Foundation
import OSLog
import SQLite3

/// One quota window of one account, as history records it.
struct UsageSeries: Hashable, Sendable {
    let provider: ProviderID
    /// The account's id as `ProviderState.accounts` lists it: the provider's
    /// raw value for the default login.
    let account: String
    let kind: QuotaKind
}

struct UsageSample: Equatable, Sendable {
    let time: Date
    let series: UsageSeries
    let usedPercent: Double
    let resetsAt: Date?
}

/// Local, best-effort usage history in SQLite. No error leaves this type:
/// a failure is logged and the history stops recording.
actor UsageHistory {
    static let retention: TimeInterval = 90 * 86_400
    static let minInterval: TimeInterval = 15 * 60
    /// Providers report the same reset with a few seconds of jitter.
    static let resetTolerance: TimeInterval = 10 * 60
    private static let pruneInterval: TimeInterval = 86_400
    private static let logger = Logger(subsystem: "AIUsage", category: "UsageHistory")

    static var defaultURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "AI Usage", directoryHint: .isDirectory)
            .appending(path: "usage-history.sqlite")
    }

    private let databaseURL: URL
    private let now: @Sendable () -> Date
    private var database: OpaquePointer?
    private var isBroken = false
    private var lastWritten: [UsageSeries: UsageSample]?
    private var lastPrunedAt: Date?

    init(
        databaseURL: URL = UsageHistory.defaultURL,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.databaseURL = databaseURL
        self.now = now
    }

    /// Writes the samples that differ from the series' last one, or that come
    /// `minInterval` after it. Creates the database on first use.
    func record(_ samples: [UsageSample]) {
        guard !samples.isEmpty, let database = open(creating: true) else { return }
        var last = lastWrittenSamples(database)
        let fresh = samples.filter { sample in
            guard let previous = last[sample.series] else { return true }
            guard sample.time > previous.time else { return false }
            return sample.usedPercent != previous.usedPercent
                || !Self.sameReset(sample.resetsAt, previous.resetsAt)
                || sample.time.timeIntervalSince(previous.time) >= Self.minInterval
        }
        if !fresh.isEmpty {
            guard execute("BEGIN", on: database) else { return }
            let sql = "INSERT INTO sample (t, provider, account, kind, used, resets_at) VALUES (?, ?, ?, ?, ?, ?)"
            var ok = true
            for sample in fresh where ok {
                ok = run(sql, on: database) { statement in
                    sqlite3_bind_double(statement, 1, sample.time.timeIntervalSince1970)
                    Self.bind(sample.series.provider.rawValue, to: statement, at: 2)
                    Self.bind(sample.series.account, to: statement, at: 3)
                    Self.bind(sample.series.kind.rawValue, to: statement, at: 4)
                    sqlite3_bind_double(statement, 5, sample.usedPercent)
                    if let reset = sample.resetsAt {
                        sqlite3_bind_double(statement, 6, reset.timeIntervalSince1970)
                    } else {
                        sqlite3_bind_null(statement, 6)
                    }
                }
                if ok { last[sample.series] = sample }
            }
            guard execute(ok ? "COMMIT" : "ROLLBACK", on: database), ok else {
                lastWritten = nil
                return
            }
            lastWritten = last
        }
        pruneIfDue(database)
    }

    /// Samples in the interval, oldest first. Rows a newer version wrote with
    /// an unknown provider or kind are skipped.
    func samples(in interval: DateInterval) -> [UsageSample] {
        guard let database = open(creating: false) else { return [] }
        var result: [UsageSample] = []
        _ = query(
            "SELECT t, provider, account, kind, used, resets_at FROM sample WHERE t >= ? AND t <= ? ORDER BY t",
            on: database,
            bind: { statement in
                sqlite3_bind_double(statement, 1, interval.start.timeIntervalSince1970)
                sqlite3_bind_double(statement, 2, interval.end.timeIntervalSince1970)
            },
            row: { statement in
                if let sample = Self.sample(from: statement) { result.append(sample) }
            }
        )
        return result
    }

    func prune() {
        guard let database = open(creating: false) else { return }
        prune(database)
    }

    /// Closes and removes the database files.
    func deleteAll() {
        close()
        let path = databaseURL.path(percentEncoded: false)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
        isBroken = false
        lastWritten = nil
        lastPrunedAt = nil
    }

    static func sameReset(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (lhs?, rhs?): abs(lhs.timeIntervalSince(rhs)) <= resetTolerance
        default: false
        }
    }

    // MARK: - SQLite

    private func open(creating: Bool) -> OpaquePointer? {
        if let database { return database }
        guard !isBroken else { return nil }
        let path = databaseURL.path(percentEncoded: false)
        if !FileManager.default.fileExists(atPath: path) {
            guard creating else { return nil }
            do {
                try FileManager.default.createDirectory(
                    at: databaseURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
            } catch {
                return fail("create directory: \(error.localizedDescription)")
            }
        }

        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            return fail("open")
        }
        database = handle
        let ready = execute("PRAGMA journal_mode = WAL", on: handle)
            && execute(
                """
                CREATE TABLE IF NOT EXISTS sample (
                    t REAL NOT NULL,
                    provider TEXT NOT NULL,
                    account TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    used REAL NOT NULL,
                    resets_at REAL
                )
                """,
                on: handle
            )
            && execute(
                "CREATE INDEX IF NOT EXISTS sample_series_t ON sample(provider, account, kind, t)",
                on: handle
            )
            && execute("PRAGMA user_version = 1", on: handle)
        guard ready else {
            close()
            return fail("prepare schema")
        }
        return handle
    }

    private func close() {
        sqlite3_close(database)
        database = nil
    }

    private func fail(_ step: String) -> OpaquePointer? {
        let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? ""
        Self.logger.error("Usage history disabled, \(step, privacy: .public) failed: \(message, privacy: .public)")
        isBroken = true
        return nil
    }

    private func lastWrittenSamples(_ database: OpaquePointer) -> [UsageSeries: UsageSample] {
        if let lastWritten { return lastWritten }
        var last: [UsageSeries: UsageSample] = [:]
        // SQLite returns the other columns from the row holding MAX(t).
        _ = query(
            "SELECT MAX(t), provider, account, kind, used, resets_at FROM sample GROUP BY provider, account, kind",
            on: database,
            row: { statement in
                if let sample = Self.sample(from: statement) { last[sample.series] = sample }
            }
        )
        lastWritten = last
        return last
    }

    private func pruneIfDue(_ database: OpaquePointer) {
        if let lastPrunedAt, now().timeIntervalSince(lastPrunedAt) < Self.pruneInterval { return }
        prune(database)
    }

    private func prune(_ database: OpaquePointer) {
        let cutoff = now().addingTimeInterval(-Self.retention)
        _ = run("DELETE FROM sample WHERE t < ?", on: database) {
            sqlite3_bind_double($0, 1, cutoff.timeIntervalSince1970)
        }
        lastPrunedAt = now()
        lastWritten = nil
    }

    private func execute(_ sql: String, on database: OpaquePointer) -> Bool {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            Self.logger.error("Usage history: \(String(cString: sqlite3_errmsg(database)), privacy: .public)")
            return false
        }
        return true
    }

    private func run(
        _ sql: String,
        on database: OpaquePointer,
        bind: (OpaquePointer) -> Void
    ) -> Bool {
        query(sql, on: database, bind: bind, row: { _ in })
    }

    private func query(
        _ sql: String,
        on database: OpaquePointer,
        bind: (OpaquePointer) -> Void = { _ in },
        row: (OpaquePointer) -> Void
    ) -> Bool {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            Self.logger.error("Usage history: \(String(cString: sqlite3_errmsg(database)), privacy: .public)")
            return false
        }
        bind(statement)
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                row(statement)
            case SQLITE_DONE:
                return true
            default:
                Self.logger.error("Usage history: \(String(cString: sqlite3_errmsg(database)), privacy: .public)")
                return false
            }
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func bind(_ text: String, to statement: OpaquePointer, at index: Int32) {
        sqlite3_bind_text(statement, index, text, -1, transient)
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    /// Columns: t, provider, account, kind, used, resets_at.
    private static func sample(from statement: OpaquePointer) -> UsageSample? {
        guard let provider = text(statement, 1).flatMap(ProviderID.init(rawValue:)),
              let account = text(statement, 2),
              let kind = text(statement, 3).flatMap(QuotaKind.init(rawValue:)) else {
            return nil
        }
        let reset = sqlite3_column_type(statement, 5) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))
        return UsageSample(
            time: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
            series: UsageSeries(provider: provider, account: account, kind: kind),
            usedPercent: sqlite3_column_double(statement, 4),
            resetsAt: reset
        )
    }
}

extension ProviderSnapshot {
    /// One sample per quota window, for the default login and each other account.
    var usageSamples: [UsageSample] {
        func samples(_ snapshot: ProviderSnapshot, account: String) -> [UsageSample] {
            snapshot.windows.map {
                UsageSample(
                    time: snapshot.fetchedAt,
                    series: UsageSeries(provider: provider, account: account, kind: $0.kind),
                    usedPercent: $0.usedPercent,
                    resetsAt: $0.resetsAt
                )
            }
        }
        return samples(self, account: provider.rawValue) + otherAccounts.flatMap { account in
            account.snapshot.map { samples($0, account: account.id) } ?? []
        }
    }
}
