import Foundation

/// Local transport state stored in the same transaction as the library. No credentials or cloud payload duplicates.
struct LibrarySyncJournal: Codable, Equatable {
    struct Version: Codable, Equatable, Comparable, Sendable {
        let time: Int64
        let writer: UUID

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.time != rhs.time { return lhs.time < rhs.time }
            return lhs.writer.uuidString < rhs.writer.uuidString
        }
    }

    struct Entry: Codable, Equatable {
        var version: Version
        var pending: Bool
        var systemFields: Data?
    }

    var writer = UUID()
    var clock: Int64 = 0
    var account: String?
    var zoneCreated = false
    var subscribed = false
    var cursor: Data?
    var pendingEventAlerts: Set<UUID>?
    var entries: [String: Entry] = [:]

    mutating func track(_ keys: Set<String>, now: Date = .now) {
        guard !keys.isEmpty else { return }
        clock = max(clock + 1, Int64(now.timeIntervalSince1970 * 1_000))
        for key in keys {
            entries[key] = Entry(
                version: Version(time: clock, writer: writer), pending: true, systemFields: entries[key]?.systemFields)
        }
    }

    /// Existing installations adopt remote changes for shared IDs on their first pull.
    mutating func seed(_ keys: Set<String>) {
        for key in keys where entries[key] == nil {
            entries[key] = Entry(version: Version(time: 0, writer: writer), pending: true)
        }
    }

    mutating func receive(_ change: LibrarySyncChange) -> Bool {
        clock = max(clock, change.version.time)
        if var local = entries[change.key], local.version > change.version,
            !(local.version.time == 0 && local.systemFields == nil)
        {
            local.systemFields = change.systemFields
            entries[change.key] = local
            return false
        }
        let alreadyApplied = entries[change.key]?.version == change.version
        entries[change.key] = Entry(version: change.version, pending: false, systemFields: change.systemFields)
        return !alreadyApplied
    }

    mutating func queueEventAlert(_ id: UUID) {
        if pendingEventAlerts == nil { pendingEventAlerts = [] }
        pendingEventAlerts?.insert(id)
    }

    mutating func acknowledge(_ change: LibrarySyncChange) {
        guard var entry = entries[change.key] else { return }
        entry.systemFields = change.systemFields
        if entry.version == change.version { entry.pending = false }
        entries[change.key] = entry
    }

    static func supports(_ key: String) -> Bool {
        let parts = key.split(separator: ":")
        return parts.count == 2 && ["collection", "record", "note", "event"].contains(parts[0])
            && UUID(uuidString: String(parts[1]))?.uuidString == String(parts[1])
    }
}

struct LibrarySyncChange: Sendable {
    let key: String
    let version: LibrarySyncJournal.Version
    let payload: Data?
    let systemFields: Data?
}
