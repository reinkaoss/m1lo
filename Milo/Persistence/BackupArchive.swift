import CommonCrypto
import CryptoKit
import Foundation

/// Milo's full backup file (`.milobackup`): the database, library documents and settings, optionally encrypted.
///
/// Layout:
/// ```
/// "MILOBAK2"  8 bytes magic
/// flags       1 byte  (bit 0: encrypted)
/// [if encrypted] salt 16 bytes, PBKDF2 rounds UInt32 BE, nonce prefix 8 bytes
/// body        plain:     the container
///             encrypted: chunks of [length UInt32 BE][AES-GCM combined box], 1 MiB of container each.
///                        Nonce = prefix + chunk number; the last chunk is sealed with "last" as
///                        authenticated data, so a cut-short file is detected.
/// container   [manifest length UInt32 BE][manifest JSON][file bytes in manifest order]
/// ```
enum BackupArchive {
    static let magic = Data("MILOBAK2".utf8)
    static let formatVersion = 1
    static let chunkSize = 1 << 20
    static let rounds: UInt32 = 310_000   // PBKDF2-SHA256, as OWASP recommends

    struct Manifest: Codable, Equatable {
        struct File: Codable, Equatable { var path: String; var size: Int; var sha256: String }
        var formatVersion: Int
        var createdAt: Date
        var appVersion: String
        var schemaVersion: Int
        var files: [File]
        var settings: [String: String]
    }

    enum Failure: Error, LocalizedError, Equatable {
        case notABackup, needsPassphrase, wrongPassphrase, damaged(String), newerFormat(Int)
        var errorDescription: String? {
            switch self {
            case .notABackup: "This file isn't a Milo backup."
            case .needsPassphrase: "This backup is encrypted. Enter its passphrase."
            case .wrongPassphrase: "That passphrase doesn't open this backup. Nothing has been changed."
            case .damaged(let why): "This backup is damaged and can't be restored (\(why)). Nothing has been changed."
            case .newerFormat(let v): "This backup was made by a newer version of Milo (format \(v)). Update Milo, then try again."
            }
        }
    }

    static func isArchive(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: magic.count)) == magic
    }

    static func isEncrypted(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard (try? h.read(upToCount: magic.count)) == magic, let f = try? h.read(upToCount: 1), f.count == 1 else { return false }
        return f[0] & 1 == 1
    }

    // MARK: Writing

    /// Writes `files` (path in archive → file on disk) and `settings` into `output`.
    static func write(to output: URL, files: [(path: String, url: URL)], settings: [String: String], schemaVersion: Int,
                      appVersion: String, passphrase: String?) throws {
        var entries: [Manifest.File] = []
        for f in files {
            entries.append(.init(path: f.path, size: try size(f.url), sha256: try sha256(f.url)))
        }
        let manifest = Manifest(formatVersion: formatVersion, createdAt: .now, appVersion: appVersion,
                                schemaVersion: schemaVersion, files: entries, settings: settings)
        let manifestData = try JSONEncoder().encode(manifest)

        FileManager.default.createFile(atPath: output.path, contents: nil)
        let out = try FileHandle(forWritingTo: output)
        defer { try? out.close() }
        try out.write(contentsOf: magic)

        let sink: (Data, Bool) throws -> Void
        if let passphrase, !passphrase.isEmpty {
            try out.write(contentsOf: Data([1]))
            let salt = random(16), prefix = random(8)
            try out.write(contentsOf: salt + be32(rounds) + prefix)
            let key = try deriveKey(passphrase, salt: salt, rounds: rounds)
            var counter: UInt32 = 0
            sink = { chunk, last in
                let box = try AES.GCM.seal(chunk, using: key, nonce: try nonce(prefix, counter), authenticating: Data(last ? "last".utf8 : "more".utf8))
                guard let combined = box.combined else { throw Failure.damaged("encryption failed") }
                try out.write(contentsOf: be32(UInt32(combined.count)) + combined)
                counter += 1
            }
        } else {
            try out.write(contentsOf: Data([0]))
            sink = { chunk, _ in try out.write(contentsOf: chunk) }
        }

        // Stream the container through the sink in fixed-size pieces.
        var buffer = be32(UInt32(manifestData.count)) + manifestData
        func flush(final: Bool) throws {
            while buffer.count >= chunkSize || (final && !buffer.isEmpty) {
                let take = min(chunkSize, buffer.count)
                let piece = buffer.prefix(take)
                buffer.removeFirst(take)
                try sink(Data(piece), final && buffer.isEmpty)
            }
        }
        for f in files {
            let h = try FileHandle(forReadingFrom: f.url)
            defer { try? h.close() }
            while let data = try h.read(upToCount: chunkSize), !data.isEmpty {
                buffer += data
                try flush(final: false)
            }
        }
        if buffer.isEmpty {
            try sink(Data(), true)   // an encrypted archive always ends with a "last" chunk
        } else {
            try flush(final: true)
        }
    }

    // MARK: Reading

    /// Reads the manifest only (the dry run). Throws `.needsPassphrase` / `.wrongPassphrase` for encrypted files.
    static func manifest(of url: URL, passphrase: String?) throws -> Manifest {
        var result: Manifest?
        try read(url, passphrase: passphrase, extractTo: nil) { result = $0 }
        guard let result else { throw Failure.damaged("no manifest") }
        return result
    }

    /// Extracts every file into `folder`, checking each against its hash. Returns the manifest.
    @discardableResult
    static func extract(_ url: URL, passphrase: String?, to folder: URL) throws -> Manifest {
        var result: Manifest?
        try read(url, passphrase: passphrase, extractTo: folder) { result = $0 }
        guard let result else { throw Failure.damaged("no manifest") }
        return result
    }

    private static func read(_ url: URL, passphrase: String?, extractTo folder: URL?, manifest gotManifest: (Manifest) -> Void) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard try input.read(upToCount: magic.count) == magic, let flags = try input.read(upToCount: 1), flags.count == 1 else {
            throw Failure.notABackup
        }

        // A source of decrypted container bytes.
        var pending = Data()
        var finished = false
        let next: () throws -> Data?
        if flags[0] & 1 == 1 {
            guard let passphrase, !passphrase.isEmpty else { throw Failure.needsPassphrase }
            guard let head = try input.read(upToCount: 28), head.count == 28 else { throw Failure.damaged("header cut short") }
            let salt = head.prefix(16), rounds = uint32(head.subdata(in: 16..<20)), prefix = head.suffix(8)
            guard rounds >= 100_000, rounds <= 10_000_000 else { throw Failure.damaged("bad key settings") }
            let key = try deriveKey(passphrase, salt: Data(salt), rounds: rounds)
            var counter: UInt32 = 0
            next = {
                guard !finished else { return nil }
                guard let lenData = try input.read(upToCount: 4), lenData.count == 4 else { throw Failure.damaged("file cut short") }
                let len = Int(uint32(lenData))
                guard len >= 28, len <= chunkSize + 64, let combined = try input.read(upToCount: len), combined.count == len else {
                    throw Failure.damaged("file cut short")
                }
                let box: AES.GCM.SealedBox
                do { box = try AES.GCM.SealedBox(combined: combined) } catch { throw Failure.damaged("unreadable block") }
                guard box.nonce.withUnsafeBytes({ Data($0) }) == (try nonce(Data(prefix), counter)).withUnsafeBytes({ Data($0) }) else {
                    throw Failure.damaged("blocks out of order")
                }
                if let plain = try? AES.GCM.open(box, using: key, authenticating: Data("more".utf8)) {
                    counter += 1; return plain
                }
                if let plain = try? AES.GCM.open(box, using: key, authenticating: Data("last".utf8)) {
                    counter += 1; finished = true; return plain
                }
                throw counter == 0 ? Failure.wrongPassphrase : Failure.damaged("a block failed its check")
            }
        } else {
            next = {
                guard let d = try input.read(upToCount: chunkSize), !d.isEmpty else { finished = true; return nil }
                return d
            }
        }
        func take(_ n: Int) throws -> Data {
            while pending.count < n {
                guard let more = try next() else { throw Failure.damaged("file cut short") }
                pending += more
            }
            let out = pending.prefix(n)
            pending.removeFirst(n)
            return Data(out)
        }

        let mlen = Int(uint32(try take(4)))
        guard mlen > 0, mlen < 50_000_000 else { throw Failure.damaged("bad manifest") }
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: try take(mlen)) else { throw Failure.damaged("bad manifest") }
        guard manifest.formatVersion <= formatVersion else { throw Failure.newerFormat(manifest.formatVersion) }
        gotManifest(manifest)
        guard let folder else { return }

        for f in manifest.files {
            guard !f.path.contains(".."), !f.path.hasPrefix("/") else { throw Failure.damaged("unsafe path \(f.path)") }
            let dest = folder.appending(path: f.path)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            let out = try FileHandle(forWritingTo: dest)
            var hasher = SHA256()
            var remaining = f.size
            while remaining > 0 {
                let piece = try take(min(remaining, chunkSize))
                hasher.update(data: piece)
                try out.write(contentsOf: piece)
                remaining -= piece.count
            }
            try out.close()
            guard hex(hasher.finalize()) == f.sha256 else { throw Failure.damaged("\(f.path) failed its checksum") }
        }
        // Encrypted archives must end with the "last" block; anything else means truncation.
        if flags[0] & 1 == 1 { while try next() != nil {} ; guard finished else { throw Failure.damaged("file cut short") } }
    }

    // MARK: Helpers

    static func deriveKey(_ passphrase: String, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        var key = [UInt8](repeating: 0, count: 32)
        let pw = Array(passphrase.utf8)
        let status = salt.withUnsafeBytes { s in
            pw.withUnsafeBufferPointer { p in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }, pw.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &key, key.count)
            }
        }
        guard status == kCCSuccess else { throw Failure.damaged("key derivation failed") }
        return SymmetricKey(data: key)
    }

    static func nonce(_ prefix: Data, _ counter: UInt32) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: prefix + be32(counter))
    }

    static func random(_ n: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return Data(bytes)
    }

    static func be32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
    static func uint32(_ d: Data) -> UInt32 { d.reduce(0) { $0 << 8 | UInt32($1) } }
    static func size(_ url: URL) throws -> Int { try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    static func sha256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let d = try h.read(upToCount: chunkSize), !d.isEmpty { hasher.update(data: d) }
        return hex(hasher.finalize())
    }
}
