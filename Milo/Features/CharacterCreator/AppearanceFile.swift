import CharacterEngine
import SwiftUI
import UniformTypeIdentifiers

/// An appearance as a JSON file in the Files app.
struct AppearanceFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(appearance: CharacterAppearance) throws { data = try AppearanceCodec.encode(appearance) }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    /// Reads a picked file, which lives outside the app's sandbox.
    static func read(_ url: URL) throws -> CharacterAppearance {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard (values.fileSize ?? 0) < 64_000 else { throw AppearanceCodingError.unreadable }   // appearances are tiny
        return try AppearanceCodec.decode(Data(contentsOf: url))
    }
}
