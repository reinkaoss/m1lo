import SwiftUI

public enum CharacterReaction: Sendable {
    case touched, wokeUp, dozing
    public var phrase: String {
        switch self {
        case .touched: ["Boop!", "Oh, hi!", "That tickles.", "You rang?"].randomElement()!
        case .wokeUp: "I'm here. Just resting my eyes."
        case .dozing: "A little daydream…"
        }
    }
}

/// A small, ephemeral character aside. These reactions are never inserted into the chat history.
public struct CharacterSpeechBubble: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color(red: 0.2,green: 0.19,blue: 0.25))
            .padding(.horizontal, 15).padding(.vertical, 10)
            .background(Color(red: 0.97,green: 0.94,blue: 0.88), in: .rect(cornerRadius: 17))
            .overlay(alignment: .bottomLeading) {
                BubbleTail().fill(Color(red: 0.97,green: 0.94,blue: 0.88))
                    .frame(width: 14,height: 9).offset(x: 19,y: 8)
            }
            .padding(.bottom, 8)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Milo says: \(text)")
    }
}

private struct BubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: 0,y: 0))
            p.addLine(to: CGPoint(x: rect.width,y: 0))
            p.addQuadCurve(to: CGPoint(x: 0,y: rect.height),control: CGPoint(x: rect.width*0.4,y: rect.height*0.8))
            p.closeSubpath()
        }
    }
}
