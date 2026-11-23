import Foundation
import Testing

@testable import Blue

@MainActor
struct LibrarySyncTests {
    @Test func syncPreservesCoversPrivateContentTypedFieldsAndEventIntent() throws {
        let phone = try LibraryStore(inMemory: true)
        var collection = Collection(title: .user("Film"), fields: [], isPrivate: true)
        collection.artwork = CollectionArtwork(jpeg: Data([0xff, 0xd8, 0xff, 0xd9]))
        let record = Record(
            collectionID: collection.id, title: "Film", markdown: .user("Line one\nLine two"),
            values: ["director": .text("Example")], favorite: true)
        let note = Note(title: .user("Private"), markdown: .user("One\nTwo"), isPrivate: true)
        let event = CalendarEvent(
            title: "Breakfast", date: .now.addingTimeInterval(3_600), notes: "Call first",
            weekdays: [2, 5], notification: true)
        try phone.seedSyncJournal(for: "account")
        try phone.update {
            $0.collections = [collection]
            $0.records = [record]
            $0.notes = [note]
            $0.events = [event]
            $0.alarms = [SavedAlarm(id: event.id, title: event.title, date: event.date, enabled: true)]
        }

        let mac = try LibraryStore(inMemory: true)
        try mac.seedSyncJournal(for: "account")
        #expect(mac.pendingSyncChanges(limit: 10).isEmpty)
        try mac.applySyncChanges(phone.pendingSyncChanges(limit: 10), cursor: Data([1]))
        #expect(mac.state.collections == [collection])
        #expect(mac.state.records == [record])
        #expect(mac.state.notes == [note])
        #expect(mac.state.events == [event])
        #expect(mac.state.alarms.isEmpty)
        #expect(mac.syncJournal.pendingEventAlerts == [event.id])
        #expect(mac.pendingSyncChanges(limit: 10).isEmpty)
    }

    @Test func localEditsOutliveRestartAndSurviveAnEarlierUploadAcknowledgment() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "library")
        let id = UUID()
        var sent: LibrarySyncChange
        do {
            let store = try LibraryStore(url: url)
            try store.seedSyncJournal(for: "account")
            let note = Note(id: id, title: .user("Reading"), markdown: .user("First edit"))
            try store.update { $0.notes = [note] }
            sent = try #require(store.pendingSyncChanges(limit: 1).first)
            try store.update { $0.notes[0].markdown = .user("Second edit") }
        }
        let store = try LibraryStore(url: url)
        var journal = store.syncJournal
        journal.acknowledge(sent)
        try store.saveSyncJournal(journal)
        let latest = try #require(store.pendingSyncChanges(limit: 1).first)
        #expect(latest.version > sent.version)
        #expect(store.state.notes.first?.markdown == .user("Second edit"))
        #expect(store.syncJournal.account == "account")
    }

    @Test func remoteChangesWinOverAnUneditedInitialCopyAndTombstonesStayDeleted() throws {
        let phone = try LibraryStore(inMemory: true)
        let mac = try LibraryStore(inMemory: true)
        let note = Note(title: .user("Reading"), markdown: .user("Original"))
        for store in [phone, mac] {
            try store.update { $0.notes = [note] }
            try store.seedSyncJournal(for: "account")
        }
        let initial = try #require(mac.pendingSyncChanges(limit: 1).first)
        try phone.update {
            $0.notes[0].markdown = .user("Changed on iPhone")
            $0.notes[0].revision += 1
        }
        try mac.applySyncChanges(phone.pendingSyncChanges(limit: 1), cursor: Data([1]))
        #expect(mac.state.notes.first?.markdown == .user("Changed on iPhone"))
        #expect(mac.pendingSyncChanges(limit: 1).isEmpty)
        try phone.update { $0.notes = [] }
        let deleted = try #require(phone.pendingSyncChanges(limit: 1).first)
        #expect(deleted.payload == nil)
        try mac.applySyncChanges([deleted, initial], cursor: Data([2]))
        #expect(mac.state.notes.isEmpty)
        #expect(mac.pendingSyncChanges(limit: 1).isEmpty)
    }

    @Test func invalidPageLeavesDataAndCursorUnchanged() throws {
        let store = try LibraryStore(inMemory: true)
        try store.seedSyncJournal(for: "account")
        let note = Note(title: .user("Reading"), markdown: .user("Original"))
        let version = LibrarySyncJournal.Version(time: 1, writer: UUID())
        let valid = LibrarySyncChange(
            key: "note:\(note.id.uuidString)", version: version,
            payload: try JSONEncoder().encode(note), systemFields: Data([1]))
        let invalid = LibrarySyncChange(
            key: "note:\(UUID().uuidString)", version: version, payload: valid.payload, systemFields: Data([2]))
        #expect(throws: BlueError.invalidValue) {
            try store.applySyncChanges([valid, invalid], cursor: Data([3]))
        }
        #expect(store.state.notes.isEmpty)
        #expect(store.syncJournal.entries.isEmpty)
        #expect(store.syncJournal.cursor == nil)
    }
}
