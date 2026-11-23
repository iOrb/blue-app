import CloudKit
import Observation
import UIKit

@MainActor
@Observable
final class LibraryCloudSync {
    static let previewBundleID = "app.iorb.blue.preview"
    private static let preference = "blue.icloud.syncEnabled"
    private static let containerID = "iCloud.app.iorb.blue"
    private let zoneID: CKRecordZone.ID
    fileprivate static let subscriptionID = "blue-library-v1"
    private let subscriptionID: String
    private static let recordType = "LibraryItemV1"

    private(set) var enabled = UserDefaults.standard.bool(forKey: preference)
    private(set) var lastSync: Date?
    private(set) var errorKey: String?
    private(set) var isSyncing = false
    private var store: LibraryStore?
    private var operation: Task<Bool, Never>?
    private var requested = false

    init() {
        zoneID = CKRecordZone.ID(zoneName: "BlueLibraryV1")
        subscriptionID = Self.subscriptionID
    }

    #if DEBUG
        private init(zoneID: CKRecordZone.ID, subscriptionID: String) {
            self.zoneID = zoneID
            self.subscriptionID = subscriptionID
            enabled = true
        }

        static func verifyDevelopmentContainer() async throws {
            let container = CKContainer(identifier: containerID)
            guard try await container.accountStatus() == .available else { throw SyncError.noAccount }
            let database = container.privateCloudDatabase
            let suffix = UUID().uuidString
            let zone = CKRecordZone.ID(zoneName: "BlueVerification-" + suffix)
            let subscription = "blue-verification-" + suffix
            let first = LibraryCloudSync(zoneID: zone, subscriptionID: subscription)
            let second = LibraryCloudSync(zoneID: zone, subscriptionID: subscription)
            let origin = try LibraryStore(inMemory: true)
            let replica = try LibraryStore(inMemory: true)
            let note = Note(title: .user("Blue sync verification"), markdown: .user("A temporary test note"))
            try origin.update { $0.notes = [note] }
            do {
                try await first.exchange(with: origin)
                try await second.exchange(with: replica)
                guard replica.state.notes == [note] else { throw SyncError.incomplete }
                try replica.update {
                    $0.notes[0].markdown = .user("Edited on the second client")
                    $0.notes[0].revision += 1
                }
                try await second.exchange(with: replica)
                try await first.exchange(with: origin)
                guard origin.state.notes.first?.markdown == .user("Edited on the second client") else {
                    throw SyncError.incomplete
                }
                try origin.update { $0.notes = [] }
                try await first.exchange(with: origin)
                try await second.exchange(with: replica)
                guard replica.state.notes.isEmpty else { throw SyncError.incomplete }
            } catch {
                _ = try? await database.deleteSubscription(withID: subscription)
                _ = try? await database.deleteRecordZone(withID: zone)
                throw error
            }
            _ = try await database.deleteSubscription(withID: subscription)
            _ = try await database.deleteRecordZone(withID: zone)
        }
    #endif

    var available: Bool {
        #if targetEnvironment(simulator)
            false
        #elseif DEBUG
            Bundle.main.bundleIdentifier != Self.previewBundleID
        #else
            true
        #endif
    }

    func attach(to store: LibraryStore) {
        self.store = store
        if available, enabled { UIApplication.shared.registerForRemoteNotifications() }
    }

    func setEnabled(_ value: Bool) {
        guard available else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.preference)
        errorKey = nil
        if value {
            UIApplication.shared.registerForRemoteNotifications()
            Task { await synchronize() }
        } else {
            requested = false
            operation?.cancel()
        }
    }

    func accountDidChange() {
        guard enabled else { return }
        operation?.cancel()
        Task { await synchronize() }
    }

    @discardableResult
    func synchronize() async -> Bool {
        guard available, enabled, let store else { return false }
        if let operation {
            requested = true
            return await operation.value
        }

        let task = Task {
            isSyncing = true
            defer { isSyncing = false }
            let before = store.generation
            do {
                repeat {
                    requested = false
                    try await exchange(with: store)
                    try checkEnabled()
                    lastSync = .now
                    errorKey = nil
                } while requested
            } catch is CancellationError {
                // Re-enabling before a cancelled request returns queues a fresh pass below.
            } catch let error as SyncError {
                errorKey = error.key
            } catch {
                errorKey = "icloud.failed"
            }
            return before != store.generation
        }
        operation = task
        let changed = await task.value
        operation = nil
        if task.isCancelled, requested, enabled { return await synchronize() || changed }
        return changed
    }

    private func checkEnabled() throws {
        try Task.checkCancellation()
        guard enabled else { throw CancellationError() }
    }

    private func exchange(with store: LibraryStore) async throws {
        let container = CKContainer(identifier: Self.containerID)
        let status = try await container.accountStatus()
        guard status == .available else { throw SyncError.noAccount }
        let account = try await container.userRecordID().recordName
        try checkEnabled()
        if let bound = store.syncJournal.account, bound != account { throw SyncError.accountChanged }
        try store.seedSyncJournal(for: account)
        let database = container.privateCloudDatabase

        if !store.syncJournal.zoneCreated {
            do {
                _ = try await database.recordZone(for: zoneID)
            } catch let error as CKError where error.code == .zoneNotFound {
                try checkEnabled()
                _ = try await database.save(CKRecordZone(zoneID: zoneID))
            }
            try checkEnabled()
            var journal = store.syncJournal
            journal.zoneCreated = true
            try store.saveSyncJournal(journal)
        }

        if !store.syncJournal.subscribed {
            let subscription = CKDatabaseSubscription(subscriptionID: subscriptionID)
            let notification = CKSubscription.NotificationInfo()
            notification.shouldSendContentAvailable = true
            subscription.notificationInfo = notification
            _ = try await database.save(subscription)
            try checkEnabled()
            var journal = store.syncJournal
            journal.subscribed = true
            try store.saveSyncJournal(journal)
        }

        // Always pull first. Conflicts caused by another device writing between pull and push
        // leave the affected changes pending and are resolved against its next increment.
        for attempt in 0..<3 {
            try await pull(from: database, into: store)
            let current = try await container.userRecordID().recordName
            guard current == account else { throw SyncError.accountChanged }
            if try await push(to: database, from: store) { return }
            if attempt == 2 { throw SyncError.incomplete }
        }
    }

    private func pull(from database: CKDatabase, into store: LibraryStore) async throws {
        var token: CKServerChangeToken?
        if let cursor = store.syncJournal.cursor {
            token = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: cursor)
        }
        var more = true
        while more {
            try checkEnabled()
            let page:
                (
                    modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, any Error>],
                    deletions: [CKDatabase.RecordZoneChange.Deletion],
                    changeToken: CKServerChangeToken, moreComing: Bool
                )
            do {
                page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token, resultsLimit: 30)
            } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
                token = nil
                continue
            } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
                throw SyncError.zoneMissing
            }
            try checkEnabled()
            // Blue deletes by writing a tombstone. An externally removed CloudKit record
            // must not erase the local library or trigger an accidental re-upload.
            guard page.deletions.isEmpty else { throw SyncError.zoneMissing }
            let changes = try page.modificationResultsByID.values.map { try decode($0.get().record) }
            let cursor = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
            try store.applySyncChanges(changes, cursor: cursor)
            token = page.changeToken
            more = page.moreComing
        }
    }

    private func push(to database: CKDatabase, from store: LibraryStore) async throws -> Bool {
        while true {
            try checkEnabled()
            let changes = store.pendingSyncChanges(limit: 12)
            guard !changes.isEmpty else { return true }
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temp) }
            let records = try changes.map { try encode($0, in: temp) }
            let results = try await database.modifyRecords(
                saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false)
            try checkEnabled()
            var journal = store.syncJournal
            var conflicts = false
            var failure: (any Error)?
            for change in changes {
                do {
                    let id = CKRecord.ID(recordName: change.key, zoneID: zoneID)
                    guard let result = results.saveResults[id] else { throw SyncError.incomplete }
                    let saved = try result.get()
                    journal.acknowledge(
                        LibrarySyncChange(
                            key: change.key, version: change.version, payload: nil,
                            systemFields: Self.archive(saved)))
                } catch let error as CKError where error.code == .serverRecordChanged {
                    conflicts = true
                } catch {
                    failure = error
                }
            }
            try store.saveSyncJournal(journal)
            if let failure { throw failure }
            if conflicts { return false }
        }
    }

    private static func archive(_ record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    private func decode(_ record: CKRecord) throws -> LibrarySyncChange {
        let key = record.recordID.recordName
        guard record.recordType == Self.recordType, record.recordID.zoneID == zoneID, LibrarySyncJournal.supports(key),
            let time = (record["version"] as? NSNumber)?.int64Value, time >= 0, time < Int64.max - 1,
            let writerID = record["writer"] as? String, let writer = UUID(uuidString: writerID),
            let deleted = (record["deleted"] as? NSNumber)?.boolValue
        else { throw SyncError.incomplete }
        var payload: Data?
        if !deleted {
            guard let url = (record["payload"] as? CKAsset)?.fileURL,
                let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                (1...5_000_000).contains(fileSize)
            else { throw SyncError.incomplete }
            payload = try Data(contentsOf: url, options: .mappedIfSafe)
        }
        return LibrarySyncChange(
            key: key, version: .init(time: time, writer: writer), payload: payload, systemFields: Self.archive(record))
    }

    private func encode(_ change: LibrarySyncChange, in directory: URL) throws -> CKRecord {
        let id = CKRecord.ID(recordName: change.key, zoneID: zoneID)
        let record: CKRecord
        if let systemFields = change.systemFields {
            let unarchiver = try NSKeyedUnarchiver(forReadingFrom: systemFields)
            unarchiver.requiresSecureCoding = true
            defer { unarchiver.finishDecoding() }
            guard let existing = CKRecord(coder: unarchiver), existing.recordID == id else {
                throw SyncError.incomplete
            }
            record = existing
        } else {
            record = CKRecord(recordType: Self.recordType, recordID: id)
        }
        record["version"] = NSNumber(value: change.version.time)
        record["writer"] = change.version.writer.uuidString
        record["deleted"] = NSNumber(value: change.payload == nil)
        if let payload = change.payload {
            let file = directory.appendingPathComponent(UUID().uuidString)
            try payload.write(to: file, options: .completeFileProtection)
            record["payload"] = CKAsset(fileURL: file)
        } else {
            record["payload"] = nil
        }
        return record
    }

    private enum SyncError: Error {
        case noAccount, accountChanged, zoneMissing, incomplete

        var key: String {
            switch self {
            case .noAccount: "icloud.noAccount"
            case .accountChanged: "icloud.accountChanged"
            case .zoneMissing: "icloud.zoneMissing"
            case .incomplete: "icloud.failed"
            }
        }
    }
}

@MainActor
final class BlueAppDelegate: NSObject, UIApplicationDelegate {
    weak var cloud: LibraryCloudSync?

    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        guard
            CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID
                == LibraryCloudSync.subscriptionID,
            let cloud
        else { return .noData }
        return await cloud.synchronize() ? .newData : .noData
    }
}
