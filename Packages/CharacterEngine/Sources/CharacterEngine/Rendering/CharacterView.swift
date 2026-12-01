import SceneKit
import SwiftUI

/// A soft 3D companion. Reactions are transient; there are no needs or care timers.
public struct CharacterView: View {
    let appearance: CharacterAppearance
    let expression: CharacterExpression
    let fill: CGFloat
    let onReaction: ((CharacterReaction) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var scene = SCNScene()
    @State private var reaction: CharacterExpression?
    @State private var lastTouch = Date.now
    @State private var wokeDuringTouch = false

    public init(appearance: CharacterAppearance, expression: CharacterExpression, fill: CGFloat = 0.9, onReaction: ((CharacterReaction) -> Void)? = nil) {
        self.appearance = appearance; self.expression = expression; self.fill = fill; self.onReaction = onReaction
    }

    public var body: some View {
        GeometryReader { geo in
            NativeCharacterSurface(scene: scene, fps: 30)
                .scaleEffect(fill)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if reaction == .sleepy { wokeDuringTouch = true; reaction = nil; rebuild() }
                        lastTouch = .now
                        guard !reduceMotion else { return }
                        let x = Float((value.location.x / max(geo.size.width, 1) - 0.5) * 0.5)
                        let y = Float((value.location.y / max(geo.size.height, 1) - 0.5) * 0.2)
                        let character = scene.rootNode.childNode(withName: "character", recursively: false)
                        character?.eulerAngles = SCNVector3(y, x, -x * 0.15)
                        character?.childNode(withName: "gaze", recursively: true)?.position = SCNVector3(x * 0.15, -y * 0.15, 0)
                    }
                    .onEnded { _ in greet() })
        }
        .onAppear { rebuild() }
        .onDisappear { scene.isPaused = true }
        .onChange(of: appearance) { _, _ in rebuild() }
        .onChange(of: expression) { _, _ in reaction = nil; rebuild() }
        .onChange(of: reduceMotion) { _, _ in rebuild() }
        .onChange(of: scenePhase) { _, phase in scene.isPaused = phase != .active }
        .task(id: lastTouch) {
            do {
                try await Task.sleep(for: .seconds(1.5))
                reaction = nil; rebuild()
                try await Task.sleep(for: .seconds(28.5))
                if expression == .idle { reaction = .sleepy; rebuild(); onReaction?(.dozing) }
            } catch { /* Leaving the view or touching again cancels the old reaction. */ }
        }
        .accessibilityElement()
        .accessibilityLabel("Milo, \((reaction ?? expression).displayName.lowercased())")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Double-tap to say hello")
        .accessibilityAction { greet() }
    }

    private func rebuild() {
        scene = CharacterScene.make(appearance: appearance, expression: reaction ?? expression, animated: !reduceMotion)
        scene.isPaused = scenePhase != .active
    }

    private func greet() {
        onReaction?(reaction == .sleepy || wokeDuringTouch ? .wokeUp : .touched)
        wokeDuringTouch = false
        lastTouch = .now; reaction = .happy; rebuild()
        guard !reduceMotion, let node = scene.rootNode.childNode(withName: "character", recursively: false) else { return }
        node.runAction(.customAction(duration: 0.45) { node, elapsed in
            let squash = Float(sin(Double(elapsed) / 0.45 * .pi))
            node.scale = SCNVector3(1 + 0.1 * squash, 1 - 0.14 * squash, 1 + 0.06 * squash)
        })
    }
}

public struct CharacterThumbnail: View {
    let appearance: CharacterAppearance
    let expression: CharacterExpression
    #if canImport(UIKit)
    @State private var image: UIImage?
    #else
    @State private var scene = SCNScene()
    #endif
    public init(appearance: CharacterAppearance, expression: CharacterExpression = .idle) {
        self.appearance = appearance; self.expression = expression
    }
    public var body: some View {
        Group {
            #if canImport(UIKit)
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit) }
            else { Color.clear }
            #else
            NativeCharacterSurface(scene: scene, fps: 15)
            #endif
        }
        .onAppear { refresh() }
        .onChange(of: appearance) { _, _ in refresh() }
        .onChange(of: expression) { _, _ in refresh() }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private func refresh() {
        #if canImport(UIKit)
        image = CharacterPreviewCache.image(appearance: appearance, expression: expression)
        #else
        scene = CharacterScene.make(appearance: appearance, expression: expression, animated: false)
        #endif
    }
}

#if canImport(UIKit)
/// The wardrobe shows still images, keeping dozens of live GPU views out of the scrolling grid.
@MainActor private enum CharacterPreviewCache {
    static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>(); cache.countLimit = 80; cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    static func image(appearance: CharacterAppearance, expression: CharacterExpression) -> UIImage {
        let data = (try? AppearanceCodec.encode(appearance)) ?? Data()
        let key = (data.base64EncodedString()+expression.rawValue) as NSString
        if let image = cache.object(forKey: key) { return image }
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = CharacterScene.make(appearance: appearance, expression: expression, animated: false)
        let image = renderer.snapshot(atTime: 0, with: CGSize(width: 240,height: 240), antialiasingMode: .multisampling4X)
        cache.setObject(image, forKey: key, cost: 240*240*4)
        return image
    }
}
#endif

// SceneView uses an opaque backing surface. Own the native view so Milo blends into every screen.
#if canImport(UIKit)
private struct NativeCharacterSurface: UIViewRepresentable {
    let scene: SCNScene
    let fps: Int
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = fps
        view.isPlaying = true
        return view
    }
    func updateUIView(_ view: SCNView, context: Context) { if view.scene !== scene { view.scene = scene } }
}
#else
private struct NativeCharacterSurface: NSViewRepresentable {
    let scene: SCNScene
    let fps: Int
    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = fps
        view.isPlaying = true
        return view
    }
    func updateNSView(_ view: SCNView, context: Context) { if view.scene !== scene { view.scene = scene } }
}
#endif
