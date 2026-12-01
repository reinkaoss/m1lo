import CryptoKit
import Foundation
import MLXEngine

/// A model the user copied onto the phone. Stored as `milo-model.json` beside the model's files.
struct InstalledModel: Codable, Identifiable, Hashable, Sendable {
    struct FileRecord: Codable, Hashable, Sendable {
        var name: String
        var size: Int
        var sha256: String
    }
    var id: UUID
    var name: String
    var modelType: String
    var quantizationBits: Int?
    var weightsBytes: Int
    var totalBytes: Int
    var importedAt: Date
    var files: [FileRecord]

    var summary: String {
        var parts = [modelType]
        if let q = quantizationBits { parts.append("\(q)-bit") }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file))
        return parts.joined(separator: " · ")
    }
}

enum ModelLibraryError: Error, LocalizedError, Equatable {
    case notEnoughSpace(needed: Int, free: Int)
    case unreadable(String)
    case notDownloaded([String])

    var errorDescription: String? {
        switch self {
        case .notDownloaded(let names):
            "\(names.joined(separator: ", ")) \(names.count == 1 ? "is" : "are") still in iCloud and not on this iPhone yet, so Milo can't copy \(names.count == 1 ? "it" : "them"). In the Files app, long-press the model folder and tap Download Now (or move it to On My iPhone). When the cloud icons have gone, import again."
        case .notEnoughSpace(let n, let f):
            "Not enough space on this iPhone: the model needs \(Self.size(n)) and \(Self.size(f)) is free."
        case .unreadable(let name): "Couldn't read \(name) from the picked folder."
        }
    }
    static func size(_ b: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file) }
}

/// Model folders in Application Support/Models, excluded from backups. Models are only ever
/// copied in by the user; nothing here downloads.
struct ModelLibrary: Sendable {
    let root: URL
    /// Milo's own folder in the Files app (On My iPhone \u{203A} Milo \u{203A} Models). Model folders put here
    /// are listed on the Model screen and installed by moving them: no file picker, no second copy.
    let dropFolder: URL?
    static let metadataName = "milo-model.json"
    private static let chunk = 4 * 1_048_576
    /// Whether a picked file is actually stored on this iPhone. Reading one that's still in iCloud blocks
    /// until iCloud downloads it (minutes for 1.7 GB), so imports check first. Replaceable in tests.
    var isOnDevice: @Sendable (URL) -> Bool = ModelLibrary.isStoredLocally

    init(root: URL, dropFolder: URL? = nil) throws {
        self.root = root
        self.dropFolder = dropFolder
        for folder in [root, dropFolder].compactMap({ $0 }) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var url = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true   // 1.6 GB has no place in an iCloud or computer backup
            try url.setResourceValues(values)
        }
    }

    static func standard() throws -> ModelLibrary {
        try ModelLibrary(root: FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true).appending(path: "Models", directoryHint: .isDirectory),
                         dropFolder: FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                            .appending(path: "Models", directoryHint: .isDirectory))
    }

    // MARK: Milo's folder in Files

    /// Model folders waiting in the drop folder: any folder with a config.json, at most two levels down
    /// (so "Models/Downloads/Qwen…" is found too).
    func waiting() -> [URL] {
        guard let drop = dropFolder else { return [] }
        let fm = FileManager.default
        func folders(in dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        func isModel(_ dir: URL) -> Bool { fm.fileExists(atPath: dir.appending(path: "config.json").path) }
        var found: [URL] = []
        for dir in folders(in: drop) {
            if isModel(dir) { found.append(dir) } else { found += folders(in: dir).filter(isModel) }
        }
        return found.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Installs a waiting folder by moving it (instant on the same disk), then hashing its files.
    /// If anything fails, or the app is closed part way, the folder goes back to Milo's folder in Files.
    func installWaiting(_ source: URL, progress: @Sendable (Double) -> Void) async throws -> InstalledModel {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: source.path)) ?? []
        try requireOnDevice(names.map { source.appending(path: $0) })
        let info = try await ModelFolder.inspect(source)

        let id = UUID()
        let holder = root.appending(path: ".installing-\(id.uuidString)", directoryHint: .isDirectory)
        let moved = holder.appending(path: source.lastPathComponent, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: moved)
        do {
            var done = 0
            var records: [InstalledModel.FileRecord] = []
            for name in info.files {
                let url = moved.appending(path: name)
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let hash = try hashFile(url) { n in
                    done += n
                    progress(info.totalBytes > 0 ? Double(done) / Double(info.totalBytes) : 1)
                }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                records.append(.init(name: name, size: size, sha256: hash))
                try Task.checkCancellation()
            }
            let model = InstalledModel(id: id, name: source.lastPathComponent, modelType: info.modelType,
                                       quantizationBits: info.quantizationBits, weightsBytes: info.weightsBytes,
                                       totalBytes: records.map(\.size).reduce(0, +), importedAt: .now, files: records)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(model).write(to: moved.appending(path: Self.metadataName))
            do {
                try FileManager.default.moveItem(at: moved, to: directory(for: model))
            } catch {
                try? FileManager.default.removeItem(at: moved.appending(path: Self.metadataName))
                throw error
            }
            try? FileManager.default.removeItem(at: holder)
            return model
        } catch {
            try? FileManager.default.moveItem(at: moved, to: source)   // give it back
            try? FileManager.default.removeItem(at: holder)
            throw error
        }
    }

    static func isStoredLocally(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              v.isUbiquitousItem == true else { return true }
        return v.ubiquitousItemDownloadingStatus != .notDownloaded
    }

    /// Refuses, before reading anything, if any of the files is still only in the cloud.
    /// Also catches the older ".name.icloud" placeholders iCloud leaves in a folder.
    private func requireOnDevice(_ urls: [URL]) throws {
        var missing: [String] = []
        for u in urls {
            let name = u.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                missing.append(String(name.dropFirst().dropLast(".icloud".count)))
            } else if !name.hasPrefix("."), !isOnDevice(u) {
                missing.append(name)
            }
        }
        if !missing.isEmpty { throw ModelLibraryError.notDownloaded(missing.sorted()) }
    }

    func directory(for model: InstalledModel) -> URL { root.appending(path: model.id.uuidString, directoryHint: .isDirectory) }

    func installed() -> [InstalledModel] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appending(path: Self.metadataName)) else { return nil }
            let decoder = JSONDecoder()   // default date strategy: exact round trip
            return try? decoder.decode(InstalledModel.self, from: data)
        }.sorted { $0.importedAt > $1.importedAt }
    }

    /// Copies a picked model folder in, hashing every file as it goes. Leaves nothing behind if it
    /// fails or the task is cancelled. `progress` receives 0...1.
    func importFolder(_ source: URL, progress: @Sendable (Double) -> Void) async throws -> InstalledModel {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let names = (try? FileManager.default.contentsOfDirectory(atPath: source.path)) ?? []
        try requireOnDevice(names.map { source.appending(path: $0) })
        let info = try await ModelFolder.inspect(source)
        let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map(Int.init) ?? Int.max
        let needed = info.totalBytes + 200 * 1_048_576
        guard free >= needed else { throw ModelLibraryError.notEnoughSpace(needed: needed, free: free) }

        let id = UUID()
        let staging = root.appending(path: ".importing-\(id.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            var copied = 0
            var records: [InstalledModel.FileRecord] = []
            for name in info.files {
                let (size, hash) = try copyHashing(source.appending(path: name), to: staging.appending(path: name)) { n in
                    copied += n
                    progress(info.totalBytes > 0 ? Double(copied) / Double(info.totalBytes) : 1)
                }
                records.append(.init(name: name, size: size, sha256: hash))
                try Task.checkCancellation()
            }
            let model = InstalledModel(id: id, name: source.lastPathComponent, modelType: info.modelType,
                                       quantizationBits: info.quantizationBits, weightsBytes: info.weightsBytes,
                                       totalBytes: records.map(\.size).reduce(0, +), importedAt: .now, files: records)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(model).write(to: staging.appending(path: Self.metadataName))
            try FileManager.default.moveItem(at: staging, to: directory(for: model))
            return model
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Imports a model from individually picked files (all the files inside a model folder), for when the
    /// picker won't select a folder. Checks the small files first so a wrong pick fails before copying 1.6 GB.
    func importFiles(_ urls: [URL], progress: @Sendable (Double) -> Void) async throws -> InstalledModel {
        let scoped = urls.map { $0.startAccessingSecurityScopedResource() }
        defer { for (u, s) in zip(urls, scoped) where s { u.stopAccessingSecurityScopedResource() } }

        try requireOnDevice(urls)
        let byName = Dictionary(urls.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
        for required in ["config.json", "tokenizer.json"] where byName[required] == nil { throw ModelFolderError.missing(required) }
        guard byName.keys.contains(where: { $0.hasSuffix(".safetensors") }) else { throw ModelFolderError.missing("the .safetensors weights") }
        guard let config = try? Data(contentsOf: byName["config.json"]!) else { throw ModelFolderError.unreadableConfig }
        let (type, quant) = try await ModelFolder.checkConfig(config)

        func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        let total = urls.map(size).reduce(0, +)
        let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map(Int.init) ?? Int.max
        guard free >= total + 200 * 1_048_576 else { throw ModelLibraryError.notEnoughSpace(needed: total + 200 * 1_048_576, free: free) }

        let id = UUID()
        let staging = root.appending(path: ".importing-\(id.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            var copied = 0
            var records: [InstalledModel.FileRecord] = []
            for (name, url) in byName.sorted(by: { $0.key < $1.key }) where !name.hasPrefix(".") {
                let (bytes, hash) = try copyHashing(url, to: staging.appending(path: name)) { n in
                    copied += n
                    progress(total > 0 ? Double(copied) / Double(total) : 1)
                }
                records.append(.init(name: name, size: bytes, sha256: hash))
                try Task.checkCancellation()
            }
            let weights = records.filter { $0.name.hasSuffix(".safetensors") }.map(\.size).reduce(0, +)
            let folderName = urls[0].deletingLastPathComponent().lastPathComponent
            let model = InstalledModel(id: id, name: folderName.isEmpty ? type : folderName, modelType: type,
                                       quantizationBits: quant, weightsBytes: weights,
                                       totalBytes: records.map(\.size).reduce(0, +), importedAt: .now, files: records)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(model).write(to: staging.appending(path: Self.metadataName))
            try FileManager.default.moveItem(at: staging, to: directory(for: model))
            return model
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Re-hashes every file. Returns the names of files that are missing or changed.
    func verify(_ model: InstalledModel, progress: @Sendable (Double) -> Void = { _ in }) async throws -> [String] {
        var done = 0
        var bad: [String] = []
        for f in model.files {
            let url = directory(for: model).appending(path: f.name)
            guard FileManager.default.fileExists(atPath: url.path) else { bad.append(f.name); continue }
            let hash = try hashFile(url) { n in
                done += n
                progress(model.totalBytes > 0 ? Double(done) / Double(model.totalBytes) : 1)
            }
            if hash != f.sha256 { bad.append(f.name) }
            try Task.checkCancellation()
        }
        return bad
    }

    func delete(_ model: InstalledModel) throws {
        try FileManager.default.removeItem(at: directory(for: model))
    }

    /// Removes half-finished imports left by a crash or force-quit.
    func cleanUpStaging() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [])) ?? []
        for d in dirs where d.lastPathComponent.hasPrefix(".importing-") { try? FileManager.default.removeItem(at: d) }
        // An install cut short holds the user's own folder: put it back in Milo's folder, never delete it.
        for d in dirs where d.lastPathComponent.hasPrefix(".installing-") {
            let inner = (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            if let drop = dropFolder {
                for f in inner {
                    try? FileManager.default.removeItem(at: f.appending(path: Self.metadataName))
                    try? FileManager.default.moveItem(at: f, to: drop.appending(path: f.lastPathComponent))
                }
            }
            if ((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []).isEmpty { try? FileManager.default.removeItem(at: d) }
        }
    }

    // MARK: Streaming copy and hash

    private func copyHashing(_ from: URL, to: URL, advanced: (Int) -> Void) throws -> (Int, String) {
        guard let input = InputStream(url: from) else { throw ModelLibraryError.unreadable(from.lastPathComponent) }
        FileManager.default.createFile(atPath: to.path, contents: nil)
        let output = try FileHandle(forWritingTo: to)
        defer { try? output.close() }
        input.open(); defer { input.close() }
        var hasher = SHA256()
        var total = 0
        var buffer = [UInt8](repeating: 0, count: Self.chunk)
        while true {
            try Task.checkCancellation()
            let n = input.read(&buffer, maxLength: buffer.count)
            if n < 0 { throw ModelLibraryError.unreadable(from.lastPathComponent) }
            if n == 0 { break }
            let data = Data(buffer[0..<n])
            hasher.update(data: data)
            try output.write(contentsOf: data)
            total += n
            advanced(n)
        }
        return (total, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private func hashFile(_ url: URL, advanced: (Int) -> Void) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: Self.chunk), !data.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: data)
            advanced(data.count)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
