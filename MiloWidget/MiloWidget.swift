import SwiftUI
import WidgetKit

/// Milo on the Home Screen: mood and the most urgent need, from the snapshot the app writes.
struct MiloEntry: TimelineEntry {
    let date: Date
    let name: String
    let state: CareState?
    let image: UIImage?
}

struct MiloProvider: TimelineProvider {
    func placeholder(in context: Context) -> MiloEntry { MiloEntry(date: .now, name: "Milo", state: CareState(), image: nil) }

    func getSnapshot(in context: Context, completion: @escaping (MiloEntry) -> Void) {
        completion(entries(from: .now).first ?? placeholder(in: context))
    }

    /// Needs are projected forward with the same model the app uses, every 30 minutes for six hours.
    func getTimeline(in context: Context, completion: @escaping (Timeline<MiloEntry>) -> Void) {
        completion(Timeline(entries: entries(from: .now), policy: .after(.now.addingTimeInterval(6 * 3600))))
    }

    private func entries(from start: Date) -> [MiloEntry] {
        let snap = WidgetSnapshot.read()
        let image = snap.flatMap { s in WidgetSnapshot.folder.flatMap { UIImage(contentsOfFile: $0.appending(path: s.imageFile).path) } }
        return (0..<12).map { i in
            let t = start.addingTimeInterval(Double(i) * 1800)
            return MiloEntry(date: t, name: snap?.name ?? "Milo", state: nil, image: image)
        }
    }
}

struct MiloWidgetView: View {
    let entry: MiloEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .systemSmall {
                VStack(spacing: 4) {
                    milo.frame(height: 90)
                    Text(entry.name).font(.headline)
                }
            } else {
                HStack(spacing: 14) {
                    milo.frame(width: 120, height: 120)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.name).font(.headline)
                        Text("A little company.").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .widgetURL(URL(string: "milo://home"))
        .containerBackground(Color(red: 0.11, green: 0.12, blue: 0.17), for: .widget)
        .foregroundStyle(.white)
    }

    @ViewBuilder private var milo: some View {
        if let image = entry.image {
            Image(uiImage: image).resizable().aspectRatio(1, contentMode: .fit)
                .accessibilityLabel("\(entry.name)")
        } else {
            Image(systemName: "face.smiling").resizable().aspectRatio(contentMode: .fit)
        }
    }
}

@main
struct MiloWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MiloWidget", provider: MiloProvider()) { MiloWidgetView(entry: $0) }
            .configurationDisplayName("Milo")
            .description("A little company on your Home Screen.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}
