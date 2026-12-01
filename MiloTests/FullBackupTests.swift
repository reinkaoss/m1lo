import CharacterEngine
import Foundation
import Testing
import UIKit
@testable import Milo

private func temp(_ name: String) -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "milo-fb-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u.appending(path: name)
}

struct BackupArchiveTests {
    private func sampleFiles() throws -> [(path: String, url: URL)] {
        let a = temp("a.bin"), b = temp("b.txt")
        try Data((0..<(3 * BackupArchive.chunkSize + 123)).map { UInt8($0 % 253) }).write(to: a)   // spans several blocks
        try Data("hello".utf8).write(to: b)
        return [("milo.sqlite", a), ("Library/b.txt", b)]
    }

    @Test(arguments: [nil, "correct horse battery staple"])
    func roundTrip(passphrase: String?) throws {
        let files = try sampleFiles()
        let out = temp("x.milobackup")
        try BackupArchive.write(to: out, files: files, settings: ["k": "v"], schemaVersion: 5, appVersion: "0.9.0", passphrase: passphrase)
        #expect(BackupArchive.isArchive(out))
        #expect(BackupArchive.isEncrypted(out) == (passphrase != nil))
        let folder = temp("restore")
        let m = try BackupArchive.extract(out, passphrase: passphrase, to: folder)
        #expect(m.settings == ["k": "v"] && m.schemaVersion == 5 && m.files.count == 2)
        for f in files { #expect(try Data(contentsOf: folder.appending(path: f.path)) == Data(contentsOf: f.url)) }
    }

    @Test func wrongPassphraseFailsCleanly() throws {
        let out = temp("x.milobackup")
        try BackupArchive.write(to: out, files: try sampleFiles(), settings: [:], schemaVersion: 5, appVersion: "x", passphrase: "right one")
        #expect(throws: BackupArchive.Failure.wrongPassphrase) { try BackupArchive.manifest(of: out, passphrase: "wrong one") }
        #expect(throws: BackupArchive.Failure.needsPassphrase) { try BackupArchive.manifest(of: out, passphrase: nil) }
        #expect(try BackupArchive.manifest(of: out, passphrase: "right one").files.count == 2)
    }

    @Test func encryptedContentIsNotReadable() throws {
        let marker = temp("m.txt")
        try Data("MY SECRET DIARY ENTRY".utf8).write(to: marker)
        let out = temp("x.milobackup")
        try BackupArchive.write(to: out, files: [("milo.sqlite", marker)], settings: ["name": "Victoria"], schemaVersion: 5,
                                appVersion: "x", passphrase: "pass")
        let raw = try Data(contentsOf: out)
        #expect(raw.range(of: Data("MY SECRET".utf8)) == nil)
        #expect(raw.range(of: Data("Victoria".utf8)) == nil)
        #expect(raw.range(of: Data("milo.sqlite".utf8)) == nil)   // even the file list is hidden
    }

    @Test func tamperingAndTruncationAreDetected() throws {
        let out = temp("x.milobackup")
        try BackupArchive.write(to: out, files: try sampleFiles(), settings: [:], schemaVersion: 5, appVersion: "x", passphrase: "pw")
        var data = try Data(contentsOf: out)

        var flipped = data; flipped[data.count / 2] ^= 0x01
        let f1 = temp("flipped.milobackup"); try flipped.write(to: f1)
        #expect(throws: (any Error).self) { try BackupArchive.extract(f1, passphrase: "pw", to: temp("r1")) }

        data.removeLast(BackupArchive.chunkSize / 2)   // cut the last block off
        let f2 = temp("short.milobackup"); try data.write(to: f2)
        #expect(throws: (any Error).self) { try BackupArchive.extract(f2, passphrase: "pw", to: temp("r2")) }

        // Plain archives are checked by hash.
        let plain = temp("p.milobackup")
        try BackupArchive.write(to: plain, files: try sampleFiles(), settings: [:], schemaVersion: 5, appVersion: "x", passphrase: nil)
        var p = try Data(contentsOf: plain); p[p.count - 2] ^= 0xFF; try p.write(to: plain)
        #expect(throws: BackupArchive.Failure.self) { try BackupArchive.extract(plain, passphrase: nil, to: temp("r3")) }
    }

    @Test func otherFilesAreRefused() throws {
        let junk = temp("junk.milobackup"); try Data("hello".utf8).write(to: junk)
        #expect(!BackupArchive.isArchive(junk))
        #expect(throws: BackupArchive.Failure.notABackup) { try BackupArchive.manifest(of: junk, passphrase: nil) }
    }
}

@MainActor
struct FullBackupTests {
    private func makeApp() throws -> AppModel {
        AppModel(db: try AppDatabase.inMemory(), defaults: UserDefaults(suiteName: UUID().uuidString)!, notifications: FakeNotifications(),
                 safetyDirectory: temp("safety").deletingLastPathComponent(), libraryFolder: temp("lib").deletingLastPathComponent())
    }

    /// Wipe the app, restore from backup, and everything returns, including after a wrong passphrase.
    @Test func wipeRestoreAndEverythingReturns() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let app = try makeApp()
        var look = CharacterAppearance.default; look.bodyShape = .cat; look.paletteID = "palette.berry"
        try app.profile.save(name: "Biscuit", appearance: look)
        app.chat.seedTestMessages(12)
        app.memory.add("My sister is called Ana", category: .person)
        app.reminders.add(.init(title: "Bins", date: .now.addingTimeInterval(86_400), recurrence: .weekly))
        let notes = temp("Notes.md"); try "The harbour password is LIGHTHOUSE.".write(to: notes, atomically: true, encoding: .utf8)
        app.documents.importFile(notes)
        await app.documents.waitForIndexing()
        defaults.set(false, forKey: "memoryAutoSuggest")

        let service = BackupService(app: app, defaults: defaults)
        let file = try service.export(passphrase: "milo rocks")

        // Wipe everything.
        try await app.deleteAllData(includingModels: false, defaults: defaults)
        #expect(app.profile.profile.name == "Milo" && app.chat.messages.isEmpty && app.memory.all.isEmpty)
        #expect(app.reminders.reminders.isEmpty && app.documents.documents.isEmpty)
        #expect(defaults.object(forKey: "memoryAutoSuggest") == nil)

        // A wrong passphrase must fail without changing anything.
        #expect(throws: BackupArchive.Failure.wrongPassphrase) { try service.prepare(file, passphrase: "nope") }
        #expect(app.chat.allConversations().isEmpty)

        // The dry run describes the backup.
        let prepared = try service.prepare(file, passphrase: "milo rocks")
        #expect(prepared.summary.characterName == "Biscuit")
        #expect(prepared.summary.messages == 12 && prepared.summary.memories == 1 && prepared.summary.reminders == 1)
        #expect(prepared.summary.documents == 1 && prepared.summary.encrypted)

        try service.apply(prepared, safetyDirectory: nil)
        #expect(app.profile.profile.name == "Biscuit" && app.profile.profile.appearance.bodyShape == .cat)
        #expect(app.chat.allConversations().first?.messageCount == 12)
        #expect(app.memory.active.map(\.text) == ["My sister is called Ana"])
        #expect(app.reminders.reminders.map(\.title) == ["Bins"])
        #expect(app.documents.documents.first?.status == .ready)
        #expect(await app.documents.passages(for: "harbour password").first?.text.contains("LIGHTHOUSE") == true)
        #expect(defaults.bool(forKey: "memoryAutoSuggest") == false && defaults.object(forKey: "memoryAutoSuggest") != nil)
    }

    @Test func phase3BackupsStillRestore() async throws {
        let old = try makeApp()
        try old.profile.save(name: "Old", appearance: .default)
        old.chat.seedTestMessages(4)
        let sqlite = temp("old.sqlite")
        try old.db!.exportBackup(to: sqlite)

        let app = try makeApp()
        let service = BackupService(app: app)
        let prepared = try service.prepare(sqlite, passphrase: nil)
        #expect(prepared.legacyDatabase != nil && prepared.summary.messages == 4)
        try service.apply(prepared, safetyDirectory: nil)
        #expect(app.profile.profile.name == "Old")
    }

    @Test func restoreKeepsASafetyCopyOfWhatItReplaces() async throws {
        let app = try makeApp()
        try app.profile.save(name: "Current", appearance: .default)
        let other = try makeApp()
        try other.profile.save(name: "Incoming", appearance: .default)
        let file = try BackupService(app: other).export(passphrase: nil)

        let safety = temp("s").deletingLastPathComponent().appending(path: "safety")
        let service = BackupService(app: app)
        try service.apply(try service.prepare(file, passphrase: nil), safetyDirectory: safety)
        #expect(app.profile.profile.name == "Incoming")
        let copies = try FileManager.default.contentsOfDirectory(at: safety, includingPropertiesForKeys: nil)
        #expect(copies.count == 1)
        let back = try service.prepare(copies[0], passphrase: nil)
        #expect(back.summary.characterName == "Current")
    }

    @Test func backupsNeverContainModels() async throws {
        let app = try makeApp()
        let file = try BackupService(app: app).export(passphrase: nil)
        let m = try BackupArchive.manifest(of: file, passphrase: nil)
        #expect(m.files.allSatisfy { $0.path == "milo.sqlite" || $0.path.hasPrefix("Library/") })
    }
}
