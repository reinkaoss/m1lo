import CharacterEngine
import Foundation
import GRDB
import Testing
@testable import Milo

@MainActor
struct BackupTests {
    /// An app model whose safety copies go to a temporary folder, never the real app's.
    private func model() throws -> AppModel {
        AppModel(db: try AppDatabase.inMemory(), notifications: FakeNotifications(), safetyDirectory: tempURL("x").deletingLastPathComponent())
    }

    private func tempURL(_ name: String = "backup.sqlite") -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "milo-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: name)
    }

    @Test func exportThenImportRestoresEverything() throws {
        // Original data: a custom Milo and two conversations.
        let source = try model()
        var look = CharacterAppearance.default
        look.bodyShape = .ghost; look.paletteID = "palette.sky"; look.accessoryIDs = ["acc.glasses"]
        try source.profile.save(name: "Pip", appearance: look)
        source.chat.seedTestMessages(40)
        source.chat.startNewConversation()
        source.chat.seedTestMessages(6)

        let file = tempURL()
        try source.db!.exportBackup(to: file)
        #expect(try AppDatabase.inspectBackup(at: file) == BackupSummary(schemaVersion: AppDatabase.schemaVersion, characterName: "Pip", conversations: 2, messages: 46))

        // A different install with other data gets fully replaced.
        let target = try model()
        target.chat.seedTestMessages(3)
        let safety = tempURL("safety").deletingLastPathComponent().appending(path: "safety")
        _ = try target.db!.restoreBackup(from: file, safetyDirectory: safety)
        target.profile.reload(); target.chat.reload()

        #expect(target.profile.profile == source.profile.profile)
        #expect(try target.db!.conversations().map(\.id) == (try source.db!.conversations().map(\.id)))
        for c in try source.db!.conversations() {
            #expect(try target.db!.messages(in: c.id) == (try source.db!.messages(in: c.id)))
        }
        // The data that was replaced is still available as a safety copy.
        let copies = try FileManager.default.contentsOfDirectory(at: safety, includingPropertiesForKeys: nil)
        #expect(copies.count == 1)
        #expect(try AppDatabase.inspectBackup(at: copies[0]).messages == 3)
    }

    @Test func restoreThroughAppModelReloadsTheScreens() throws {
        let source = try model()
        try source.profile.save(name: "Restored", appearance: .default)
        source.chat.seedTestMessages(4)
        let file = tempURL()
        try source.db!.exportBackup(to: file)

        let target = try model()
        let summary = try target.restore(from: file)
        #expect(summary.messages == 4)
        #expect(target.profile.profile.name == "Restored")
        #expect(target.chat.messages.count == 4)
        #expect(target.chat.personaName == "Restored")
    }

    @Test func olderBackupsAreMigratedUp() throws {
        // A Phase 2 database: only the first migration.
        let file = tempURL()
        let old = try DatabaseQueue(path: file.path)
        try AppDatabase.migrator.migrate(old, upTo: "v1_characterProfile")
        var p = CharacterProfile.makeDefault(); p.name = "Old Milo"
        try old.write { db in
            try db.execute(sql: "INSERT INTO characterProfile VALUES (?, 1, ?, ?, 0, 0)",
                           arguments: [p.id.uuidString, p.name, try AppearanceCodec.encode(p.appearance)])
        }
        try old.close()
        #expect(try AppDatabase.inspectBackup(at: file).schemaVersion == 1)

        let target = try model()
        _ = try target.restore(from: file)
        #expect(target.profile.profile.name == "Old Milo")
        target.chat.seedTestMessages(2)   // chat tables exist after migrating
        #expect(target.chat.messages.count == 2)
    }

    @Test func newerBackupsAreRefused() throws {
        let file = tempURL()
        let newer = try AppDatabase(DatabaseQueue(path: file.path))
        try newer.writer.write { db in
            try db.execute(sql: "UPDATE schemaInfo SET version = 7")
            try db.execute(sql: "INSERT INTO grdb_migrations VALUES ('v7_future')")
        }
        try newer.writer.close()
        #expect(throws: BackupError.newerVersion(7)) { try AppDatabase.inspectBackup(at: file) }

        let target = try model()
        target.chat.seedTestMessages(2)
        #expect(throws: BackupError.self) { try target.restore(from: file) }
        #expect(target.chat.messages.count == 2)   // untouched
    }

    @Test func randomFilesAreRefused() throws {
        let file = tempURL("notes.sqlite")
        try Data("just some text".utf8).write(to: file)
        #expect(throws: BackupError.notAMiloBackup) { try AppDatabase.inspectBackup(at: file) }

        let foreign = tempURL("other.sqlite")
        let q = try DatabaseQueue(path: foreign.path)
        try q.write { try $0.execute(sql: "CREATE TABLE recipes (name TEXT)") }
        try q.close()
        #expect(throws: BackupError.notAMiloBackup) { try AppDatabase.inspectBackup(at: foreign) }
    }
}
