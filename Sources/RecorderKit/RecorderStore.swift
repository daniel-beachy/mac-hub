import Foundation

/// The recorder's SQLite database. Everything is kept; nothing is pruned.
/// Times are stored as Unix seconds (`at`), so `datetime(at, 'unixepoch', 'localtime')` reads them.
public final class RecorderStore {
    public let url: URL
    public let db: Database

    public static let schemaVersion = 1

    public init(url: URL) throws {
        self.url = url
        db = try Database(url: url)
        try migrate()
    }

    private func migrate() throws {
        if db.userVersion < 1 {
            try db.transaction {
                try db.exec("""
                    CREATE TABLE IF NOT EXISTS events (
                        id INTEGER PRIMARY KEY,
                        at REAL NOT NULL,
                        boot INTEGER,
                        kind TEXT NOT NULL,
                        summary TEXT NOT NULL,
                        details TEXT
                    );
                    CREATE INDEX IF NOT EXISTS events_at ON events(at);
                    CREATE INDEX IF NOT EXISTS events_kind_at ON events(kind, at);
                    CREATE TABLE IF NOT EXISTS heartbeats (
                        at REAL PRIMARY KEY,
                        boot INTEGER,
                        power TEXT,
                        charge INTEGER,
                        charging INTEGER,
                        battery_temp_c REAL,
                        thermal TEXT,
                        lid_closed INTEGER,
                        capabilities INTEGER,
                        holding INTEGER
                    );
                    CREATE TABLE IF NOT EXISTS log_lines (
                        id INTEGER PRIMARY KEY,
                        at REAL NOT NULL,
                        process TEXT,
                        subsystem TEXT,
                        category TEXT,
                        message TEXT NOT NULL,
                        UNIQUE (at, process, message)
                    );
                    CREATE INDEX IF NOT EXISTS log_lines_at ON log_lines(at);
                    CREATE TABLE IF NOT EXISTS meta (
                        key TEXT PRIMARY KEY,
                        value TEXT
                    );
                    """)
                try db.setUserVersion(1)
            }
        }
    }

    // MARK: Writing

    @discardableResult
    public func record(_ event: RecordedEvent) throws -> Int64 {
        let details: SQLValue = event.details.isEmpty ? .null : .text(Self.encode(event.details))
        try db.run("INSERT INTO events (at, boot, kind, summary, details) VALUES (?, ?, ?, ?, ?)", [
            .double(event.at.timeIntervalSince1970), event.boot.map(SQLValue.int) ?? .null,
            .text(event.kind.rawValue), .text(event.summary), details,
        ])
        return try db.query("SELECT last_insert_rowid()").first?.first?.int ?? 0
    }

    public func record(_ beat: Heartbeat) throws {
        try db.run("""
            INSERT OR REPLACE INTO heartbeats
              (at, boot, power, charge, charging, battery_temp_c, thermal, lid_closed, capabilities, holding)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
            .double(beat.at.timeIntervalSince1970), beat.boot.map(SQLValue.int) ?? .null,
            beat.power.map(SQLValue.text) ?? .null, beat.charge.map { .int(Int64($0)) } ?? .null,
            beat.charging.map { .int($0 ? 1 : 0) } ?? .null, beat.batteryTempC.map(SQLValue.double) ?? .null,
            beat.thermal.map(SQLValue.text) ?? .null, beat.lidClosed.map { .int($0 ? 1 : 0) } ?? .null,
            beat.capabilities.map { .int(Int64($0)) } ?? .null, beat.holding.map { .int($0 ? 1 : 0) } ?? .null,
        ])
    }

    /// Adds log lines, skipping ones already stored. Returns how many were new.
    @discardableResult
    public func record(_ lines: [LogLine]) throws -> Int {
        var added = 0
        try db.transaction {
            for line in lines {
                added += try db.run("""
                    INSERT OR IGNORE INTO log_lines (at, process, subsystem, category, message)
                    VALUES (?, ?, ?, ?, ?)
                    """, [.double(line.at.timeIntervalSince1970), .text(line.process),
                          .text(line.subsystem), .text(line.category), .text(line.message)])
            }
        }
        return added
    }

    public func meta(_ key: String) -> String? {
        (try? db.query("SELECT value FROM meta WHERE key = ?", [.text(key)]))?.first?.first?.text
    }

    public func setMeta(_ key: String, _ value: String?) throws {
        if let value {
            try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", [.text(key), .text(value)])
        } else {
            try db.run("DELETE FROM meta WHERE key = ?", [.text(key)])
        }
    }

    // MARK: Reading

    public func events(from start: Date, to end: Date = .distantFuture,
                       kinds: Set<EventKind>? = nil, limit: Int? = nil, newestFirst: Bool = false) throws -> [RecordedEvent] {
        var sql = "SELECT id, at, boot, kind, summary, details FROM events WHERE at >= ? AND at <= ?"
        var params: [SQLValue] = [.double(start.timeIntervalSince1970), .double(end.timeIntervalSince1970)]
        if let kinds {
            sql += " AND kind IN (\(kinds.map { _ in "?" }.joined(separator: ",")))"
            params += kinds.map { .text($0.rawValue) }
        }
        sql += " ORDER BY at \(newestFirst ? "DESC" : "ASC"), id \(newestFirst ? "DESC" : "ASC")"
        if let limit { sql += " LIMIT \(limit)" }
        return try db.query(sql, params).compactMap(Self.event)
    }

    public func lastEvent(kind: EventKind, before: Date = .distantFuture) throws -> RecordedEvent? {
        try db.query("""
            SELECT id, at, boot, kind, summary, details FROM events
            WHERE kind = ? AND at <= ? ORDER BY at DESC, id DESC LIMIT 1
            """, [.text(kind.rawValue), .double(before.timeIntervalSince1970)]).first.flatMap(Self.event)
    }

    /// The newest drive event for a volume, optionally of one kind of change ("mounted").
    public func lastDriveEvent(named name: String, change: String? = nil) throws -> Date? {
        var sql = "SELECT MAX(at) FROM events WHERE kind = ? AND json_extract(details, '$.name') = ?"
        var params: [SQLValue] = [.text(EventKind.drive.rawValue), .text(name)]
        if let change { sql += " AND json_extract(details, '$.change') = ?"; params.append(.text(change)) }
        return try db.query(sql, params).first?.first?.double.map { Date(timeIntervalSince1970: $0) }
    }

    public func heartbeats(from start: Date, to end: Date = .distantFuture) throws -> [Heartbeat] {
        try db.query("""
            SELECT at, boot, power, charge, charging, battery_temp_c, thermal, lid_closed, capabilities, holding
            FROM heartbeats WHERE at >= ? AND at <= ? ORDER BY at
            """, [.double(start.timeIntervalSince1970), .double(end.timeIntervalSince1970)]).map(Self.heartbeat)
    }

    public func lastHeartbeat(before: Date = .distantFuture) throws -> Heartbeat? {
        try db.query("""
            SELECT at, boot, power, charge, charging, battery_temp_c, thermal, lid_closed, capabilities, holding
            FROM heartbeats WHERE at < ? ORDER BY at DESC LIMIT 1
            """, [.double(before.timeIntervalSince1970)]).first.map(Self.heartbeat)
    }

    public func logLines(from start: Date, to end: Date = .distantFuture) throws -> [LogLine] {
        try db.query("""
            SELECT at, process, subsystem, category, message FROM log_lines
            WHERE at >= ? AND at <= ? ORDER BY at, id
            """, [.double(start.timeIntervalSince1970), .double(end.timeIntervalSince1970)]).map {
            LogLine(at: Date(timeIntervalSince1970: $0[0].double ?? 0), process: $0[1].text ?? "",
                    subsystem: $0[2].text ?? "", category: $0[3].text ?? "", message: $0[4].text ?? "")
        }
    }

    /// When the recorder first started. Older events (crash reports, installs) are
    /// recorded with their own dates, so the oldest event says nothing about this.
    public var firstStartDate: Date? {
        (try? db.query("SELECT MIN(at) FROM events WHERE kind = ?", [.text(EventKind.recorderStart.rawValue)]))?
            .first?.first?.double.map { Date(timeIntervalSince1970: $0) }
    }

    /// The database plus its write-ahead log, in bytes.
    public var sizeOnDisk: Int64 {
        [url.path, url.path + "-wal"].reduce(0) { total, path in
            total + ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0)
        }
    }

    // MARK: Encoding

    static func encode(_ details: Details) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(details)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func decode(_ text: String?) -> Details {
        guard let data = text?.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode(Details.self, from: data)) ?? [:]
    }

    private static func event(_ row: [SQLValue]) -> RecordedEvent? {
        guard let kind = row[3].text.flatMap(EventKind.init(rawValue:)) else { return nil }
        return RecordedEvent(id: row[0].int, at: Date(timeIntervalSince1970: row[1].double ?? 0), boot: row[2].int,
                             kind: kind, summary: row[4].text ?? "", details: decode(row[5].text))
    }

    private static func heartbeat(_ row: [SQLValue]) -> Heartbeat {
        Heartbeat(at: Date(timeIntervalSince1970: row[0].double ?? 0), boot: row[1].int, power: row[2].text,
                  charge: row[3].int.map(Int.init), charging: row[4].int.map { $0 != 0 },
                  batteryTempC: row[5].double, thermal: row[6].text, lidClosed: row[7].int.map { $0 != 0 },
                  capabilities: row[8].int.map(Int.init), holding: row[9].int.map { $0 != 0 })
    }
}
