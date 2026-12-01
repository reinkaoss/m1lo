import Foundation

public enum WardrobeCategory: String, CaseIterable, Identifiable, Sendable {
    case head = "Headwear", clothes = "Clothing", face = "Eyewear", neck = "Neckwear", back = "Back", feet = "Footwear", prop = "Little extras"
    public var id: String { rawValue }
    public var symbol: String {
        switch self {
        case .head: "crown"; case .clothes: "tshirt"; case .face: "eyeglasses"
        case .neck: "sparkles"; case .back: "backpack"; case .feet: "shoe"; case .prop: "wand.and.stars"
        }
    }
    public func contains(_ id: String) -> Bool {
        switch self {
        case .head: id.hasPrefix("acc.hat.") || ["acc.leaf","acc.bow"].contains(id)
        case .face: id == "acc.glasses" || id.hasPrefix("acc.face.")
        case .clothes: id.hasPrefix("acc.clothes.")
        case .neck: id.hasPrefix("acc.neck.")
        case .back: id.hasPrefix("acc.back.")
        case .feet: id.hasPrefix("acc.feet.")
        case .prop: id.hasPrefix("acc.prop.")
        }
    }
}

public struct CharacterLook: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let appearance: CharacterAppearance

    private init(_ id: String, _ name: String, _ subtitle: String, body: BodyShape = .blob,
                 colour: String, outfit: String, pieces: [String], finish: CharacterFinish = .marshmallow) {
        self.id = id; self.name = name; self.subtitle = subtitle
        var a = CharacterAppearance.default
        a.bodyShape = body; a.paletteID = "palette."+colour; a.outfitPaletteID = "palette."+outfit
        a.accessoryIDs = pieces.map { "acc."+$0 }; a.finish = finish
        a.markingsID = "markings.cheeks"
        self.appearance = a
    }
    public static let all: [CharacterLook] = [
        .init("bookshop", "Bookshop Sunday", "One more chapter.", colour: "vanilla", outfit: "terracotta", pieces: ["hat.beanie","clothes.sweater","glasses","prop.coffee"]),
        .init("stargazer", "Stargazer", "A pocketful of wishes.", body: .ghost, colour: "lavender", outfit: "midnight", pieces: ["hat.wizard","back.cape","prop.wand"]),
        .init("forager", "Forest Forager", "Small woodland wonders.", colour: "pistachio", outfit: "cherry", pieces: ["hat.mushroom","clothes.overalls","feet.boots"]),
        .init("rain", "Puddle Club", "Rain is an invitation.", body: .frog, colour: "matcha", outfit: "butter", pieces: ["hat.bucket","clothes.raincoat","feet.boots"]),
        .init("moon", "Moon Walker", "Next stop: everywhere.", colour: "cloud", outfit: "ocean", pieces: ["hat.antenna","clothes.space","back.backpack","feet.sneakers"], finish: .satin),
        .init("angel", "Cloud Nine", "Soft as a daydream.", colour: "rosewater", outfit: "vanilla", pieces: ["hat.halo","back.wings","neck.pendant"]),
        .init("studio", "Studio Sessions", "Do not disturb the groove.", body: .cat, colour: "slate", outfit: "lavender", pieces: ["hat.headphones","clothes.hoodie","feet.sneakers"]),
        .init("party", "Birthday Energy", "Every day deserves a little confetti.", colour: "peach", outfit: "berry", pieces: ["hat.crown","neck.bowtie","prop.balloon"], finish: .glazed),
        .init("artist", "Little Atelier", "Beautifully unfinished.", colour: "vanilla", outfit: "ink", pieces: ["hat.beret","clothes.sailor","neck.bandana"]),
        .init("fairy", "Petal Post", "Delivering good things.", body: .axolotl, colour: "rosewater", outfit: "pistachio", pieces: ["hat.flower","back.fairy","prop.wand"]),
        .init("blacktie", "Very Important Bean", "A tiny formal occasion.", body: .penguin, colour: "slate", outfit: "cherry", pieces: ["clothes.tuxedo","neck.bowtie","face.monocle"]),
        .init("trail", "After-dark Explorer", "Follow the fireflies.", body: .fox, colour: "terracotta", outfit: "matcha", pieces: ["neck.bandana","back.backpack","feet.boots","prop.lantern"])
    ]
}
