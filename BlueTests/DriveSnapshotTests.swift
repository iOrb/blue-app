import CryptoKit
import Foundation
import Testing

@testable import Blue

struct DriveSnapshotTests {
    @Test func anotherDeviceCanReadTheFileWithTheAccountRecoveryKey() throws {
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var state = LibraryState()
        state.notes = [Note(title: .user("Private fixture"), markdown: .user("Saved on the phone"), isPrivate: true)]
        state.events = [CalendarEvent(title: "Coffee", date: .now, weekdays: [2, 5])]
        let collection = Collection(
            title: .user("Bookmarks"), fields: [FieldDefinition(id: "url", label: .user("Links"), kind: .text)],
            isPrivate: true)
        state.collections = [collection]
        state.records = [
            Record(
                collectionID: collection.id, title: "Programme", markdown: .user("Keep my notes"),
                values: ["url": .text("Programme — https://example.com/one\nTickets — https://example.com/two")])
        ]
        let snapshot = AppBackupSnapshot(
            library: state, preferences: ["blue.language": "es"], credentials: ["openai": "example-secret"])
        let uploadedFile = try DriveSnapshotEnvelope.seal(snapshot, keyID: "accountKeyID", key: key)
        #expect(uploadedFile.range(of: Data("Saved on the phone".utf8)) == nil)
        #expect(uploadedFile.range(of: Data("example-secret".utf8)) == nil)
        let otherDevice = try DriveSnapshotEnvelope.decode(Data(uploadedFile))
        #expect(otherDevice.keyID == "accountKeyID")
        #expect(try otherDevice.open(key: key) == snapshot)
        let wrongKey = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        #expect(throws: (any Error).self) { try otherDevice.open(key: wrongKey) }
    }

    @MainActor @Test func plainExportOmitsPrivateEntriesAndImportsOlderEntriesAsVisible() throws {
        let store = try LibraryStore(inMemory: true)
        let visible = Collection(title: .user("Visible collection"), fields: [])
        let hidden = Collection(title: .user("Hidden collection"), fields: [], isPrivate: true)
        let visibleNote = Note(title: .user("Visible note"), markdown: .user("Sample"))
        let hiddenNote = Note(title: .user("Hidden note"), markdown: .user("Private text"), isPrivate: true)
        let visibleRecord = Record(collectionID: visible.id, title: "Visible record")
        let hiddenRecord = Record(collectionID: hidden.id, title: "Hidden record")
        try store.update {
            $0.collections = [visible, hidden]
            $0.notes = [visibleNote, hiddenNote]
            $0.records = [visibleRecord, hiddenRecord]
        }
        let data = try store.export()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let exported = try decoder.decode(LibraryState.self, from: data)
        #expect(exported.collections.map(\.id) == [visible.id])
        #expect(exported.notes.map(\.id) == [visibleNote.id])
        #expect(exported.records.map(\.id) == [visibleRecord.id])
        #expect(exported.collections.first?.isPrivate == nil)
        #expect(exported.notes.first?.isPrivate == nil)
        #expect(store.state.notes.contains(hiddenNote))
    }
}
