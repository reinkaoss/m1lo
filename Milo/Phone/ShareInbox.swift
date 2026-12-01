import Foundation

/// Things shared into Milo from other apps, waiting in the App Group folder for the app to pick up.
/// The share extension only saves; the app does any reading (including OCR) when it next opens.
enum ShareInbox {
    struct Item: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case text, url, image }
        var kind: Kind
        var text: String?
        var imageFile: String?
        var sharedAt: Date
    }

    static func folder(in group: URL? = WidgetSnapshot.folder) -> URL? {
        group?.appending(path: "Inbox", directoryHint: .isDirectory)
    }

    /// Used by the share extension.
    static func save(_ item: Item, imageData: Data? = nil, in group: URL? = WidgetSnapshot.folder) throws {
        guard let folder = folder(in: group) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        var item = item
        if let imageData {
            item.imageFile = "\(id).img"
            try imageData.write(to: folder.appending(path: item.imageFile!), options: .completeFileProtectionUntilFirstUserAuthentication)
        }
        try JSONEncoder().encode(item).write(to: folder.appending(path: "\(id).json"), options: .completeFileProtectionUntilFirstUserAuthentication)
    }

    /// Takes everything waiting, oldest first, removing it from the inbox.
    static func takeAll(in group: URL? = WidgetSnapshot.folder) -> [(item: Item, image: Data?)] {
        guard let folder = folder(in: group),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        var out: [(Item, Data?)] = []
        for f in files where f.pathExtension == "json" {
            defer { try? FileManager.default.removeItem(at: f) }
            guard let data = try? Data(contentsOf: f), let item = try? JSONDecoder().decode(Item.self, from: data) else { continue }
            var image: Data?
            if let name = item.imageFile {
                let u = folder.appending(path: name)
                image = try? Data(contentsOf: u)
                try? FileManager.default.removeItem(at: u)
            }
            out.append((item, image))
        }
        return out.sorted { $0.0.sharedAt < $1.0.sharedAt }
    }
}
