import AIEngine
import Foundation
import MLXEngine
import Testing
@testable import Milo

/// A fake model folder: real file layout, fake weights.
private func makeModelFolder(type: String = "qwen3_5", files: [String: Data]? = nil) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "fake-models-\(UUID().uuidString)/Qwen-Test-4bit")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let defaults: [String: Data] = [
        "config.json": Data(#"{"model_type": "\#(type)", "quantization": {"bits": 4, "group_size": 64}}"#.utf8),
        "tokenizer.json": Data("{}".utf8),
        "tokenizer_config.json": Data("{}".utf8),
        "model.safetensors": Data((0..<(3 * 1_048_576 + 17)).map { UInt8($0 % 251) }),   // less than one 4 MB chunk
        "model-2.safetensors": Data(repeating: 7, count: 5 * 1_048_576),                     // more than one chunk
    ]
    for (name, data) in files ?? defaults { try data.write(to: dir.appending(path: name)) }
    return dir
}

private func tempLibrary() throws -> ModelLibrary {
    try ModelLibrary(root: FileManager.default.temporaryDirectory.appending(path: "milo-lib-\(UUID().uuidString)"))
}

struct ModelLibraryTests {
    @Test func inspectReadsTypeQuantisationAndSizes() async throws {
        let info = try await ModelFolder.inspect(try makeModelFolder())
        #expect(info.modelType == "qwen3_5")
        #expect(info.quantizationBits == 4)
        #expect(info.weightsBytes == 3 * 1_048_576 + 17 + 5 * 1_048_576)
        #expect(info.files.contains("tokenizer.json"))
    }

    @Test func incompleteOrUnsupportedFoldersAreRefused() async throws {
        await #expect(throws: ModelFolderError.missing("tokenizer.json")) {
            try await ModelFolder.inspect(try makeModelFolder(files: ["config.json": Data(#"{"model_type":"qwen3_5"}"#.utf8),
                                                                "model.safetensors": Data([1])]))
        }
        await #expect(throws: ModelFolderError.missing("the .safetensors weights")) {
            try await ModelFolder.inspect(try makeModelFolder(files: ["config.json": Data(#"{"model_type":"qwen3_5"}"#.utf8),
                                                                "tokenizer.json": Data("{}".utf8)]))
        }
        await #expect(throws: ModelFolderError.unsupported("not_a_real_model")) {
            try await ModelFolder.inspect(try makeModelFolder(type: "not_a_real_model"))
        }
    }

    @Test func importCopiesHashesAndVerifies() async throws {
        let lib = try tempLibrary()
        let source = try makeModelFolder()
        let seen = Progress()
        let model = try await lib.importFolder(source) { p in seen.completedUnitCount = Int64(p * 100) }
        #expect(seen.completedUnitCount == 100)
        #expect(model.name == "Qwen-Test-4bit")
        #expect(model.files.count == 5)
        #expect(lib.installed() == [model])

        // Checksums match the source files.
        for f in model.files {
            let copy = try Data(contentsOf: lib.directory(for: model).appending(path: f.name))
            #expect(copy == (try Data(contentsOf: source.appending(path: f.name))))
        }
        #expect(try await lib.verify(model).isEmpty)

        // Damage one byte: verify names the file.
        let weights = lib.directory(for: model).appending(path: "model.safetensors")
        var data = try Data(contentsOf: weights); data[1000] ^= 0xFF; try data.write(to: weights)
        #expect(try await lib.verify(model) == ["model.safetensors"])

        try lib.delete(model)
        #expect(lib.installed().isEmpty)
    }

    @Test func importingTheFilesInsideAFolderWorksToo() async throws {
        let lib = try tempLibrary()
        let source = try makeModelFolder()
        let files = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        let model = try await lib.importFiles(files) { _ in }
        #expect(model.name == "Qwen-Test-4bit")
        #expect(model.modelType == "qwen3_5" && model.quantizationBits == 4)
        #expect(model.files.count == 5)
        #expect(try await lib.verify(model).isEmpty)

        // Picking only some of the files fails fast, before anything is copied.
        await #expect(throws: ModelFolderError.missing("tokenizer.json")) {
            try await lib.importFiles(files.filter { $0.lastPathComponent != "tokenizer.json" }) { _ in }
        }
        #expect(lib.installed().count == 1)
    }

    @Test func filesStillInICloudAreRefusedBeforeReadingAnything() async throws {
        var lib = try tempLibrary()
        lib.isOnDevice = { $0.lastPathComponent != "model.safetensors" }
        let source = try makeModelFolder()
        await #expect(throws: ModelLibraryError.notDownloaded(["model.safetensors"])) {
            try await lib.importFolder(source) { _ in }
        }
        let files = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        await #expect(throws: ModelLibraryError.notDownloaded(["model.safetensors"])) {
            try await lib.importFiles(files) { _ in }
        }
        // Older iCloud placeholders (".name.icloud") count as not downloaded too.
        let placeholder = try makeModelFolder()
        try FileManager.default.removeItem(at: placeholder.appending(path: "model-2.safetensors"))
        try Data().write(to: placeholder.appending(path: ".model-2.safetensors.icloud"))
        await #expect(throws: ModelLibraryError.notDownloaded(["model-2.safetensors"])) {
            try await tempLibrary().importFolder(placeholder) { _ in }
        }
        #expect(lib.installed().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lib.root.path).isEmpty)   // no half-copied folder
        let message = ModelLibraryError.notDownloaded(["model.safetensors"]).errorDescription ?? ""
        #expect(message.contains("Download Now") && message.contains("model.safetensors is still in iCloud"))
    }

    @Test func modelsAreExcludedFromBackup() throws {
        let lib = try tempLibrary()
        #expect(try lib.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func cancelledImportLeavesNothingBehind() async throws {
        let lib = try tempLibrary()
        let source = try makeModelFolder()
        let task = Task { try await lib.importFolder(source) { _ in } }
        task.cancel()
        _ = try? await task.value
        lib.cleanUpStaging()
        #expect(lib.installed().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lib.root.path).isEmpty)
    }
}

@MainActor
struct ModelControllerTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "milo-tests-\(UUID().uuidString)")! }

    @Test func startsOnThePracticeBrain() {
        let c = ModelController(library: nil, defaults: defaults())
        #expect(c.activeID == nil && c.activeName == "Practice brain")
        #expect(c.provider.current is MockModelProvider)
    }

    @Test func selectingAModelSwitchesTheProviderAndIsRemembered() async throws {
        let lib = try tempLibrary()
        let model = try await lib.importFolder(try makeModelFolder()) { _ in }
        let store = defaults()
        let c = ModelController(library: lib, defaults: store)
        #expect(c.installed == [model])

        c.select(model)
        #expect(c.activeName == "Qwen-Test-4bit")
        #expect(c.provider.current is MLXModelProvider)

        let relaunched = ModelController(library: lib, defaults: store)
        #expect(relaunched.activeID == model.id)

        relaunched.delete(model)
        #expect(relaunched.activeID == nil)
        #expect(relaunched.provider.current is MockModelProvider)
    }

    @Test func aNewlyImportedModelBecomesTheActiveOne() async throws {
        let lib = try tempLibrary()
        let first = try await lib.importFolder(try makeModelFolder()) { _ in }
        let c = ModelController(library: lib, defaults: defaults())
        c.select(first)
        c.importPicked([try makeModelFolder()])
        await c.waitForWork()
        #expect(c.installed.count == 2)
        #expect(c.activeID != first.id && c.activeID != nil)   // the 4B sat unused on the phone because of this
    }

    @Test func aMissingSavedModelFallsBackToPractice() {
        let store = defaults()
        store.set(UUID().uuidString, forKey: "activeModelID")
        #expect(ModelController(library: nil, defaults: store).activeID == nil)
    }

    #if targetEnvironment(simulator)
    @Test func theSimulatorExplainsInsteadOfCrashing() async throws {
        let lib = try tempLibrary()
        let model = try await lib.importFolder(try makeModelFolder()) { _ in }
        let c = ModelController(library: lib, defaults: defaults())
        c.select(model)
        await #expect(throws: MLXModelError.simulator) {
            for try await _ in c.provider.generate(prompt: .init(system: "", messages: [.init(role: .user, text: "hi")]), options: .init()) {}
        }
    }
    #endif
}

@MainActor
struct ChatStatsTests {
    @Test func statsAreRecorded() async throws {
        let chat = ChatStore(db: try AppDatabase.inMemory(), provider: MockModelProvider(timing: .instant))
        chat.send("hello")
        await chat.waitUntilIdle()
        #expect(chat.lastStats?.generatedTokens ?? 0 > 0)
        #expect(chat.messages.last?.state == .complete)
    }

    @Test func promptUsesPersonaAndTrimsLongHistories() async throws {
        let provider = ScriptedProvider()
        let chat = ChatStore(db: try AppDatabase.inMemory(), provider: provider)
        chat.personaName = "Pip"
        chat.promptBuilder = PromptBuilder(contextTokens: 1_000, replyTokens: 200)
        chat.seedTestMessages(400)
        chat.send("latest question")
        for _ in 0..<20 { await Task.yield() }
        let prompt = try #require(provider.prompts.last)
        #expect(prompt.system.contains("You are Pip"))
        #expect(prompt.messages.last?.text == "latest question")
        #expect(prompt.messages.count < 100)
        #expect(prompt.messages.first?.role == .user)
        provider.finish(); await chat.waitUntilIdle()
    }
}

struct ModelDropFolderTests {
    private func library() throws -> (ModelLibrary, URL) {
        let base = FileManager.default.temporaryDirectory.appending(path: "milo-drop-\(UUID().uuidString)")
        let drop = base.appending(path: "Documents/Models")
        return (try ModelLibrary(root: base.appending(path: "Library/Models"), dropFolder: drop), drop)
    }

    private func putModel(named name: String, in folder: URL) throws -> URL {
        let dir = folder.appending(path: name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"model_type": "qwen3_5", "quantization": {"bits": 4}}"#.utf8).write(to: dir.appending(path: "config.json"))
        try Data("{}".utf8).write(to: dir.appending(path: "tokenizer.json"))
        try Data(repeating: 3, count: 5 * 1_048_576).write(to: dir.appending(path: "model.safetensors"))
        return dir
    }

    @Test func foldersDroppedInMilosFolderAreFoundAndInstalledByMoving() async throws {
        let (lib, drop) = try library()
        #expect(lib.waiting().isEmpty)
        #expect(try drop.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let folder = try putModel(named: "Qwen-Test-4bit", in: drop)
        _ = try putModel(named: "Nested-4bit", in: drop.appending(path: "Downloads"))      // one level deeper
        try FileManager.default.createDirectory(at: drop.appending(path: "Not a model"), withIntermediateDirectories: true)
        #expect(lib.waiting().map(\.lastPathComponent) == ["Nested-4bit", "Qwen-Test-4bit"])

        let model = try await lib.installWaiting(folder) { _ in }
        #expect(model.name == "Qwen-Test-4bit" && model.files.count == 3)
        #expect(!FileManager.default.fileExists(atPath: folder.path))       // moved, not copied
        #expect(lib.installed() == [model])
        #expect(try await lib.verify(model).isEmpty)
        #expect(lib.waiting().map(\.lastPathComponent) == ["Nested-4bit"])
    }

    @Test func aFailedInstallGivesTheFolderBack() async throws {
        let (lib, drop) = try library()
        let folder = try putModel(named: "Odd-Model", in: drop)
        try Data(#"{"model_type": "not_a_real_model"}"#.utf8).write(to: folder.appending(path: "config.json"))
        await #expect(throws: ModelFolderError.unsupported("not_a_real_model")) { try await lib.installWaiting(folder) { _ in } }
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "model.safetensors").path))
        #expect(lib.installed().isEmpty)
    }

    @Test func anInstallCutShortIsPutBackNotDeleted() throws {
        let (lib, drop) = try library()
        let holder = lib.root.appending(path: ".installing-\(UUID().uuidString)")
        _ = try putModel(named: "Half-Done", in: holder)
        lib.cleanUpStaging()
        #expect(FileManager.default.fileExists(atPath: drop.appending(path: "Half-Done/model.safetensors").path))
        #expect(!FileManager.default.fileExists(atPath: holder.path))
    }

    @Test func theFolderPathIsShownFromTheAppContainer() {
        let url = URL(filePath: "/private/var/mobile/Containers/Data/Application/ABC/Documents/Models")
        #expect(ModelManagerView.shortPath(url) == "\u{2026}/Application/ABC/Documents/Models")
    }
}
