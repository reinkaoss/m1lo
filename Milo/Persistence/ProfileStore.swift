import CharacterEngine
import Foundation
import Observation

/// Owns the saved character profile and keeps it in sync with the database.
@MainActor @Observable
final class ProfileStore {
    private(set) var profile: CharacterProfile
    /// Shown on Home when something is wrong with saved data.
    private(set) var problem: String?
    /// False when the stored data is from a newer version: we must not overwrite it.
    private(set) var canSave = true

    let catalog: CharacterCatalog
    private let db: AppDatabase?

    init(db: AppDatabase?, catalog: CharacterCatalog = .bundled) {
        self.db = db
        self.catalog = catalog
        profile = .makeDefault()
        reload()
    }

    /// Reads the profile from the database. Call again after a restore.
    func reload() {
        problem = nil
        canSave = true
        guard let db else {
            problem = "Milo's database couldn't be opened, so changes won't be saved this session."
            canSave = false
            return
        }
        do {
            if let stored = try db.loadProfile() {
                profile = stored
                profile.appearance = catalog.corrected(stored.appearance).appearance
            } else {
                profile = .makeDefault()
                try db.saveProfile(profile)
            }
        } catch let error as AppearanceCodingError {
            problem = error.errorDescription
            canSave = false   // keep the newer data intact
        } catch {
            problem = error.localizedDescription
            canSave = false
        }
    }

    func save(name: String, appearance: CharacterAppearance) throws {
        guard canSave, let db else { throw ProfileLoadError.damaged(problem ?? "saving is disabled") }
        var p = profile
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        p.name = trimmed.isEmpty ? "Milo" : String(trimmed.prefix(24))
        p.appearance = catalog.corrected(appearance).appearance
        p.updatedAt = .now
        try db.saveProfile(p)
        profile = p
    }
}
