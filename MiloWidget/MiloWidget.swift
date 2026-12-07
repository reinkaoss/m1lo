import SwiftUI
import WidgetKit

/// Milo on the Home Screen and Lock Screen: the character, from the snapshot the app writes.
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

/// Just Milo, as large as the widget allows. Tapping it opens Milo already listening.
struct MiloWidgetView: View {
    let entry: MiloEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack { AccessoryWidgetBackground(); Image(systemName: "waveform").font(.title2) }
            default:
                milo.padding(family == .systemSmall ? -6 : 0)
            }
        }
        .widgetURL(URL(string: "milo://talk"))
        .containerBackground(Color(red: 0.11, green: 0.12, blue: 0.17), for: .widget)
        .accessibilityLabel("Talk to \(entry.name)")
    }

    @ViewBuilder private var milo: some View {
        if let image = entry.image {
            Image(uiImage: image).resizable().aspectRatio(1, contentMode: .fit)
        } else {
            Image(systemName: "face.smiling").resizable().aspectRatio(contentMode: .fit).padding(24).foregroundStyle(.white)
        }
    }
}

@main
struct MiloWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MiloWidget", provider: MiloProvider()) { MiloWidgetView(entry: $0) }
            .configurationDisplayName("Milo")
            .description("Tap to talk to Milo.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular])
    }
}
