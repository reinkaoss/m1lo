import CharacterEngine
import SwiftUI

/// Edits a draft; nothing is stored until Save.
@MainActor @Observable
final class CreatorModel {
    let catalog: CharacterCatalog
    private let original: (name: String, appearance: CharacterAppearance)
    var name: String
    private(set) var draft: CharacterAppearance
    var previewExpression: CharacterExpression = .idle
    /// Explains automatic fixes, e.g. a hat removed when the body changed.
    private(set) var note: String?

    init(profile: CharacterProfile, catalog: CharacterCatalog) {
        self.catalog = catalog
        original = (profile.name, profile.appearance)
        name = profile.name
        draft = profile.appearance
    }

    var hasChanges: Bool { name != original.name || draft != original.appearance }

    /// Every change goes through here so the draft is always a valid combination.
    func update(_ change: (inout CharacterAppearance) -> Void) {
        var a = draft
        change(&a)
        let (fixed, notes) = catalog.corrected(a)
        draft = fixed
        note = notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    func randomise() { draft = catalog.randomAppearance(); note = nil }
    func wear(_ id: String) {
        update { a in
            if a.accessoryIDs.contains(id) { a.accessoryIDs.removeAll { $0 == id } }
            else {
                a.accessoryIDs.removeAll { catalog.conflicts(id, $0) }
                a.accessoryIDs.append(id)
            }
        }
    }
    func apply(_ look: CharacterLook) { update { $0 = look.appearance } }
    func reset() { draft = .default; note = nil }

    func imported(_ a: CharacterAppearance) {
        update { $0 = a }
        if note != nil { note = "Imported with changes:\n" + (note ?? "") }
    }

    func binding<T>(_ keyPath: WritableKeyPath<CharacterAppearance, T>) -> Binding<T> {
        Binding(get: { self.draft[keyPath: keyPath] }, set: { v in self.update { $0[keyPath: keyPath] = v } })
    }

    func accessoryBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { self.draft.accessoryIDs.contains(id) }, set: { on in
            self.update { a in
                a.accessoryIDs.removeAll { $0 == id }
                if on { a.accessoryIDs.append(id) }
            }
        })
    }
}

struct CreatorView: View {
    let store: ProfileStore
    @State private var model: CreatorModel
    @State private var confirmDiscard = false
    @State private var importing = false
    @State private var exportFile: AppearanceFile?
    @State private var alert: String?
    @State private var wardrobeCategory: WardrobeCategory = .head
    @State private var section = "Looks"
    @Environment(\.dismiss) private var dismiss

    init(store: ProfileStore) {
        self.store = store
        _model = State(initialValue: CreatorModel(profile: store.profile, catalog: store.catalog))
    }

    private var catalog: CharacterCatalog { model.catalog }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                CharacterView(appearance: model.draft, expression: model.previewExpression)
                    .frame(height: 220)
                    .background(Color(red: 0.11, green: 0.12, blue: 0.17))
                Picker("Customisation", selection: $section) {
                    ForEach(["Looks", "Body", "Wardrobe", "Details"], id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal).padding(.bottom, 10)
                Form {
                    if let note = model.note {
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                    switch section {
                    case "Looks": looksSection
                    case "Body":
                        bodySection
                        paletteSection
                        Section("Finish") {
                            Picker("Surface", selection: Binding(get: { model.draft.finish ?? .marshmallow }, set: { value in model.update { $0.finish = value } })) {
                                ForEach(CharacterFinish.allCases, id: \.self) { Text($0.displayName).tag($0) }
                            }
                        }
                    case "Wardrobe":
                        accessorySection
                        outfitPaletteSection
                    default:
                        Section("Name") { TextField("Name", text: $model.name).autocorrectionDisabled() }
                        Section("Face") {
                            partPicker("Eyes", .eyes, \.eyesID)
                            partPicker("Mouth", .mouth, \.mouthID)
                            partPicker("Markings", .markings, \.markingsID)
                            Picker("Try an expression", selection: $model.previewExpression) {
                                ForEach(CharacterExpression.allCases, id: \.self) { Text($0.displayName).tag($0) }
                            }
                        }
                        idleSection
                        Section {
                            Button("Surprise me", systemImage: "dice") { model.randomise() }
                            Button("Reset to default", systemImage: "arrow.counterclockwise", role: .destructive) { model.reset() }
                        }
                    }
                }
            }
            .navigationTitle("Customise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .interactiveDismissDisabled(model.hasChanges)
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: AppearanceFile.readableContentTypes) { result in
                do { model.imported(try AppearanceFile.read(result.get())) }
                catch { alert = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            }
            .fileExporter(isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { exportFile = nil } }),
                          document: exportFile, contentType: .json,
                          defaultFilename: "\(model.name.isEmpty ? "Milo" : model.name) appearance") { result in
                if case .failure(let error) = result { alert = error.localizedDescription }
            }
            .alert("Couldn't do that", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
                Button("OK") {}
            } message: { Text(alert ?? "") }
        }
    }

    // MARK: Sections

    private var looksSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(CharacterLook.all) { look in
                        Button { model.apply(look) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                CharacterThumbnail(appearance: look.appearance).frame(width: 150, height: 155)
                                Text(look.name).font(.subheadline.bold()).foregroundStyle(.primary)
                                Text(look.subtitle).font(.caption).foregroundStyle(.secondary).frame(height: 36, alignment: .top)
                            }
                            .frame(width: 160).padding(10)
                            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 18))
                        }.buttonStyle(.plain)
                    }
                }
            }
            Button("Surprise me", systemImage: "shuffle") {
                if let look = CharacterLook.all.randomElement() { model.apply(look) }
            }
        } header: { Text("The little lookbook") }
          footer: { Text("Start with a look, then make it yours. Every piece can be mixed in the wardrobe.") }
    }

    private var bodySection: some View {
        Section("Body") {
            ForEach(catalog.bodyGroups, id: \.name) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.name).font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(group.bodies, id: \.self) { shape in bodyTile(shape) }
                        }
                    }
                    .scrollClipDisabled()
                }
            }
        }
    }

    private func bodyTile(_ shape: BodyShape) -> some View {
        let selected = model.draft.bodyShape == shape
        var preview = model.draft
        preview.bodyShape = shape
        let name = catalog.body(shape).name
        return Button { model.update { $0.bodyShape = shape } } label: {
            VStack(spacing: 4) {
                CharacterThumbnail(appearance: catalog.corrected(preview).appearance)
                    .frame(width: 64, height: 56)
                Text(name).font(.caption).lineLimit(1)
            }
            .padding(6)
            .background(selected ? Color.accentColor.opacity(0.25) : .clear, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) body")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var paletteSection: some View {
        Section("Colour") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(catalog.palettes) { p in
                    let selected = model.draft.paletteID == p.id
                    Button { model.update { $0.paletteID = p.id } } label: {
                        VStack(spacing: 4) {
                            Circle()
                                .fill(p.colour(for: .base).color)
                                .overlay(Circle().stroke(p.colour(for: .outline).color, lineWidth: 3))
                                .overlay(Circle().stroke(selected ? Color.white : .clear, lineWidth: 2).padding(-4))
                                .frame(width: 36, height: 36)
                            Text(p.name).font(.caption2).lineLimit(1)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(p.name) colour")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func partPicker(_ title: String, _ kind: CharacterCatalog.PartKind,
                            _ keyPath: WritableKeyPath<CharacterAppearance, String>) -> some View {
        Picker(title, selection: model.binding(keyPath)) {
            ForEach(catalog.parts(kind).filter { catalog.fits($0.id, body: model.draft.bodyShape) }) { Text($0.name).tag($0.id) }
        }
    }

    private var accessorySection: some View {
        Section {
            Picker("Collection", selection: $wardrobeCategory) {
                ForEach(WardrobeCategory.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 12) {
                Button {
                    model.update { a in a.accessoryIDs.removeAll { wardrobeCategory.contains($0) } }
                } label: {
                    VStack(spacing: 8) { Image(systemName: "circle.slash").font(.title2).frame(height: 76); Text("None").font(.caption) }
                        .frame(maxWidth: .infinity).padding(8)
                }.buttonStyle(.plain)
                ForEach(catalog.parts(.accessory).filter { wardrobeCategory.contains($0.id) }) { part in
                    wardrobeTile(part)
                }
            }
            if !model.draft.accessoryIDs.isEmpty {
                Button("Take everything off", systemImage: "hanger") { model.update { $0.accessoryIDs = [] } }
            }
        } header: { Text("Mix & match") }
          footer: { Text("Choosing a piece swaps out anything it cannot be worn with. Your other pieces stay on.") }
    }

    private func wardrobeTile(_ part: CharacterCatalog.Part) -> some View {
        let selected = model.draft.accessoryIDs.contains(part.id)
        let fits = catalog.fits(part.id, body: model.draft.bodyShape)
        var preview = model.draft
        preview.accessoryIDs = [part.id]
        return Button { model.wear(part.id) } label: {
            VStack(spacing: 5) {
                CharacterThumbnail(appearance: preview).frame(height: 76)
                Text(part.name).font(.caption).multilineTextAlignment(.center).frame(minHeight: 30)
                if !fits { Text("Try another body").font(.caption2).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity).padding(8)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08), in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain).disabled(!fits).opacity(fits ? 1 : 0.45)
        .accessibilityLabel(part.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var outfitPaletteSection: some View {
        Section("Outfit colour") {
            Toggle("Match Milo’s colour", isOn: Binding(get: { model.draft.outfitPaletteID == nil }, set: { match in
                model.update { $0.outfitPaletteID = match ? nil : $0.paletteID }
            }))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 58))], spacing: 14) {
                ForEach(catalog.palettes) { palette in
                    Button { model.update { $0.outfitPaletteID = palette.id } } label: {
                        VStack(spacing: 5) {
                            Circle().fill(palette.colour(for: .base).color)
                                .overlay(alignment: .bottomTrailing) { Circle().fill(palette.colour(for: .accent).color).frame(width: 16,height: 16) }
                                .frame(width: 32,height: 32)
                                .overlay(Circle().stroke(model.draft.outfitPaletteID == palette.id ? Color.white : .clear,lineWidth: 2).padding(-4))
                            Text(palette.name).font(.caption2)
                        }
                    }.buttonStyle(.plain).accessibilityLabel("\(palette.name) outfit")
                }
            }.padding(.vertical, 6)
        }
    }

    private var idleSection: some View {
        Section("Idle") {
            Picker("Style", selection: model.binding(\.idleStyle)) {
                ForEach(IdleStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            LabeledContent("Speed") {
                Slider(value: model.binding(\.idleSpeed), in: CharacterAppearance.speedRange, step: 0.25) {
                    Text("Speed")
                } minimumValueLabel: { Image(systemName: "tortoise") } maximumValueLabel: { Image(systemName: "hare") }
            }
            .disabled(model.draft.idleStyle == .still)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { model.hasChanges ? (confirmDiscard = true) : dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
                do { try store.save(name: model.name, appearance: model.draft); dismiss() }
                catch { alert = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            }
            .disabled(!store.canSave)
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Import appearance…", systemImage: "square.and.arrow.down") { importing = true }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Export appearance…", systemImage: "square.and.arrow.up") {
                do { exportFile = try AppearanceFile(appearance: model.draft) }
                catch { alert = error.localizedDescription }
            }
        }
    }
}
