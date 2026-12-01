import SceneKit
#if canImport(UIKit)
import UIKit
private typealias WardrobeColour = UIColor
#else
import AppKit
private typealias WardrobeColour = NSColor
#endif

/// Each piece is local geometry, fitted to the same body dimensions as CharacterScene.
@MainActor
struct CharacterWardrobe {
    let root: SCNNode
    let height: Float
    let width: Float
    let fabric: SCNMaterial
    let trim: SCNMaterial
    let cream: SCNMaterial
    let ink: SCNMaterial
    let gold: SCNMaterial
    let garmentMesh: SCNGeometry?
    let garmentVertices: [SCNVector3]
    let includeSleeves: Bool

    init(root: SCNNode, height: Float, width: Float, palette: Palette, garmentMesh: SCNGeometry? = nil, includeSleeves: Bool = true) {
        self.includeSleeves = includeSleeves
        self.garmentMesh = garmentMesh
        self.garmentVertices = garmentMesh?.sources(for: .vertex).first.map(CharacterBody.coordinates) ?? []
        self.root = root; self.height = height; self.width = width
        func material(_ c: RGBA, roughness: Double = 0.9) -> SCNMaterial {
            let m = SCNMaterial(); m.lightingModel = .physicallyBased
            m.diffuse.contents = WardrobeColour(red: CGFloat(c.r)/255, green: CGFloat(c.g)/255, blue: CGFloat(c.b)/255, alpha: 1)
            m.roughness.contents = roughness; return m
        }
        fabric = material(palette.colour(for: .base))
        trim = material(palette.colour(for: .accent))
        cream = material(RGBA(hex: 0xFFF1D6))
        ink = material(RGBA(hex: 0x252B3D)); ink.lightingModel = .constant
        gold = material(RGBA(hex: 0xEBC466), roughness: 0.45)
    }

    @discardableResult func add(_ geometry: SCNGeometry, _ x: Float, _ y: Float, _ z: Float, _ material: SCNMaterial) -> SCNNode {
        geometry.materials = [material]
        let n = SCNNode(geometry: geometry)
        var depth = z
        if z > 0.55, !garmentVertices.isEmpty {
            let near = garmentVertices.filter { abs(Float($0.x)-x) < 0.12 && abs(Float($0.y)-y) < 0.1 }
            if let front = near.map({ Float($0.z) }).max() { depth = front+0.035 }
        }
        n.position = SCNVector3(x,y,depth); root.addChildNode(n); return n
    }
    @discardableResult func ball(_ x: Float, _ y: Float, _ z: Float, _ sx: Float, _ sy: Float, _ sz: Float, _ m: SCNMaterial) -> SCNNode {
        let g = SCNSphere(radius: 1); g.segmentCount = 24
        let n = add(g,x,y,z,m); n.scale = SCNVector3(sx,sy,sz); return n
    }
    @discardableResult func box(_ x: Float, _ y: Float, _ z: Float, _ w: CGFloat, _ h: CGFloat, _ d: CGFloat, _ m: SCNMaterial) -> SCNNode {
        add(SCNBox(width: w,height: h,length: d,chamferRadius: min(w,h,d)*0.25),x,y,z,m)
    }
    @discardableResult func ring(_ x: Float, _ y: Float, _ z: Float, _ radius: CGFloat, _ tube: CGFloat, _ m: SCNMaterial, front: Bool = false) -> SCNNode {
        let n = add(SCNTorus(ringRadius: radius,pipeRadius: tube),x,y,z,m)
        if front { n.eulerAngles.x = .pi/2 }; return n
    }
    func star(_ x: Float, _ y: Float, _ z: Float, size: Float, _ m: SCNMaterial) {
        var vertices = [SCNVector3(0,0,0)]
        for i in 0..<10 {
            let angle = Float(i) * .pi / 5 + .pi/2, r = i.isMultiple(of: 2) ? size : size*0.45
            vertices.append(SCNVector3(cos(angle)*r,sin(angle)*r,0))
        }
        var indices = [Int32]()
        for i in 1...10 { indices += [0,Int32(i),Int32(i == 10 ? 1 : i+1)] }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)], elements: [SCNGeometryElement(indices: indices,primitiveType: .triangles)])
        let mat = m.copy() as! SCNMaterial; mat.isDoubleSided = true
        add(g,x,y,z,mat)
    }
    /// A fitted lower-body shell, open above the chest so clothes never cover the face.
    func garment(_ m: SCNMaterial, top: Float = -0.25) {
        if let garmentMesh {
            let g = garmentMesh.copy() as! SCNGeometry
            let mat = m.copy() as! SCNMaterial; mat.isDoubleSided = true
            add(g,0,0,0,mat).name = "garment"; return
        }
        let rows = 18, columns = 40
        let start = acos(top/height)
        var vertices = [SCNVector3](), normals = [SCNVector3](), indices = [Int32]()
        for row in 0...rows {
            let theta = start + (Float.pi-start)*Float(row)/Float(rows)
            for col in 0...columns {
                let phi = 2*Float.pi*Float(col)/Float(columns)
                let x = sin(theta)*cos(phi), y = cos(theta), z = sin(theta)*sin(phi)
                vertices.append(SCNVector3(x*(width+0.025),y*(height+0.018),z*0.68))
                normals.append(SCNVector3(x,y,z))
            }
        }
        for r in 0..<rows { for c in 0..<columns {
            let i = Int32(r*(columns+1)+c), next = i+Int32(columns+1)
            indices += [i,next,i+1,i+1,next,next+1]
        }}
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices),SCNGeometrySource(normals: normals)], elements: [SCNGeometryElement(indices: indices,primitiveType: .triangles)])
        let mat = m.copy() as! SCNMaterial; mat.isDoubleSided = true
        add(g,0,0,0,mat)
    }

    func render(_ id: String) {
        switch id {
        case "acc.leaf":
            ball(0.12,height+0.13,0,0.12,0.3,0.065,trim).eulerAngles.z = -0.65
        case "acc.bow":
            bow(y: height+0.02,z: 0.2)
        case "acc.hat.cap":
            ball(0,height-0.02,0,0.64,0.3,0.55,fabric)
            ball(0,height-0.1,0.44,0.67,0.055,0.34,trim)
        case "acc.hat.crown":
            ring(0,height,0,0.37,0.085,gold)
            for x: Float in [-0.32,0,0.32] {
                add(SCNCone(topRadius: 0,bottomRadius: 0.12,height: 0.3),x,height+0.15,0.15,gold)
                ball(x,height+0.29,0.15,0.045,0.045,0.045,trim)
            }
        case "acc.hat.beanie":
            ball(0,height-0.02,0,0.61,0.35,0.53,fabric)
            ring(0,height-0.08,0,0.51,0.085,trim)
            ball(0,height+0.34,0,0.14,0.14,0.14,cream)
            for x: Float in [-0.4,-0.2,0,0.2,0.4] { ball(x,height+0.04,0.46,0.018,0.13,0.02,trim) }
        case "acc.hat.bucket":
            add(SCNCone(topRadius: 0.37,bottomRadius: 0.53,height: 0.3),0,height+0.05,0,fabric)
            ball(0,height-0.1,0,0.73,0.065,0.66,trim)
            star(0,height+0.05,0.52,size: 0.08,cream)
        case "acc.hat.wizard":
            ball(0,height-0.08,0,0.7,0.055,0.61,fabric)
            add(SCNCone(topRadius: 0.02,bottomRadius: 0.45,height: 0.72),0,height+0.25,0,fabric)
            star(-0.13,height+0.21,0.3,size: 0.1,gold)
            star(0.13,height+0.4,0.17,size: 0.06,gold)
        case "acc.hat.mushroom":
            ball(0,height+0.06,0,0.78,0.32,0.63,fabric)
            ball(0,height-0.08,0,0.76,0.045,0.61,cream)
            for (x,y,z): (Float,Float,Float) in [(-0.35,0.2,0.45),(0.24,0.23,0.42),(0,0.34,0.05)] { ball(x,height+y,z,0.12,0.035,0.08,cream) }
        case "acc.hat.beret":
            ball(-0.13,height+0.03,0,0.65,0.16,0.55,fabric).eulerAngles.z = 0.18
            ball(-0.15,height+0.2,0,0.04,0.075,0.04,trim)
        case "acc.hat.headphones":
            for i in 0...32 {
                let angle = Float(i)*Float.pi/32
                ball(cos(angle)*0.78,height-0.5+sin(angle)*0.65,-0.1,0.045,0.045,0.055,ink)
            }
            for x: Float in [-0.78,0.78] {
                ball(x,height-0.5,0,0.14,0.23,0.23,fabric)
                ball(x,height-0.5,0.17,0.1,0.16,0.1,trim)
            }
        case "acc.hat.flower":
            for x: Float in [-0.45,0,0.45] {
                for i in 0..<5 {
                    let a = Float(i)*2 * .pi/5
                    ball(x+cos(a)*0.11,height+sin(a)*0.11,0.3,0.09,0.09,0.04,cream)
                }
                ball(x,height,0.35,0.065,0.065,0.04,gold)
            }
        case "acc.hat.halo": ring(0,height+0.25,0,0.46,0.035,gold)
        case "acc.hat.antenna":
            for x: Float in [-0.33,0.33] {
                box(x,height+0.12,0,0.035,0.38,0.035,ink)
                ball(x,height+0.32,0,0.13,0.13,0.13,trim)
            }
        case "acc.clothes.sweater", "acc.clothes.hoodie", "acc.clothes.raincoat", "acc.clothes.overalls", "acc.clothes.tuxedo", "acc.clothes.space", "acc.clothes.sailor":
            garment(id == "acc.clothes.tuxedo" ? ink : fabric)
            if id != "acc.clothes.overalls", includeSleeves {
                for side: Float in [-1,1] { ball(side*0.73,-0.43,0.05,0.22,0.28,0.29,fabric) }
            }
            switch id {
            case "acc.clothes.sweater":
                for x: Float in [-0.4,-0.2,0,0.2,0.4] { for j in 0..<4 {
                    let stitch = box(x,-0.35-Float(j)*0.085,0.66-Float(j)*0.04,0.035,0.065,0.02,trim)
                    stitch.eulerAngles.z = j.isMultiple(of: 2) ? 0.35 : -0.35
                }}
            case "acc.clothes.hoodie":
                ball(0,0.15,-0.48,0.72,0.8,0.25,fabric)
                box(0,-0.52,0.63,0.42,0.17,0.04,trim)
                for x: Float in [-0.18,0.18] { box(x,-0.35,0.67,0.025,0.17,0.025,cream) }
            case "acc.clothes.raincoat":
                box(0,-0.48,0.65,0.035,0.4,0.025,trim)
                for y: Float in [-0.32,-0.46,-0.6] { ball(0.09,y,0.66,0.025,0.025,0.025,gold) }
                for x: Float in [-0.32,0.32] { box(x,-0.5,0.61,0.2,0.13,0.045,trim) }
            case "acc.clothes.overalls":
                for x: Float in [-0.32,0.32] {
                    box(x,-0.24,0.65,0.11,0.26,0.035,trim)
                    ball(x,-0.3,0.69,0.04,0.04,0.025,gold)
                }
                box(0,-0.47,0.66,0.26,0.19,0.035,trim)
                star(0,-0.45,0.69,size: 0.055,cream)
            case "acc.clothes.tuxedo":
                box(0,-0.04,0.68,0.23,0.5,0.03,cream)
                for x: Float in [-0.18,0.18] { box(x,0.04,0.69,0.13,0.4,0.025,fabric).eulerAngles.z = x < 0 ? -0.4 : 0.4 }
                for y: Float in [-0.04,-0.16,-0.28] { ball(0,y,0.71,0.018,0.018,0.02,ink) }
            case "acc.clothes.space":
                box(0,-0.44,0.69,0.42,0.26,0.055,cream)
                for x: Float in [-0.12,0,0.12] { ball(x,-0.42,0.74,0.035,0.035,0.025,trim) }
                box(0,-0.51,0.74,0.25,0.025,0.02,ink)
            case "acc.clothes.sailor":
                for y: Float in [-0.33,-0.43,-0.53] { box(0,y,0.665,0.65,0.035,0.03,cream) }
            default: break
            }
        case "acc.neck.scarf":
            ring(0,-0.25,0,0.68,0.07,fabric)
            box(0.35,-0.5,0.67,0.19,0.48,0.06,fabric).eulerAngles.z = -0.1
            for x: Float in [0.28,0.35,0.42] { box(x,-0.76,0.67,0.025,0.09,0.025,trim) }
            box(0.35,-0.62,0.71,0.19,0.06,0.025,cream)
        case "acc.neck.bowtie": bow(y: -0.27,z: 0.72)
        case "acc.neck.bandana":
            ring(0,-0.27,0,0.67,0.04,fabric)
            let triangle = SCNGeometry(sources: [SCNGeometrySource(vertices: [SCNVector3(-0.27,-0.25,0.72),SCNVector3(0.27,-0.25,0.72),SCNVector3(0,-0.55,0.72)])],elements: [SCNGeometryElement(indices: [Int32(0),1,2],primitiveType: .triangles)])
            let m = trim.copy() as! SCNMaterial; m.isDoubleSided = true; add(triangle,0,0,0,m)
            star(0,-0.35,0.73,size: 0.055,cream)
        case "acc.neck.pendant":
            ring(0,-0.27,0,0.67,0.012,gold)
            star(0,-0.35,0.7,size: 0.12,gold)
        case "acc.back.wings", "acc.back.fairy":
            for side: Float in [-1,1] {
                for j in 0..<3 {
                    let n = ball(side*(0.78+Float(j)*0.12),0.22-Float(j)*0.2,-0.22,0.25,0.48-Float(j)*0.08,0.09,id.hasSuffix("fairy") ? trim : cream)
                    n.eulerAngles = SCNVector3(0,0,side * -0.65)
                }
            }
        case "acc.back.cape":
            let cape = add(SCNCone(topRadius: 0.38,bottomRadius: 0.88,height: CGFloat(height)*1.35),0,-0.2,-0.45,trim)
            cape.scale = SCNVector3(1,1,0.2)
            ring(0,-0.26,0,0.65,0.025,gold)
        case "acc.back.backpack":
            box(0,-0.1,-0.65,0.9,0.95,0.4,fabric)
            for x: Float in [-0.65,0.65] { box(x,-0.32,0.25,0.08,0.65,0.07,trim) }
            box(0.76,-0.35,-0.2,0.25,0.35,0.25,trim)
        case "acc.glasses", "acc.face.monocle", "acc.face.sunglasses":
            for x: Float in (id == "acc.face.monocle" ? [0.27] : [-0.27,0.27]) {
                if id == "acc.face.sunglasses" { box(x,0.15,0.72,0.36,0.23,0.06,ink); box(x-0.07,0.19,0.76,0.08,0.025,0.01,cream) }
                else { ring(x,0.15,0.71,0.18,0.018,id == "acc.glasses" ? ink : gold,front: true) }
            }
            if id == "acc.face.monocle" { for j in 0..<6 { ball(0.46,0.02-Float(j)*0.05,0.67,0.015,0.015,0.015,gold) } }
            else { box(0,0.15,0.72,0.18,0.025,0.025,ink) }
        case "acc.feet.boots", "acc.feet.sneakers":
            for x: Float in [-0.46,0.46] {
                ball(x,-height+0.04,0.17,0.3,id.hasSuffix("boots") ? 0.23 : 0.15,0.39,fabric)
                ball(x,-height-0.06,0.2,0.31,0.05,0.4,cream)
                if id.hasSuffix("sneakers") { for y: Float in [0.05,0.11] { box(x,-height+y,0.52,0.17,0.025,0.03,cream) } }
            }
        case "acc.prop.wand":
            box(1.03,-0.18,0.25,0.035,0.95,0.035,gold).eulerAngles.z = -0.2
            star(1.12,0.33,0.26,size: 0.22,gold)
            ball(0.94,-0.22,0.27,0.12,0.13,0.13,fabric)
        case "acc.prop.coffee":
            add(SCNCylinder(radius: 0.19,height: 0.36),0.95,-0.34,0.28,cream)
            ring(1.15,-0.32,0.28,0.12,0.03,fabric,front: true)
            add(SCNCylinder(radius: 0.16,height: 0.018),0.95,-0.15,0.28,ink)
            star(0.95,-0.35,0.48,size: 0.07,trim)
        case "acc.prop.balloon":
            box(1.08,0.15,0,0.012,1.15,0.012,cream)
            ball(1.08,0.94,0,0.3,0.37,0.26,trim)
            ball(1.08,0.58,0,0.045,0.055,0.04,trim)
        case "acc.prop.lantern":
            ring(1,-0.02,0.2,0.13,0.025,gold,front: true)
            box(1,-0.29,0.2,0.3,0.38,0.25,gold)
            box(1,-0.28,0.34,0.22,0.27,0.02,cream)
            star(1,-0.28,0.36,size: 0.08,trim)
        default: break
        }
    }
    private func bow(y: Float, z: Float) {
        for x: Float in [-0.15,0.15] { ball(x,y,z,0.19,0.11,0.075,trim) }
        ball(0,y,z+0.06,0.065,0.065,0.055,cream)
    }
}
