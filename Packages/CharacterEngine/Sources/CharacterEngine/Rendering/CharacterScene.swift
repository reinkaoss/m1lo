import SceneKit
import simd
import SwiftUI
#if canImport(UIKit)
import UIKit
private typealias NativeColour = UIColor
#else
import AppKit
private typealias NativeColour = NSColor
#endif

/// Native, local geometry. Appearance IDs remain compatible with saved profiles and backups.
@MainActor
public enum CharacterScene {
    public static func make(appearance a: CharacterAppearance, expression: CharacterExpression = .idle,
                            animated: Bool = true) -> SCNScene {
        let scene = SCNScene()
        scene.background.contents = NativeColour.clear
        let palette = CharacterRenderer.shared.catalog.palette(id: a.paletteID)
        func colour(_ slot: PaletteSlot) -> NativeColour {
            let c = palette.colour(for: slot)
            return NativeColour(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
        }
        func material(_ colour: NativeColour) -> SCNMaterial {
            let m = SCNMaterial()
            m.diffuse.contents = colour
            m.lightingModel = .physicallyBased
            m.roughness.contents = a.finish == .glazed ? 0.18 : (a.finish == .satin ? 0.48 : 0.85)
            m.metalness.contents = 0.0
            return m
        }
        let base = material(colour(.base)), accent = material(colour(.accent))
        let light = material(colour(.highlight)), dark = material(NativeColour(white: 0.055, alpha: 1))
        let white = material(NativeColour(white: 1, alpha: 1))
        dark.lightingModel = .constant
        white.lightingModel = .constant
        let character = SCNNode(); character.name = "character"
        scene.rootNode.addChildNode(character)
        @discardableResult func ellipsoid(_ x: Float, _ y: Float, _ z: Float, _ sx: Float, _ sy: Float, _ sz: Float,
                                          _ mat: SCNMaterial, parent: SCNNode? = nil) -> SCNNode {
            let g = SCNSphere(radius: 1); g.segmentCount = 48; g.materials = [mat]
            let n = SCNNode(geometry: g); n.position = SCNVector3(x, y, z); n.scale = SCNVector3(sx, sy, sz)
            (parent ?? character).addChildNode(n); return n
        }
        let clothed = a.accessoryIDs.contains { $0.hasPrefix("acc.clothes.") }
        let fit = CharacterBody(root: character, base: base, light: light, accent: accent, dark: dark, wearingClothes: clothed).build(a.bodyShape)
        let height = fit.top, width = fit.torsoWidth
        // Markings follow the torso; cheeks follow the face.
        if a.markingsID == "markings.belly", a.bodyShape != .penguin, !clothed {
            ellipsoid(0, fit.torsoY - fit.torsoHeight * 0.3, fit.torsoDepth * 0.87,
                      fit.torsoWidth * 0.55, fit.torsoHeight * 0.45, 0.1, light)
        }
        if a.markingsID == "markings.cheeks" {
            for x: Float in [-0.43, 0.43] { ellipsoid(x, fit.faceY - 0.06, fit.faceZ + 0.57, 0.11, 0.055, 0.035, accent) }
        }
        if a.markingsID == "markings.spots", !clothed {
            for side: Float in [-1, 1] { for j in 0..<3 {
                ellipsoid(side * fit.torsoWidth * 0.7, fit.torsoY + Float(j-1) * fit.torsoHeight * 0.3,
                          fit.torsoDepth * 0.72, 0.065, 0.065, 0.035, accent)
            }}
        }
        let faceAnchor = SCNNode(); faceAnchor.name = "face"
        faceAnchor.position = SCNVector3(0,fit.faceY,fit.faceZ)
        character.addChildNode(faceAnchor)
        let face = SCNNode(); face.name = "gaze"; faceAnchor.addChildNode(face)
        let smiling = expression == .happy || expression == .excited
        let closed = smiling || expression == .sleepy
        for x: Float in [-0.27, 0.27] {
            let eyeHeight: Float = closed ? 0.035 : (a.eyesID == "eyes.round" ? 0.13 : 0.16)
            let eye = ellipsoid(x, 0.15, 0.625, 0.078, eyeHeight, 0.045, dark, parent: face)
            eye.eulerAngles.z = smiling ? (x < 0 ? -0.18 : 0.18) : 0
            if !closed {
                ellipsoid(x - 0.018, 0.2, 0.667, a.eyesID == "eyes.sparkle" ? 0.035 : 0.019, 0.027, 0.009, white, parent: face)
                if animated {
                    eye.runAction(.repeatForever(.sequence([.wait(duration: 3.8), .scaleY(to: 0.018, duration: 0.08), .scaleY(to: CGFloat(eyeHeight), duration: 0.12)])))
                }
            }
        }
        let open = expression == .talking || expression == .surprised
        let mouthAnchor = SCNNode()
        if a.bodyShape == .dino { mouthAnchor.position = SCNVector3(0,-0.08,0.23) }
        if a.bodyShape == .fox { mouthAnchor.position = SCNVector3(0,-0.02,0.1) }
        if a.bodyShape == .penguin { mouthAnchor.isHidden = true }
        face.addChildNode(mouthAnchor)
        if open {
            let mouth = ellipsoid(0, -0.12, 0.66, 0.085, 0.11, 0.025, dark, parent: mouthAnchor)
            if animated && expression == .talking {
                mouth.runAction(.repeatForever(.sequence([.scaleY(to: 0.035, duration: 0.16), .scaleY(to: 0.11, duration: 0.2)])))
            }
        } else {
            // A tiny curved smile assembled in 3D, following the surface of the face.
            for i in 0...12 {
                let x = Float(i - 6) / 50
                let y: Float = expression == .sad ? -0.17 - x * x * 2 : -0.17 + x * x * 2
                ellipsoid(x, y, 0.658, 0.016, 0.016, 0.018, dark, parent: mouthAnchor)
            }
            if a.mouthID == "mouth.cat" { ellipsoid(0, -0.085, 0.67, 0.035, 0.025, 0.02, dark, parent: mouthAnchor) }
            if a.mouthID == "mouth.fang" { ellipsoid(0.07, -0.18, 0.68, 0.026, 0.055, 0.015, white, parent: mouthAnchor) }
        }
        if expression == .thinking || expression == .focused { face.eulerAngles.z = 0.1 }
        let outfit = CharacterCatalog.bundled.palette(id: a.outfitPaletteID ?? a.paletteID)
        for accessory in a.accessoryIDs {
            let piece = SCNNode(); piece.name = accessory
            let isFace = accessory == "acc.glasses" || accessory.hasPrefix("acc.face.")
            (isFace ? face : character).addChildNode(piece)
            if accessory.hasPrefix("acc.clothes.") || accessory.hasPrefix("acc.neck.") || accessory == "acc.back.backpack" {
                piece.position = SCNVector3(0,fit.torsoY,0)
                piece.scale = SCNVector3(fit.torsoWidth/0.86,fit.torsoHeight/0.72,fit.torsoDepth/0.65)
                if accessory.hasPrefix("acc.neck.") {
                    let neckline = min(fit.torsoY+fit.torsoHeight*0.6,fit.faceY-0.28)
                    piece.position = SCNVector3(0,neckline+0.27*fit.torsoHeight/0.72,0)
                }
                let wardrobe = CharacterWardrobe(root: piece, height: 0.72, width: 0.86, palette: outfit,
                    garmentMesh: accessory.hasPrefix("acc.clothes.") ? CharacterBody.garmentMesh(body: character, fit: fit) : nil,
                    includeSleeves: [.blob,.round].contains(a.bodyShape))
                wardrobe.render(accessory)
                if accessory.hasPrefix("acc.clothes."), accessory != "acc.clothes.overalls" {
                    for arm in character.childNodes where arm.name == "arm" {
                        let sleeve = SCNNode(geometry: arm.geometry?.copy() as? SCNGeometry)
                        sleeve.geometry?.materials = [wardrobe.fabric]
                        sleeve.simdTransform = simd_inverse(piece.simdTransform) * arm.simdTransform
                        sleeve.scale = SCNVector3(Float(sleeve.scale.x)*1.04,Float(sleeve.scale.y)*1.01,Float(sleeve.scale.z)*1.04)
                        piece.addChildNode(sleeve)
                    }
                }
            } else if accessory.hasPrefix("acc.feet.") {
                if [.cat,.fox,.penguin,.axolotl].contains(a.bodyShape) { piece.scale = SCNVector3(0.67,0.8,0.85); piece.position = SCNVector3(0,fit.bottom*0.2,0) }
                CharacterWardrobe(root: piece, height: -fit.bottom - 0.02, width: width, palette: outfit).render(accessory)
            } else {
                CharacterWardrobe(root: piece, height: height, width: width, palette: outfit).render(accessory)
            }
        }
        // Soft contact shadow without an infinite floor, so the scene fits any app surface.
        let shadow = SCNNode(geometry: SCNSphere(radius: 1))
        let shadowMaterial = SCNMaterial(); shadowMaterial.diffuse.contents = NativeColour(white: 0, alpha: 0.13)
        shadowMaterial.lightingModel = .constant; shadow.geometry?.materials = [shadowMaterial]
        shadow.scale = SCNVector3(0.82, 0.012, 0.48); shadow.position = SCNVector3(0, fit.bottom - 0.08, 0)
        scene.rootNode.addChildNode(shadow)
        let camera = SCNNode(); camera.camera = SCNCamera(); camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = a.accessoryIDs.contains("acc.hat.wizard") || a.accessoryIDs.contains("acc.prop.balloon") ? 2.15 : 1.85; camera.position = SCNVector3(0, 0.3, 6)
        camera.eulerAngles.x = -0.045; scene.rootNode.addChildNode(camera)
        func lamp(_ type: SCNLight.LightType, _ intensity: CGFloat, _ position: SCNVector3) {
            let n = SCNNode(); n.light = SCNLight(); n.light?.type = type; n.light?.intensity = intensity
            n.position = position; n.look(at: SCNVector3(0, 0, 0)); scene.rootNode.addChildNode(n)
        }
        lamp(.ambient, 180, SCNVector3(0, 0, 0))
        lamp(.omni, 350, SCNVector3(-3, 4, 5))
        lamp(.omni, 100, SCNVector3(3, 1, -2))
        if animated && a.idleStyle != .still {
            let duration = 1.8 / a.idleSpeed
            let up = SCNAction.moveBy(x: 0, y: a.idleStyle == .float ? 0.1 : 0.045, z: 0, duration: duration)
            up.timingMode = .easeInEaseOut
            character.runAction(.repeatForever(.sequence([up, up.reversed()])))
        }
        return scene
    }

    #if canImport(UIKit)
    public static func snapshot(appearance: CharacterAppearance) -> UIImage {
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = make(appearance: appearance, animated: false)
        return renderer.snapshot(atTime: 0, with: CGSize(width: 320, height: 320), antialiasingMode: .multisampling4X)
    }
    #endif
}

private extension SCNAction {
    static func scaleY(to value: CGFloat, duration: TimeInterval) -> SCNAction {
        .customAction(duration: duration) { node, _ in node.scale = SCNVector3(Float(node.scale.x), Float(value), Float(node.scale.z)) }
    }
}
