import Foundation
import Observation
import SwiftData

enum BlueSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [StoredItem.self] }

    @Model
    final class StoredItem {
        @Attribute(.unique) var key: String
        var payload: Data
        init(key: String, payload: Data) {
            self.key = key
            self.payload = payload
        }
    }
}

enum BlueMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [BlueSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

@MainActor
@Observable
final class LibraryStore {
    private(set) var state: LibraryState
    private(set) var generation = 0
    private(set) var syncJournal = LibrarySyncJournal()
    let container: ModelContainer
    private let context: ModelContext
    private var entities: [String: BlueSchemaV1.StoredItem] = [:]

    init(inMemory: Bool = false, url: URL? = nil) throws {
        let schema = Schema(versionedSchema: BlueSchemaV1.self)
        let config: ModelConfiguration
        if let url {
            config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        } else {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        }
        container = try ModelContainer(for: schema, migrationPlan: BlueMigrationPlan.self, configurations: config)
        context = ModelContext(container)
        context.autosaveEnabled = false
        let rows = try context.fetch(FetchDescriptor<BlueSchemaV1.StoredItem>())
        entities = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0) })
        let needsEventMigration = !rows.contains { $0.key == "metadata:eventsVersion" && $0.payload == Data([3]) }
        let needsLinkMigration = !rows.contains { $0.key == "metadata:linkTextVersion" && $0.payload == Data([1]) }
        let needsTitleMigration = !rows.contains { $0.key == "metadata:linkTitleVersion" && $0.payload == Data([1]) }
        state = LibraryState()
        let decoder = JSONDecoder()
        if let journal = entities["metadata:librarySync"]?.payload {
            syncJournal = try decoder.decode(LibrarySyncJournal.self, from: journal)
        }
        for row in rows {
            switch row.key.split(separator: ":").first {
            case "folder": state.folders.append(try decoder.decode(Folder.self, from: row.payload))
            case "collection": state.collections.append(try decoder.decode(Collection.self, from: row.payload))
            case "record": state.records.append(try decoder.decode(Record.self, from: row.payload))
            case "note": state.notes.append(try decoder.decode(Note.self, from: row.payload))
            case "event":
                state.events = (state.events ?? []) + [try decoder.decode(CalendarEvent.self, from: row.payload)]
            case "alarm": state.alarms.append(try decoder.decode(SavedAlarm.self, from: row.payload))
            default: break
            }
        }
        state.collections.sort { $0.createdAt < $1.createdAt }
        let hasLegacyFolders = !state.folders.isEmpty
        if hasLegacyFolders { state = Self.flattened(state) }
        if needsEventMigration { state = Self.eventsOnly(state) }
        if needsLinkMigration || needsTitleMigration {
            let collections = Dictionary(uniqueKeysWithValues: state.collections.map { ($0.id, $0) })
            state.records = state.records.map { record in
                let collection = collections[record.collectionID]
                let merged = needsLinkMigration ? Self.mergingLinkLines(in: record, collection: collection) : record
                return needsTitleMigration
                    ? SavedWebLink.migratingTitle(of: merged, fields: collection?.fields ?? []) : merged
            }
        }
        if entities["metadata:initialized"] == nil || hasLegacyFolders || needsEventMigration || needsLinkMigration
            || needsTitleMigration
        {
            try persist(state)
        }
    }

    /// Earlier imports put the first address in a text field and the rest in an otherwise empty note.
    static func mergingLinkLines(in record: Record, collection: Collection?) -> Record {
        guard record.markdown.key == nil, record.markdown.english == record.markdown.spanish,
            !record.markdown.english.isEmpty,
            let candidates = collection?.fields.filter({ $0.isLinkText }), candidates.count == 1,
            let field = candidates.first, case .text(let existing) = record.values[field.id],
            !existing.isEmpty
        else { return record }
        let lines = (existing + "\n" + record.markdown.english).split(whereSeparator: \.isNewline).map(String.init)
        guard !lines.isEmpty,
            lines.allSatisfy({ line in
                guard !line.contains(where: { $0.isWhitespace }), let url = URLComponents(string: line),
                    let host = url.host, !host.isEmpty
                else { return false }
                return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            })
        else { return record }
        var seen = Set<String>()
        let text = lines.filter { seen.insert($0).inserted }.joined(separator: "\n")
        guard text.count <= 10_000 else { return record }
        var updated = record
        updated.values[field.id] = .text(text)
        updated.markdown = .user("")
        updated.revision += 1
        return updated
    }

    /// Payload v3: expose legacy standalone alarms as events, preserving IDs and system schedules.
    static func eventsOnly(_ original: LibraryState) -> LibraryState {
        var next = original
        var events = next.events ?? []
        for alarm in original.alarms {
            if let index = events.firstIndex(where: { $0.id == alarm.id }) {
                if events[index].weekdays == nil, !alarm.weekdays.isEmpty {
                    events[index].weekdays = alarm.weekdays
                }
            } else {
                events.append(
                    CalendarEvent(
                        id: alarm.id, title: alarm.title, date: alarm.date,
                        weekdays: alarm.weekdays.isEmpty ? nil : alarm.weekdays))
            }
        }
        next.events = events
        next.formatVersion = 3
        return next
    }

    /// Payload migration: remove the legacy container layer without dropping user content.
    static func flattened(_ original: LibraryState) -> LibraryState {
        var next = original
        for folder in original.folders {
            let existing = next.collections.first { $0.folderID == folder.id }
            var destination = existing?.id
            if destination == nil {
                let collection = Collection(id: folder.id, title: folder.title, fields: [])
                next.collections.append(collection)
                destination = collection.id
            }
            if let destination {
                for note in next.notes.filter({ $0.folderID == folder.id }) {
                    next.records.append(
                        Record(
                            id: note.id, collectionID: destination,
                            title: Localizer(language: .english).text(note.title), markdown: note.markdown,
                            favorite: note.favorite, revision: note.revision, updatedAt: note.updatedAt))
                }
                next.notes.removeAll { $0.folderID == folder.id }
            }
        }
        for index in next.collections.indices { next.collections[index].folderID = nil }
        next.folders = []
        next.formatVersion = 2
        return next
    }

    private func persist(
        _ state: LibraryState, previous: LibraryState? = nil, journal override: LibrarySyncJournal? = nil
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var payloads = [
            "metadata:initialized": Data([1]), "metadata:eventsVersion": Data([3]),
            "metadata:linkTextVersion": Data([1]), "metadata:linkTitleVersion": Data([1]),
        ]
        var retained = Set(payloads.keys)
        func encode<T: Encodable & Equatable & Identifiable>(_ values: [T], previous: [T]?, kind: String) throws
        where T.ID == UUID {
            let old = Dictionary(uniqueKeysWithValues: (previous ?? []).map { ($0.id, $0) })
            for value in values {
                let key = "\(kind):\(value.id.uuidString)"
                retained.insert(key)
                if old[value.id] != value { payloads[key] = try encoder.encode(value) }
            }
        }
        try encode(state.folders, previous: previous?.folders, kind: "folder")
        try encode(state.collections, previous: previous?.collections, kind: "collection")
        try encode(state.records, previous: previous?.records, kind: "record")
        try encode(state.notes, previous: previous?.notes, kind: "note")
        try encode(state.alarms, previous: previous?.alarms, kind: "alarm")
        try encode(state.events ?? [], previous: previous?.events, kind: "event")
        var journal = override ?? syncJournal
        if override == nil, journal.account != nil {
            let changed = Set(payloads.keys).union(Set(entities.keys).subtracting(retained))
            journal.track(Set(changed.filter(LibrarySyncJournal.supports)))
        }
        payloads["metadata:librarySync"] = try encoder.encode(journal)
        retained.insert("metadata:librarySync")
        for (key, value) in payloads {
            if let entity = entities[key] {
                if entity.payload != value { entity.payload = value }
            } else {
                let entity = BlueSchemaV1.StoredItem(key: key, payload: value)
                context.insert(entity)
                entities[key] = entity
            }
        }
        for key in Array(entities.keys) where !retained.contains(key) {
            if let entity = entities.removeValue(forKey: key) { context.delete(entity) }
        }
        do { try context.save() } catch {
            context.rollback()
            entities = Dictionary(
                uniqueKeysWithValues: try context.fetch(FetchDescriptor<BlueSchemaV1.StoredItem>()).map { ($0.key, $0) }
            )
            throw BlueError.saveFailed
        }
        syncJournal = journal
    }

    func saveSyncJournal(_ journal: LibrarySyncJournal) throws {
        try persist(state, previous: state, journal: journal)
    }

    func seedSyncJournal(for account: String) throws {
        guard syncJournal.account == nil else { return }
        var journal = syncJournal
        journal.account = account
        journal.seed(Set(entities.keys.filter(LibrarySyncJournal.supports)))
        try saveSyncJournal(journal)
    }

    func pendingSyncChanges(limit: Int) -> [LibrarySyncChange] {
        syncJournal.entries.keys.sorted().lazy.compactMap { key -> LibrarySyncChange? in
            guard let entry = self.syncJournal.entries[key], entry.pending else { return nil }
            return LibrarySyncChange(
                key: key, version: entry.version, payload: self.entities[key]?.payload, systemFields: entry.systemFields
            )
        }.prefix(limit).map { $0 }
    }

    func applySyncChanges(_ changes: [LibrarySyncChange], cursor: Data) throws {
        var journal = syncJournal
        var next = state
        let decoder = JSONDecoder()

        func apply<T: Decodable & Identifiable>(
            _ change: LibrarySyncChange, id: UUID, to values: inout [T],
            reconcile: (T, T) -> T = { _, incoming in incoming }
        ) throws where T.ID == UUID {
            let index = values.firstIndex { $0.id == id }
            if let payload = change.payload {
                let incoming = try decoder.decode(T.self, from: payload)
                guard incoming.id == id else { throw BlueError.invalidValue }
                if let index { values[index] = reconcile(values[index], incoming) } else { values.append(incoming) }
            } else if let index {
                values.remove(at: index)
            }
        }

        for change in changes {
            guard LibrarySyncJournal.supports(change.key),
                let id = UUID(uuidString: String(change.key.suffix(36)))
            else { throw BlueError.invalidValue }
            guard journal.receive(change) else { continue }
            switch change.key.split(separator: ":").first {
            case "collection": try apply(change, id: id, to: &next.collections)
            case "record":
                try apply(change, id: id, to: &next.records) { old, incoming in
                    guard old != incoming else { return old }
                    var result = incoming
                    result.revision = max(old.revision + 1, incoming.revision)
                    return result
                }
            case "note":
                try apply(change, id: id, to: &next.notes) { old, incoming in
                    guard old != incoming else { return old }
                    var result = incoming
                    result.revision = max(old.revision + 1, incoming.revision)
                    return result
                }
            case "event":
                var events = next.events ?? []
                let prior = events.first { $0.id == id }
                try apply(change, id: id, to: &events) { old, incoming in
                    guard old != incoming else { return old }
                    var result = incoming
                    result.revision = max(old.revision + 1, incoming.revision)
                    return result
                }
                if prior != events.first(where: { $0.id == id }) { journal.queueEventAlert(id) }
                next.events = events
            default: throw BlueError.invalidValue
            }
        }
        next.collections.sort { $0.createdAt < $1.createdAt }
        journal.cursor = cursor
        try persist(next, previous: state, journal: journal)
        if next != state {
            state = next
            generation += 1
        }
    }

    func update(_ mutation: (inout LibraryState) throws -> Void) throws {
        var next = state
        try mutation(&next)
        guard next != state else { return }
        try persist(next, previous: state)
        state = next
        generation += 1
    }

    func saveEvent(_ event: CalendarEvent, expectedRevision: Int?) throws {
        try update { try Self.stageEvent(event, expectedRevision: expectedRevision, in: &$0) }
    }

    static func stageEvent(_ event: CalendarEvent, expectedRevision: Int?, in state: inout LibraryState) throws {
        try Validation.event(event)
        var events = state.events ?? []
        var saved = event
        if let index = events.firstIndex(where: { $0.id == event.id }) {
            guard events[index].revision == expectedRevision else { throw BlueError.staleRevision }
            saved.revision = events[index].revision + 1
            events[index] = saved
        } else {
            guard expectedRevision == nil, saved.revision == 0 else { throw BlueError.staleRevision }
            events.append(saved)
        }
        state.events = events
    }

    func confirmDeletion(_ pending: PendingDeletion) throws {
        try update { try Self.stageDeletion(pending, in: &$0) }
    }

    func confirmRecordDeletions(in collectionID: UUID, revisions: [UUID: Int]) throws {
        guard !revisions.isEmpty else { return }
        try update { state in
            let current = state.records.filter { revisions[$0.id] != nil }
            guard current.count == revisions.count,
                current.allSatisfy({ record in
                    record.collectionID == collectionID
                        && revisions[record.id] == record.revision
                })
            else { throw BlueError.staleRevision }
            state.records.removeAll { revisions[$0.id] != nil }
        }
    }

    static func stageDeletion(_ pending: PendingDeletion, in state: inout LibraryState) throws {
        switch pending.kind {
        case "record":
            guard let revision = pending.revision,
                state.records.first(where: { $0.id == pending.id })?.revision == revision
            else { throw BlueError.staleRevision }
            state.records.removeAll { $0.id == pending.id }
        case "note":
            guard let revision = pending.revision,
                state.notes.first(where: { $0.id == pending.id })?.revision == revision
            else { throw BlueError.staleRevision }
            state.notes.removeAll { $0.id == pending.id }
        case "event":
            guard let revision = pending.revision,
                state.events?.first(where: { $0.id == pending.id })?.revision == revision
            else { throw BlueError.staleRevision }
            state.events?.removeAll { $0.id == pending.id }
        case "collection":
            guard let collection = pending.collection, let revisions = pending.recordRevisions,
                state.collections.first(where: { $0.id == pending.id }) == collection,
                Dictionary(
                    uniqueKeysWithValues: state.records.filter { $0.collectionID == pending.id }.map {
                        ($0.id, $0.revision)
                    }) == revisions
            else { throw BlueError.staleRevision }
            state.records.removeAll { $0.collectionID == pending.id }
            state.collections.removeAll { $0.id == pending.id }
        default: throw BlueError.invalidValue
        }
    }

    func record(_ id: UUID) -> Record? { state.records.first { $0.id == id } }
    func collection(_ id: UUID) -> Collection? { state.collections.first { $0.id == id } }
    func records(in id: UUID) -> [Record] { state.records.filter { $0.collectionID == id } }

    func saveRecord(_ record: Record, expectedRevision: Int?, editingName: Bool = false) throws {
        try update {
            try Self.stageRecord(record, expectedRevision: expectedRevision, editingName: editingName, in: &$0)
        }
    }

    static func stageRecord(
        _ record: Record, expectedRevision: Int?, editingName: Bool = false, in state: inout LibraryState
    ) throws {
        try Validation.title(record.title)
        guard let collection = state.collections.first(where: { $0.id == record.collectionID }) else {
            throw BlueError.missing
        }
        for (id, value) in record.values {
            guard let field = collection.fields.first(where: { $0.id == id }) else { throw BlueError.invalidValue }
            try Validation.field(field, value: value)
        }
        var saved = editingName ? record : SavedWebLink.migratingTitle(of: record, fields: collection.fields)
        saved.revision = record.revision
        saved.updatedAt = Date()
        if let index = state.records.firstIndex(where: { $0.id == record.id }) {
            guard expectedRevision == state.records[index].revision else { throw BlueError.staleRevision }
            saved.revision = state.records[index].revision + 1
            state.records[index] = saved
        } else {
            guard expectedRevision == nil else { throw BlueError.missing }
            state.records.append(saved)
        }
    }

    func setValue(recordID: UUID, fieldID: String, value: FieldValue?, revision: Int) throws {
        guard var record = record(recordID) else { throw BlueError.missing }
        record.values[fieldID] = value
        if collection(record.collectionID)?.fields.first(where: { $0.id == fieldID })?.kind == .favorite {
            record.favorite = value?.flag ?? false
        }
        try saveRecord(record, expectedRevision: revision)
    }

    func createCollection(title: String, fields: [FieldDefinition], folderID: UUID? = nil) throws -> UUID {
        try Validation.title(title)
        let collection = Collection(folderID: folderID, title: .user(title), fields: fields)
        try Validation.collection(collection)
        try update { state in
            state.collections.append(collection)
        }
        return collection.id
    }

    func saveCollection(_ collection: Collection) throws {
        try update { try Self.stageCollection(collection, in: &$0) }
    }

    static func stageCollection(_ collection: Collection, in state: inout LibraryState) throws {
        try Validation.collection(collection)
        guard let index = state.collections.firstIndex(where: { $0.id == collection.id }) else {
            throw BlueError.missing
        }
        let schemaChanged = state.collections[index].fields != collection.fields
        state.collections[index] = collection
        guard schemaChanged else { return }
        for index in state.records.indices where state.records[index].collectionID == collection.id {
            let old = state.records[index].values
            state.records[index].values = old.filter { key, value in
                guard let field = collection.fields.first(where: { $0.id == key }) else { return false }
                return (try? Validation.field(field, value: value)) != nil
            }
            state.records[index].revision += 1
        }
    }

    func saveNote(_ note: Note, expectedRevision: Int?) throws {
        try update { try Self.stageNote(note, expectedRevision: expectedRevision, in: &$0) }
    }

    func toggleNotePrivacy(_ id: UUID, expectedRevision: Int) throws {
        guard var note = state.notes.first(where: { $0.id == id }) else { throw BlueError.missing }
        note.isPrivate = note.isPrivate == true ? nil : true
        try saveNote(note, expectedRevision: expectedRevision)
    }

    static func stageNote(_ note: Note, expectedRevision: Int?, in state: inout LibraryState) throws {
        if note.title.key == nil {
            try Validation.title(note.title.english)
            try Validation.title(note.title.spanish)
        }
        guard note.markdown.english.count <= 20_000, note.markdown.spanish.count <= 20_000 else {
            throw BlueError.invalidValue
        }
        var saved = note
        saved.updatedAt = Date()
        if let index = state.notes.firstIndex(where: { $0.id == note.id }) {
            guard expectedRevision == state.notes[index].revision else { throw BlueError.staleRevision }
            saved.revision += 1
            state.notes[index] = saved
        } else {
            guard expectedRevision == nil else { throw BlueError.missing }
            state.notes.append(saved)
        }
    }

    func saveFolder(_ folder: Folder) throws {
        try Validation.folder(parentID: folder.parentID, in: state.folders)
        guard folder.parentID != folder.id else { throw BlueError.folderDepth }
        if folder.parentID != nil && state.folders.contains(where: { $0.parentID == folder.id }) {
            throw BlueError.folderDepth
        }
        try update { state in
            if let index = state.folders.firstIndex(where: { $0.id == folder.id }) {
                state.folders[index] = folder
            } else {
                state.folders.append(folder)
            }
        }
    }

    func deleteFolder(_ id: UUID) throws {
        guard state.folders.contains(where: { $0.id == id }) else { throw BlueError.missing }
        let folderIDs = Set([id] + state.folders.filter { $0.parentID == id }.map(\.id))
        let collectionIDs = Set(state.collections.filter { $0.folderID.map(folderIDs.contains) ?? false }.map(\.id))
        try update { state in
            state.records.removeAll { collectionIDs.contains($0.collectionID) }
            state.collections.removeAll { collectionIDs.contains($0.id) }
            state.notes.removeAll { $0.folderID.map(folderIDs.contains) ?? false }
            state.folders.removeAll { folderIDs.contains($0.id) }
        }
    }

    func export() throws -> Data {
        var exported = state
        let privateCollections = Set(state.collections.filter { $0.isPrivate == true }.map(\.id))
        exported.collections.removeAll { privateCollections.contains($0.id) }
        exported.records.removeAll { privateCollections.contains($0.collectionID) }
        exported.notes.removeAll { $0.isPrivate == true }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(exported)
    }

    @discardableResult
    func importPendingLibrary(in directory: URL = .applicationSupportDirectory) throws -> Bool {
        let packet = directory.appending(path: "Incoming.blueimport")
        guard FileManager.default.fileExists(atPath: packet.path) else { return false }
        guard let size = try packet.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 10_000_000 else {
            throw BlueError.invalidValue
        }
        try importBackup(Data(contentsOf: packet, options: .mappedIfSafe))
        try FileManager.default.removeItem(at: packet)
        return true
    }

    /// Only the paired-device handoff reads this file from the app's private container.
    /// Its exact collection snapshots and record revisions were reviewed before transfer.
    struct ReviewedCollectionRemoval: Codable {
        let version: Int
        let requiredCollections: [UUID]
        let removals: [PendingDeletion]
    }

    @discardableResult
    func removeReviewedCollections(in directory: URL = .applicationSupportDirectory) throws -> Bool {
        let url = directory.appending(path: "ReviewedCollections.blueremoval")
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 10_000_000 else {
            throw BlueError.invalidValue
        }
        let packet = try JSONDecoder().decode(ReviewedCollectionRemoval.self, from: Data(contentsOf: url))
        let required = Set(packet.requiredCollections)
        let ids = Set(packet.removals.map(\.id))
        guard packet.version == 1, (1...100).contains(ids.count), ids.count == packet.removals.count,
            !required.isEmpty, required.isDisjoint(with: ids),
            packet.removals.allSatisfy({
                $0.kind == "collection" && $0.collection?.id == $0.id && $0.recordRevisions != nil
            })
        else { throw BlueError.invalidValue }

        try update { state in
            guard required.isSubset(of: Set(state.collections.map(\.id))) else { throw BlueError.missing }
            for removal in packet.removals where state.collections.contains(where: { $0.id == removal.id }) {
                try Self.stageDeletion(removal, in: &state)
            }
        }
        try FileManager.default.removeItem(at: url)
        return true
    }

    /// Add collections and notes from a version 2 export in one save. Keep local edits and alarm state.
    func importBackup(_ data: Data) throws {
        guard data.count <= 10_000_000 else { throw BlueError.invalidValue }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(LibraryState.self, from: data)
        guard (2...3).contains(backup.formatVersion), backup.folders.isEmpty,
            Set(backup.collections.map(\.id)).count == backup.collections.count,
            Set(backup.records.map(\.id)).count == backup.records.count,
            Set(backup.notes.map(\.id)).count == backup.notes.count
        else { throw BlueError.invalidValue }

        let currentCollections = Set(state.collections.map(\.id))
        let currentRecords = Set(state.records.map(\.id))
        let currentNotes = Set(state.notes.map(\.id))
        let collections = backup.collections.filter { !currentCollections.contains($0.id) }
        let byID = Dictionary(uniqueKeysWithValues: (state.collections + collections).map { ($0.id, $0) })
        let records = backup.records.filter { !currentRecords.contains($0.id) }
        guard records.allSatisfy({ byID[$0.collectionID] != nil }) else { throw BlueError.invalidValue }
        let notes = backup.notes.filter { !currentNotes.contains($0.id) }
        for collection in collections {
            guard collection.folderID == nil else { throw BlueError.invalidValue }
            try Validation.collection(collection)
        }
        for record in records {
            try Validation.title(record.title)
            for (id, value) in record.values {
                guard let field = byID[record.collectionID]?.fields.first(where: { $0.id == id }) else {
                    throw BlueError.invalidValue
                }
                try Validation.field(field, value: value)
            }
        }
        for note in notes {
            guard note.folderID == nil, note.markdown.english.count <= 20_000, note.markdown.spanish.count <= 20_000
            else { throw BlueError.invalidValue }
            if note.title.key == nil {
                try Validation.title(note.title.english)
                try Validation.title(note.title.spanish)
            }
        }
        try update { state in
            state.collections += collections
            state.records += records.map { record in
                let collection = byID[record.collectionID]
                return SavedWebLink.migratingTitle(
                    of: Self.mergingLinkLines(in: record, collection: collection), fields: collection?.fields ?? [])
            }
            state.notes += notes
        }
    }
}
