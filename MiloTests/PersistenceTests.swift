import CharacterEngine
import Foundation
import GRDB
import Testing
@testable import Milo

@MainActor
struct PersistenceTests {
    @Test func firstLaunchSavesTheDefault() throws {
        let db = try AppDatabase.inMemory()
        let store = ProfileStore(db: db)
        #expect(store.problem == nil && store.canSave)
        #expect(try db.loadProfile() == store.profile)
    }

    @Test func savedAppearanceSurvivesRestart() throws {
        let db = try AppDatabase.inMemory()
        var a = CharacterAppearance.default
        a.bodyShape = .ghost; a.paletteID = "palette.berry"; a.accessoryIDs = ["acc.hat.crown", "acc.glasses"]; a.idleSpeed = 1.5
        try ProfileStore(db: db).save(name: "  Pixel  ", appearance: a)

        let relaunched = ProfileStore(db: db)   // a fresh store reading the same database
        #expect(relaunched.profile.name == "Pixel")
        #expect(relaunched.profile.appearance == a)
    }

    @Test func savingRepairsInvalidCombinations() throws {
        let store = ProfileStore(db: try AppDatabase.inMemory())
        var a = CharacterAppearance.default
        a.bodyShape = .cat; a.accessoryIDs = ["acc.hat.cap"]
        try store.save(name: "Milo", appearance: a)
        #expect(store.profile.appearance.accessoryIDs.isEmpty)
    }

    @Test func newerDataIsNeverOverwritten() throws {
        let db = try AppDatabase.inMemory()
        let p = CharacterProfile.makeDefault()
        try db.saveProfile(p)
        // Simulate a future version having written format 9.
        try db.writer.write { db in
            try db.execute(sql: "UPDATE characterProfile SET appearance = ?", arguments: [Data(#"{"schemaVersion": 9}"#.utf8)])
        }
        let store = ProfileStore(db: db)
        #expect(!store.canSave)
        #expect(store.problem?.contains("newer version") == true)
        #expect(throws: (any Error).self) { try store.save(name: "X", appearance: .default) }
        let raw = try db.writer.read { try Data.fetchOne($0, sql: "SELECT appearance FROM characterProfile") }
        #expect(raw == Data(#"{"schemaVersion": 9}"#.utf8))
    }

    @Test func exportFileReimportsIdentically() throws {
        var a = CharacterAppearance.default
        a.eyesID = "eyes.sparkle"; a.mouthID = "mouth.fang"; a.markingsID = "markings.spots"
        let file = try AppearanceFile(appearance: a)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        try file.data.write(to: url)
        #expect(try AppearanceFile.read(url) == a)
    }

    @Test func creatorDraftStaysValid() {
        let model = CreatorModel(profile: .makeDefault(), catalog: .bundled)   // default wears the leaf
        model.accessoryBinding("acc.hat.crown").wrappedValue = true             // crown excludes the leaf
        #expect(model.draft.accessoryIDs == ["acc.leaf"])
        #expect(model.note?.contains("Crown") == true)
        model.update { $0.bodyShape = .cat }                                     // leaf doesn't fit the cat
        #expect(model.draft.accessoryIDs.isEmpty)
        #expect(model.hasChanges)
    }
    @Test func choosingAWardrobePieceReplacesOnlyConflicts() {
        let model = CreatorModel(profile: .makeDefault(), catalog: .bundled)
        model.wear("acc.clothes.sweater")
        model.wear("acc.hat.beanie")
        #expect(!model.draft.accessoryIDs.contains("acc.leaf"))
        #expect(model.draft.accessoryIDs.contains("acc.clothes.sweater"))
        model.wear("acc.clothes.raincoat")
        #expect(!model.draft.accessoryIDs.contains("acc.clothes.sweater"))
        #expect(model.draft.accessoryIDs.contains("acc.hat.beanie"))
        model.wear("acc.hat.beanie")
        #expect(!model.draft.accessoryIDs.contains("acc.hat.beanie"))
    }

    @Test func wardrobeColourAndFinishSurviveRestart() throws {
        let db = try AppDatabase.inMemory()
        let look = try #require(CharacterLook.all.first)
        try ProfileStore(db: db).save(name: "Milo", appearance: look.appearance)
        #expect(ProfileStore(db: db).profile.appearance == look.appearance)
    }

}
