import Foundation

/// What the helper last decided, written to a small JSON file every time something
/// changes and every 30 seconds as a heartbeat. The menu app only reads it.
public struct HelperState: Codable, Equatable, Sendable {
    public var version: String
    public var pid: Int32
    public var startedAt: Date
    public var updatedAt: Date
    public var enabled: Bool
    public var power: PowerSource
    public var lidClosed: Bool?
    public var thermal: ThermalLevel
    public var holding: Bool
    public var releaseReason: KeepAwakeDecision.Reason?
    public var lastChangeAt: Date

    public init(version: String, pid: Int32, startedAt: Date, updatedAt: Date, enabled: Bool,
                power: PowerSource, lidClosed: Bool?, thermal: ThermalLevel, holding: Bool,
                releaseReason: KeepAwakeDecision.Reason?, lastChangeAt: Date) {
        self.version = version
        self.pid = pid
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.enabled = enabled
        self.power = power
        self.lidClosed = lidClosed
        self.thermal = thermal
        self.holding = holding
        self.releaseReason = releaseReason
        self.lastChangeAt = lastChangeAt
    }
}

public enum HelperStateFile {
    public static var url: URL { Paths.dataFolder.appending(path: "awake-state.json") }

    public static func encode(_ state: HelperState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(state)
    }

    public static func decode(_ data: Data) throws -> HelperState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(HelperState.self, from: data)
    }

    public static func read() -> HelperState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decode(data)
    }

    public static func write(_ state: HelperState) throws {
        try Paths.ensureDataFolder()
        try encode(state).write(to: url, options: .atomic)
    }
}
