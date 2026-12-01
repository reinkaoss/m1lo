import Foundation
import GRDB

/// What a backup contains, shown before restoring (the dry run).
struct BackupSummary: Sendable, Equatable {
    var schemaVersion: Int
    var characterName: String?
    var conversations: Int
    var messages: Int
}

enum BackupError: Error, LocalizedError, Equatable {
    case notAMiloBackup
    case newerVersion(Int)
    case damaged(String)

    var errorDescription: String? {
        switch self {
        case .notAMiloBackup: "This file isn't a Milo backup."
        case .newerVersion(let v): "This backup was made by a newer version of Milo (data format \(v); this version reads up to \(AppDatabase.schemaVersion)). Update Milo, then try again."
        case .damaged(let why): "This backup is damaged and can't be restored (\(why))."
        }
    }
}

/// Minimal whole-database backup to the Files app. Full encrypted backup comes in Phase 9.
extension AppDatabase {
    /// Writes a consistent copy of the live database to `url` (replacing any file there).
    func exportBackup(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let target = try DatabaseQueue(path: url.path)
        try writer.backup(to: target)
        try target.close()
    }

    /// Writes a backup into the temporary folder and returns its URL. Named with the date (DD-MM-YYYY).
    func exportBackupToTemporaryFile(now: Date = .now) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "MiloBackup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "Milo backup \(Self.fileDate.string(from: now)).sqlite")
        try exportBackup(to: url)
        return url
    }

    static let fileDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.dateFormat = "dd-MM-yyyy HHmm"
        return f
    }()

    /// Checks a backup without changing anything.
    static func inspectBackup(at url: URL) throws -> BackupSummary {
        var config = Configuration()
        config.readonly = true
        let source: DatabaseQueue
        do { source = try DatabaseQueue(path: url.path, configuration: config) } catch { throw BackupError.notAMiloBackup }
        defer { try? source.close() }
        do {
            return try source.read { db in
                guard try db.tableExists("grdb_migrations"), try db.tableExists("characterProfile") else { throw BackupError.notAMiloBackup }
                let check = try String.fetchOne(db, sql: "PRAGMA integrity_check") ?? "unknown"
                guard check == "ok" else { throw BackupError.damaged(check) }
                let version = try db.tableExists("schemaInfo") ? (try Int.fetchOne(db, sql: "SELECT version FROM schemaInfo") ?? 1) : 1
                guard version <= schemaVersion, try !migrator.hasBeenSuperseded(db) else { throw BackupError.newerVersion(version) }
                let hasChat = try db.tableExists("message")
                return BackupSummary(
                    schemaVersion: version,
                    characterName: try String.fetchOne(db, sql: "SELECT name FROM characterProfile ORDER BY createdAt LIMIT 1"),
                    conversations: hasChat ? try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM conversation") ?? 0 : 0,
                    messages: hasChat ? try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message") ?? 0 : 0)
            }
        } catch let e as BackupError { throw e } catch let e as DatabaseError where e.resultCode == .SQLITE_NOTADB {
            throw BackupError.notAMiloBackup
        } catch { throw BackupError.damaged(error.localizedDescription) }
    }

    /// Replaces all data with the backup's. Saves a safety copy of the current data first when `safetyDirectory` is given.
    /// Older backups are migrated up after restoring.
    @discardableResult
    func restoreBackup(from url: URL, safetyDirectory: URL?) throws -> BackupSummary {
        let summary = try Self.inspectBackup(at: url)
        if let safetyDirectory {
            try FileManager.default.createDirectory(at: safetyDirectory, withIntermediateDirectories: true)
            try exportBackup(to: safetyDirectory.appending(path: "Before restore \(Self.fileDate.string(from: .now)).sqlite"))
        }
        var config = Configuration()
        config.readonly = true
        let source = try DatabaseQueue(path: url.path, configuration: config)
        try source.backup(to: writer)
        try source.close()
        try Self.migrator.migrate(writer)
        try recoverInterruptedReplies()
        return summary
    }

    static var safetyCopyDirectory: URL {
        get throws { try directory.deletingLastPathComponent().appending(path: "Backups", directoryHint: .isDirectory) }
    }
}
