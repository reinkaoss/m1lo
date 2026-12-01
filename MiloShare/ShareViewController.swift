import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Share to Milo": saves text, a link or an image into the App Group inbox, then closes.
/// It does no reading or processing itself; the app picks items up next time it opens.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: SharedView())
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await saveAndClose() }
    }

    private func saveAndClose() async {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               let data = try? await p.loadItem(forTypeIdentifier: UTType.image.identifier) {
                let bytes: Data? = (data as? URL).flatMap { try? Data(contentsOf: $0) } ?? (data as? UIImage)?.pngData() ?? (data as? Data)
                if let bytes { try? ShareInbox.save(.init(kind: .image, sharedAt: .now), imageData: bytes) }
            } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                      let url = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                try? ShareInbox.save(.init(kind: .url, text: url.absoluteString, sharedAt: .now))
            } else if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let text = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                try? ShareInbox.save(.init(kind: .text, text: String(text.prefix(20_000)), sharedAt: .now))
            }
        }
        try? await Task.sleep(for: .milliseconds(900))
        extensionContext?.completeRequest(returningItems: nil)
    }
}

private struct SharedView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 48)).foregroundStyle(.green)
            Text("Sent to Milo").font(.headline)
            Text("Open Milo to talk about it.").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}
