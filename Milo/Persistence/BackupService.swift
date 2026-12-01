import Foundation
import GRDB

/// What a full backup holds, shown before restoring.
struct FullBackupSummary: Equatable, Sendable {
    var createdAt: Date
    var appVersion: String
    var encrypted: Bool
    var characterName: String?
    var conversations: Int
    var messages: Int
    var memories: Int
    var reminders: Int
    var documents: Int

    var description: String {
        let date = createdAt.formatted(Date.FormatStyle(date: .numeric, time: .shortened).locale(Locale(identifier: "en_GB")))
        return "Made \(date) by Milo \(appVersion)\(encrypted ? ", encrypted" : ""). \(characterName ?? "Milo"), " +
            "\(conversations) conversation\(conversations == 1 ? "" : "s") (\(messages) messages), \(memories) memories, " +
            "\(reminders) reminders, \(documents) documents."
    }
}

/// A backup checked and unpacked into a temporary folder, ready to restore.
struct PreparedRestore: Sendable {
    var summary: FullBackupSummary
    var staging: URL
    var settings: [String: String]
    /// A Phase 3 database-only backup.
    var legacyDatabase: URL?
}

/// Full backup and restore. Settings that travel with a backup are listed here; models never do.
@MainActor
struct BackupService {
    static let settingKeys = ["memoryAutoSuggest", "voiceSpeakReplies", "careNudges", "careQuietStart", "careQuietEnd"]

    let app: AppModel
    var defaults: UserDefaults = .standard

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }

    // MARK: Export

    /// Writes a `.milobackup` to a temporary folder and returns it.
    func export(passphrase: String?) throws -> URL {
        guard let db = app.db else { throw BackupError.damaged("the database isn't open") }
        let work = FileManager.default.temporaryDirectory.appending(path: "milo-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work.appending(path: "milo.sqlite")) }

        let dbCopy = work.appending(path: "milo.sqlite")
        try db.exportBackup(to: dbCopy)
        var files: [(path: String, url: URL)] = [("milo.sqlite", dbCopy)]
        for d in app.documents.documents {
            if let url = app.documents.fileURL(d), FileManager.default.fileExists(atPath: url.path) {
                files.append(("Library/\(d.fileName)", url))
            }
        }
        var settings: [String: String] = [:]
        for k in Self.settingKeys { if let v = defaults.object(forKey: k) { settings[k] = "\(v)" } }

        let out = work.appending(path: "Milo backup \(AppDatabase.fileDate.string(from: .now)).milobackup")
        try BackupArchive.write(to: out, files: files, settings: settings, schemaVersion: AppDatabase.schemaVersion,
                                appVersion: Self.appVersion, passphrase: passphrase)
        return out
    }

    // MARK: Restore (dry run, then apply)

    /// Unpacks and checks a backup without changing anything. Accepts `.milobackup` files and Phase 3 `.sqlite` backups.
    func prepare(_ file: URL, passphrase: String?) throws -> PreparedRestore {
        let staging = FileManager.default.temporaryDirectory.appending(path: "milo-restore-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            if BackupArchive.isArchive(file) {
                let manifest = try BackupArchive.extract(file, passphrase: passphrase, to: staging)
                let dbURL = staging.appending(path: "milo.sqlite")
                guard FileManager.default.fileExists(atPath: dbURL.path) else { throw BackupArchive.Failure.damaged("no database inside") }
                var summary = try Self.summarise(dbURL, createdAt: manifest.createdAt, appVersion: manifest.appVersion,
                                                 encrypted: BackupArchive.isEncrypted(file))
                summary.documents = manifest.files.filter { $0.path.hasPrefix("Library/") }.count
                return PreparedRestore(summary: summary, staging: staging, settings: manifest.settings)
            }
            // Phase 3 format: a bare SQLite database.
            let copy = staging.appending(path: "milo.sqlite")
            try FileManager.default.copyItem(at: file, to: copy)
            _ = try AppDatabase.inspectBackup(at: copy)
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .now
            return PreparedRestore(summary: try Self.summarise(copy, createdAt: created, appVersion: "0.3 or later", encrypted: false),
                                   staging: staging, settings: [:], legacyDatabase: copy)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    static func summarise(_ dbURL: URL, createdAt: Date, appVersion: String, encrypted: Bool) throws -> FullBackupSummary {
        let basic = try AppDatabase.inspectBackup(at: dbURL)
        var config = Configuration(); config.readonly = true
        let q = try DatabaseQueue(path: dbURL.path, configuration: config)
        defer { try? q.close() }
        func count(_ table: String) -> Int {
            (try? q.read { db in try db.tableExists(table) ? (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0) : 0 }) ?? 0
        }
        return FullBackupSummary(createdAt: createdAt, appVersion: appVersion, encrypted: encrypted, characterName: basic.characterName,
                                 conversations: basic.conversations, messages: basic.messages, memories: count("memory"),
                                 reminders: count("reminder"), documents: count("document"))
    }

    /// Replaces everything with the prepared backup. A plain full backup of the current data is saved first.
    func apply(_ p: PreparedRestore, safetyDirectory: URL?) throws {
        guard let db = app.db else { throw BackupError.damaged("the database isn't open") }
        if let safetyDirectory {
            try FileManager.default.createDirectory(at: safetyDirectory, withIntermediateDirectories: true)
            let safety = try export(passphrase: nil)
            try? FileManager.default.moveItem(at: safety, to: safetyDirectory.appending(path: "Before restore \(AppDatabase.fileDate.string(from: .now)).milobackup"))
        }
        app.chat.startNewConversation()
        app.memory.cancelExtraction()
        defer {
            app.reloadAll()
            try? FileManager.default.removeItem(at: p.staging)
        }
        try db.restoreBackup(from: p.staging.appending(path: "milo.sqlite"), safetyDirectory: nil)

        if p.legacyDatabase == nil, let folder = app.documents.folder {
            // Replace the library's files with the backup's.
            for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.removeItem(at: old)
            }
            let incoming = p.staging.appending(path: "Library", directoryHint: .isDirectory)
            for f in (try? FileManager.default.contentsOfDirectory(at: incoming, includingPropertiesForKeys: nil)) ?? [] {
                try FileManager.default.moveItem(at: f, to: folder.appending(path: f.lastPathComponent))
            }
        }
        for (k, v) in p.settings where Self.settingKeys.contains(k) {
            if let b = Bool(v) { defaults.set(b, forKey: k) } else if let i = Int(v) { defaults.set(i, forKey: k) } else { defaults.set(v, forKey: k) }
        }
    }

    func discard(_ p: PreparedRestore) { try? FileManager.default.removeItem(at: p.staging) }
}
