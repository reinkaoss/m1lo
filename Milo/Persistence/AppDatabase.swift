import CharacterEngine
import Foundation
import GRDB

enum ProfileLoadError: Error, LocalizedError {
    case damaged(String)
    var errorDescription: String? {
        switch self { case .damaged(let why): "Milo's saved appearance couldn't be read: \(why)" }
    }
}

/// The app's single SQLite database. All schema changes go through `migrator`.
struct AppDatabase: Sendable {
    /// Bump with every new migration. Stored in `schemaInfo` so backups can be checked before restoring.
    static let schemaVersion = 8

    let writer: DatabaseQueue

    init(_ writer: DatabaseQueue) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        // Never edit a shipped migration; add a new one and bump `schemaVersion`.
        m.registerMigration("v1_characterProfile") { db in
            try db.create(table: "characterProfile") { t in
                t.primaryKey("id", .text)
                t.column("schemaVersion", .integer).notNull()
                t.column("name", .text).notNull()
                t.column("appearance", .blob).notNull()   // AppearanceCodec JSON, versioned on its own
                t.column("createdAt", .double).notNull()  // seconds since reference date: exact round trip
                t.column("updatedAt", .double).notNull()
            }
        }
        m.registerMigration("v2_chat") { db in
            try db.create(table: "schemaInfo") { t in
                t.primaryKey("id", .integer).check { $0 == 1 }
                t.column("version", .integer).notNull()
            }
            try db.execute(sql: "INSERT INTO schemaInfo (id, version) VALUES (1, 2)")
            try db.create(table: "conversation") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("createdAt", .double).notNull()
                t.column("updatedAt", .double).notNull()
            }
            try db.create(table: "message") { t in
                t.primaryKey("id", .text)
                t.column("conversationId", .text).notNull().indexed()
                    .references("conversation", onDelete: .cascade)
                t.column("seq", .integer).notNull()
                t.column("role", .text).notNull()
                t.column("text", .text).notNull()
                t.column("state", .text).notNull()
                t.column("errorText", .text)
                t.column("createdAt", .double).notNull()
                t.uniqueKey(["conversationId", "seq"])
            }
        }
        m.registerMigration("v3_memory") { db in
            try db.execute(sql: "ALTER TABLE message ADD COLUMN context TEXT")
            try db.create(table: "memory") { t in
                t.column("id", .text).notNull().unique()          // UUID; the implicit rowid links to the FTS index
                t.column("text", .text).notNull()
                t.column("category", .text).notNull()
                t.column("status", .text).notNull()               // active | suggested
                t.column("sourceMessageId", .text)
                t.column("confidence", .double).notNull().defaults(to: 1)
                t.column("pinned", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .double).notNull()
                t.column("updatedAt", .double).notNull()
            }
            // Keyword search. Raw SQL: SQLite's built-in FTS5 with English stemming (sister/sisters).
            try db.execute(sql: """
                CREATE VIRTUAL TABLE memory_fts USING fts5(text, content='memory', content_rowid='rowid', tokenize='porter unicode61');
                CREATE TRIGGER memory_ai AFTER INSERT ON memory BEGIN
                  INSERT INTO memory_fts(rowid, text) VALUES (new.rowid, new.text);
                END;
                CREATE TRIGGER memory_ad AFTER DELETE ON memory BEGIN
                  INSERT INTO memory_fts(memory_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
                END;
                CREATE TRIGGER memory_au AFTER UPDATE OF text ON memory BEGIN
                  INSERT INTO memory_fts(memory_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
                  INSERT INTO memory_fts(rowid, text) VALUES (new.rowid, new.text);
                END;
                UPDATE schemaInfo SET version = 3;
                """)
        }
        m.registerMigration("v4_reminders") { db in
            try db.create(table: "reminder") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("notes", .text).notNull().defaults(to: "")
                t.column("anchor", .double).notNull()       // first fire time; repeats keep its wall-clock time
                t.column("recurrence", .text).notNull()
                t.column("completed", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .double).notNull()
            }
            try db.execute(sql: "UPDATE schemaInfo SET version = 4")
        }
        m.registerMigration("v5_documents") { db in
            try db.create(table: "document") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("fileName", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("bytes", .integer).notNull()
                t.column("pageCount", .integer).notNull()
                t.column("status", .text).notNull()
                t.column("error", .text)
                t.column("addedAt", .double).notNull()
            }
            try db.create(table: "chunk") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("documentId", .text).notNull().indexed().references("document", onDelete: .cascade)
                t.column("ordinal", .integer).notNull()
                t.column("page", .integer)
                t.column("text", .text).notNull()
            }
            try db.execute(sql: """
                CREATE VIRTUAL TABLE chunk_fts USING fts5(text, content='chunk', content_rowid='id', tokenize='porter unicode61');
                CREATE TRIGGER chunk_ai AFTER INSERT ON chunk BEGIN
                  INSERT INTO chunk_fts(rowid, text) VALUES (new.id, new.text);
                END;
                CREATE TRIGGER chunk_ad AFTER DELETE ON chunk BEGIN
                  INSERT INTO chunk_fts(chunk_fts, rowid, text) VALUES ('delete', old.id, old.text);
                END;
                UPDATE schemaInfo SET version = 5;
                """)
        }
        m.registerMigration("v6_care") { db in
            try db.create(table: "care") { t in
                t.primaryKey("id", .integer).check { $0 == 1 }
                t.column("state", .text).notNull()   // CareState JSON
            }
            try db.execute(sql: "UPDATE schemaInfo SET version = 6")
        }
        m.registerMigration("v7_knowledge") { db in
            // Search by meaning: one vector per passage (filled in after import; NULL until then).
            try db.alter(table: "chunk") { t in t.add(column: "embedding", .blob) }
            // Past conversations are searchable too.
            try db.execute(sql: """
                CREATE VIRTUAL TABLE message_fts USING fts5(text, content='message', content_rowid='rowid', tokenize='porter unicode61');
                CREATE TRIGGER message_ai AFTER INSERT ON message BEGIN
                  INSERT INTO message_fts(rowid, text) VALUES (new.rowid, new.text);
                END;
                CREATE TRIGGER message_ad AFTER DELETE ON message BEGIN
                  INSERT INTO message_fts(message_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
                END;
                CREATE TRIGGER message_au AFTER UPDATE OF text ON message BEGIN
                  INSERT INTO message_fts(message_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
                  INSERT INTO message_fts(rowid, text) VALUES (new.rowid, new.text);
                END;
                INSERT INTO message_fts(message_fts) VALUES ('rebuild');
                UPDATE schemaInfo SET version = 7;
                """)
        }
        m.registerMigration("v8_sources") { db in
            // Which document a fact was read from, and whether a document is about the user (NULL: not checked yet).
            try db.alter(table: "memory") { t in t.add(column: "sourceDocumentId", .text) }
            try db.alter(table: "document") { t in t.add(column: "aboutUser", .boolean) }
            try db.execute(sql: "UPDATE schemaInfo SET version = 8")
        }
        return m
    }

    static var directory: URL {
        get throws {
            let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appending(path: "Database", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
    }

    /// Application Support/Database/milo.sqlite, protected by iOS Data Protection.
    static func onDisk() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue(path: directory.appending(path: "milo.sqlite").path))
    }

    static func inMemory() throws -> AppDatabase { try AppDatabase(DatabaseQueue()) }

    // MARK: Character profile (one per app for now)

    func loadProfile() throws -> CharacterProfile? {
        try writer.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM characterProfile ORDER BY createdAt LIMIT 1") else { return nil }
            guard let id = UUID(uuidString: row["id"]) else { throw ProfileLoadError.damaged("bad id") }
            let appearance = try AppearanceCodec.decode(row["appearance"])
            return CharacterProfile(schemaVersion: row["schemaVersion"], id: id, name: row["name"], appearance: appearance,
                                    createdAt: Date(timeIntervalSinceReferenceDate: row["createdAt"]),
                                    updatedAt: Date(timeIntervalSinceReferenceDate: row["updatedAt"]))
        }
    }

    func saveProfile(_ p: CharacterProfile) throws {
        let json = try AppearanceCodec.encode(p.appearance)
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO characterProfile (id, schemaVersion, name, appearance, createdAt, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET schemaVersion = excluded.schemaVersion, name = excluded.name,
                    appearance = excluded.appearance, updatedAt = excluded.updatedAt
                """, arguments: [p.id.uuidString, p.schemaVersion, p.name, json,
                                 p.createdAt.timeIntervalSinceReferenceDate, p.updatedAt.timeIntervalSinceReferenceDate])
        }
    }
}
