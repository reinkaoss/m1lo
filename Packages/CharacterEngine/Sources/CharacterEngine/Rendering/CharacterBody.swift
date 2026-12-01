import SceneKit

/// Species-specific proportions and face/clothing anchors. Bodies are sculpted meshes, not a shared sphere.
struct CharacterBodyFit {
    var top: Float = 0.72
    var bottom: Float = -0.8
    var faceY: Float = 0
    var faceZ: Float = 0
    var torsoY: Float = 0
    var torsoWidth: Float = 0.86
    var torsoHeight: Float = 0.72
    var torsoDepth: Float = 0.65
}

@MainActor
struct CharacterBody {
    let root: SCNNode
    let base: SCNMaterial
    let light: SCNMaterial
    let accent: SCNMaterial
    let dark: SCNMaterial
    var wearingClothes = false

    @discardableResult func ellipsoid(_ x: Float, _ y: Float, _ z: Float, _ sx: Float, _ sy: Float, _ sz: Float, _ material: SCNMaterial) -> SCNNode {
        let g = SCNSphere(radius: 1); g.segmentCount = 40; g.materials = [material]
        let n = SCNNode(geometry: g); n.position = SCNVector3(x,y,z); n.scale = SCNVector3(sx,sy,sz)
        root.addChildNode(n); return n
    }
    func cone(_ x: Float, _ y: Float, _ z: Float, radius: CGFloat, height: CGFloat, material: SCNMaterial, tilt: Float = 0) {
        let g = SCNCone(topRadius: 0.015,bottomRadius: radius,height: height); g.radialSegmentCount = 40; g.materials = [material]
        let n = SCNNode(geometry: g); n.position = SCNVector3(x,y,z); n.eulerAngles = SCNVector3(0,0,tilt); root.addChildNode(n)
    }
    /// Smooth asymmetric rings give each species its own chest, neck, head and silhouette.
    func sculpt(_ profile: [(Float,Float,Float,Float)], material: SCNMaterial, scallop: Float = 0) {
        let samples = 72, sides = 64
        func curve(_ t: Float) -> (Float,Float,Float,Float) {
            let f = min(t,0.99999)*Float(profile.count-1), i = Int(f), u = f-Float(i)
            var p0 = profile[max(0,i-1)], p3 = profile[min(profile.count-1,i+2)]
            let p1 = profile[i], p2 = profile[min(profile.count-1,i+1)]
            // Reflect endpoint handles across the axis: rounded poles, not pointed cone tips.
            if i == 0, profile[0].1 < 0.2 { p0 = (p2.0,-p2.1,-p2.2,p2.3) }
            if i == profile.count-2, profile.last!.1 < 0.2 { p3 = (p1.0,-p1.1,-p1.2,p1.3) }
            func c(_ a: Float,_ b: Float,_ c: Float,_ d: Float) -> Float {
                0.5*((2*b)+(-a+c)*u+(2*a-5*b+4*c-d)*u*u+(-a+3*b-3*c+d)*u*u*u)
            }
            return (c(p0.0,p1.0,p2.0,p3.0),max(0.002,c(p0.1,p1.1,p2.1,p3.1)),max(0.002,c(p0.2,p1.2,p2.2,p3.2)),c(p0.3,p1.3,p2.3,p3.3))
        }
        var vertices = [SCNVector3](), normals = [SCNVector3](), indices = [Int32]()
        for row in 0...samples {
            let t = Float(row)/Float(samples), p = curve(t), next = curve(min(1,t+0.002)), prev = curve(max(0,t-0.002))
            let dy = max(0.001,next.0-prev.0)
            for col in 0...sides {
                let angle = Float(col)*2 * .pi/Float(sides), x = cos(angle), z = sin(angle)
                let wave = scallop * cos(angle*5) * pow(1-t,8)
                vertices.append(SCNVector3(x*p.1,p.0+wave,z*p.2+p.3))
                let nx = x/p.1, nz = z/p.2
                let ny = -(x*x*(next.1-prev.1)/p.1 + z*z*(next.2-prev.2)/p.2)/dy
                let length = sqrt(nx*nx+ny*ny+nz*nz)
                normals.append(SCNVector3(nx/length,ny/length,nz/length))
            }
        }
        for row in 0..<samples { for col in 0..<sides {
            let i = Int32(row*(sides+1)+col), j = i+Int32(sides+1)
            indices += [i,i+1,j,i+1,j+1,j]
        }}
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices),SCNGeometrySource(normals: normals)],elements: [SCNGeometryElement(indices: indices,primitiveType: .triangles)])
        let m = material.copy() as! SCNMaterial; m.isDoubleSided = true; geometry.materials = [m]
        let n = SCNNode(geometry: geometry); n.name = "sculpted-body"; root.addChildNode(n)
    }

    func build(_ shape: BodyShape) -> CharacterBodyFit {
        var fit = CharacterBodyFit()
        switch shape {
        case .cat:
            fit = .init(top: 0.94,bottom: -0.94,faceY: 0.37,faceZ: 0.01,torsoY: -0.35,torsoWidth: 0.53,torsoHeight: 0.52,torsoDepth: 0.45)
            sculpt([(-0.86,0.12,0.15,0),(-0.7,0.47,0.4,0),(-0.35,0.53,0.45,0),(-0.02,0.37,0.32,0),(0.14,0.55,0.43,0.02),(0.45,0.72,0.56,0.05),(0.78,0.6,0.46,0.03),(0.94,0.08,0.1,0)],material: base)
            for side: Float in [-1,1] {
                cone(side*0.48,0.94,0,radius: 0.24,height: 0.53,material: base,tilt: side * -0.16)
                cone(side*0.48,0.95,0.14,radius: 0.13,height: 0.3,material: accent,tilt: side * -0.16)
                ellipsoid(side*0.3,-0.82,0.25,0.2,0.13,0.32,base)
                ellipsoid(side*0.43,-0.38,0.24,0.14,0.34,0.18,base).name = "arm"
            }
            let tail = ellipsoid(0.65,-0.51,-0.12,0.16,0.45,0.17,base); tail.eulerAngles.z = -0.45
        case .fox:
            fit = .init(top: 0.91,bottom: -0.94,faceY: 0.31,faceZ: -0.02,torsoY: -0.4,torsoWidth: 0.43,torsoHeight: 0.48,torsoDepth: 0.4)
            sculpt([(-0.89,0.1,0.1,0),(-0.7,0.39,0.34,0),(-0.4,0.43,0.39,0),(-0.08,0.25,0.27,0),(0.13,0.48,0.38,0.02),(0.38,0.76,0.46,0.06),(0.68,0.55,0.47,0.03),(0.91,0.08,0.08,0)],material: base)
            for side: Float in [-1,1] {
                cone(side*0.45,0.97,0,radius: 0.24,height: 0.68,material: base,tilt: side * -0.18)
                cone(side*0.45,0.98,0.15,radius: 0.13,height: 0.4,material: dark,tilt: side * -0.18)
                ellipsoid(side*0.22,0.23,0.5,0.27,0.17,0.25,light)
                ellipsoid(side*0.25,-0.82,0.22,0.15,0.14,0.3,dark)
            }
            ellipsoid(0,0.31,0.75,0.085,0.06,0.05,dark)
            if !wearingClothes { ellipsoid(0,-0.31,0.36,0.22,0.35,0.09,light) }
            let tail = ellipsoid(0.74,-0.49,-0.12,0.3,0.64,0.29,base); tail.eulerAngles.z = -0.8
            let tip = ellipsoid(1.04,-0.12,-0.12,0.22,0.28,0.23,light); tip.eulerAngles.z = -0.8
        case .penguin:
            fit = .init(top: 1.03,bottom: -1,faceY: 0.39,faceZ: -0.12,torsoY: -0.22,torsoWidth: 0.63,torsoHeight: 0.73,torsoDepth: 0.52)
            sculpt([(-0.93,0.15,0.2,0),(-0.73,0.52,0.44,0),(-0.25,0.64,0.54,0),(0.25,0.52,0.45,0),(0.65,0.46,0.41,0),(0.92,0.3,0.28,0),(1.03,0.01,0.01,0)],material: base)
            if !wearingClothes { ellipsoid(0,-0.17,0.43,0.46,0.68,0.14,light) }
            for side: Float in [-1,1] {
                let flipper = ellipsoid(side*0.62,-0.15,0,0.13,0.54,0.22,base); flipper.eulerAngles = SCNVector3(0,0,side*0.3)
                ellipsoid(side*0.3,-0.94,0.23,0.23,0.075,0.33,accent)
                ellipsoid(side*0.24,0.53,0.37,0.22,0.3,0.1,light)
            }
            ellipsoid(0,0.34,0.58,0.14,0.075,0.16,accent)
        case .frog:
            fit = .init(top: 0.66,bottom: -0.64,faceY: 0.23,faceZ: -0.07,torsoY: -0.15,torsoWidth: 0.7,torsoHeight: 0.43,torsoDepth: 0.51)
            sculpt([(-0.58,0.1,0.1,0),(-0.4,0.61,0.46,0),(-0.08,0.76,0.56,0),(0.22,0.68,0.49,0),(0.43,0.39,0.3,0),(0.48,0.03,0.03,0)],material: base)
            for side: Float in [-1,1] {
                ellipsoid(side*0.36,0.4,0.29,0.27,0.3,0.25,base)
                ellipsoid(side*0.72,-0.31,-0.02,0.36,0.27,0.38,base)
                ellipsoid(side*0.39,-0.37,0.37,0.12,0.31,0.12,base)
                for i in 0..<3 { ellipsoid(side*(0.36+Float(i)*0.075),-0.61,0.42,0.08,0.055,0.18,accent) }
            }
        case .axolotl:
            fit = .init(top: 0.74,bottom: -0.82,faceY: 0.27,faceZ: -0.08,torsoY: -0.34,torsoWidth: 0.4,torsoHeight: 0.42,torsoDepth: 0.35)
            sculpt([(-0.74,0.08,0.1,0),(-0.55,0.36,0.31,0),(-0.25,0.4,0.35,0),(-0.03,0.31,0.26,0),(0.15,0.65,0.4,0.04),(0.4,0.84,0.48,0.05),(0.65,0.63,0.38,0.03),(0.74,0.05,0.05,0)],material: base)
            for side: Float in [-1,1] {
                for j in 0..<3 {
                    let y = Float(j)*0.25+0.14
                    let gill = ellipsoid(side*0.86,y,0,0.33,0.065,0.075,accent); gill.eulerAngles = SCNVector3(0,0,side*(Float(j)-1)*0.45)
                    for k in 0..<3 { ellipsoid(side*(0.94+Float(k)*0.065),y+0.07,0,0.025,0.1,0.035,accent) }
                }
                ellipsoid(side*0.4,-0.4,0.13,0.17,0.1,0.12,base).name = "arm"
                ellipsoid(side*0.25,-0.72,0.2,0.16,0.08,0.24,base)
            }
            ellipsoid(0.45,-0.65,-0.24,0.55,0.1,0.2,accent).eulerAngles.z = 0.25
        case .dino:
            fit = .init(top: 1.18,bottom: -0.99,faceY: 0.61,faceZ: -0.05,torsoY: -0.38,torsoWidth: 0.55,torsoHeight: 0.57,torsoDepth: 0.45)
            sculpt([(-0.91,0.12,0.13,0),(-0.64,0.5,0.43,0),(-0.3,0.52,0.45,0),(-0.04,0.3,0.3,0),(0.32,0.25,0.26,0),(0.57,0.41,0.4,0.05),(0.9,0.48,0.4,0.05),(1.18,0.05,0.06,0)],material: base)
            ellipsoid(0,0.58,0.49,0.43,0.21,0.35,base)
            for side: Float in [-1,1] {
                ellipsoid(side*0.17,0.71,0.78,0.026,0.02,0.018,dark)
                ellipsoid(side*0.36,-0.86,0.22,0.23,0.13,0.36,base)
                ellipsoid(side*0.39,-0.09,0.16,0.12,0.25,0.13,base).eulerAngles = SCNVector3(0,0,side*0.4)
            }
            ellipsoid(0.7,-0.61,-0.24,0.65,0.19,0.25,base).eulerAngles.z = 0.3
            for j in 0..<5 { cone(-0.2,0.85-Float(j)*0.3,-0.32,radius: 0.14,height: 0.25,material: accent,tilt: -0.4) }
        case .ghost:
            fit = .init(top: 1.0,bottom: -0.85,faceY: 0.17,faceZ: -0.08,torsoY: -0.12,torsoWidth: 0.66,torsoHeight: 0.7,torsoDepth: 0.48)
            sculpt([(-0.76,0.75,0.46,0),(-0.6,0.69,0.46,0),(-0.15,0.59,0.49,0),(0.35,0.55,0.46,0),(0.76,0.4,0.33,0),(1,0.015,0.015,0)],material: base,scallop: 0.08)
            for side: Float in [-1,1] { ellipsoid(side*0.62,-0.03,0,0.25,0.12,0.2,base).eulerAngles = SCNVector3(0,0,side*0.5) }
        case .round:
            fit = .init(top: 0.83,bottom: -0.83,torsoWidth: 0.83,torsoHeight: 0.83,torsoDepth: 0.76)
            sculpt([(-0.83,0.01,0.01,0),(-0.58,0.58,0.53,0),(0,0.83,0.76,0),(0.58,0.58,0.53,0),(0.83,0.01,0.01,0)],material: base)
            fit.faceZ = 0.1
        default:
            sculpt([(-0.66,0.13,0.15,0),(-0.53,0.7,0.52,0),(-0.2,0.86,0.65,0),(0.2,0.76,0.6,0),(0.54,0.5,0.4,0),(0.72,0.02,0.02,0)],material: base)
            for side: Float in [-1,1] { ellipsoid(side*0.43,-0.62,0.15,0.23,0.12,0.3,base) }
        }
        return fit
    }
}

extension CharacterBody {
    /// Cut clothing from the actual species mesh, then convert into the wardrobe's local coordinates.
    /// This keeps a jumper outside a sculpted chest instead of intersecting it as an ellipsoid would.
    static func garmentMesh(body: SCNNode, fit: CharacterBodyFit) -> SCNGeometry? {
        guard let mesh = body.childNode(withName: "sculpted-body", recursively: false)?.geometry,
              let source = mesh.sources(for: .vertex).first, let element = mesh.elements.first else { return nil }
        let original = coordinates(source)
        let sx = fit.torsoWidth/0.86, sy = fit.torsoHeight/0.72, sz = fit.torsoDepth/0.65
        let vertices = original.map { SCNVector3(Float($0.x)*1.045/sx,(Float($0.y)-fit.torsoY)/sy,Float($0.z)*1.045/sz) }
        let normals = mesh.sources(for: .normal).first.map(coordinates)?.map { SCNVector3(Float($0.x)*sx,Float($0.y)*sy,Float($0.z)*sz) }
        let originalIndices: [Int32] = element.data.withUnsafeBytes { bytes in
            (0..<(element.primitiveCount*3)).map { i in
                let offset = i*element.bytesPerIndex
                return element.bytesPerIndex == 2 ? Int32(bytes.loadUnaligned(fromByteOffset: offset,as: UInt16.self)) : bytes.loadUnaligned(fromByteOffset: offset,as: Int32.self)
            }
        }
        var indices = [Int32]()
        let neckline = min(fit.torsoY + fit.torsoHeight*0.6,fit.faceY - 0.28)
        for i in stride(from: 0,to: originalIndices.count,by: 3) {
            let triangle = Array(originalIndices[i..<i+3])
            if triangle.allSatisfy({ Float(original[Int($0)].y) <= neckline }) { indices += triangle }
        }
        var sources = [SCNGeometrySource(vertices: vertices)]
        if let normals { sources.append(SCNGeometrySource(normals: normals)) }
        return SCNGeometry(sources: sources,elements: [SCNGeometryElement(indices: indices,primitiveType: .triangles)])
    }

    static func coordinates(_ source: SCNGeometrySource) -> [SCNVector3] {
        source.data.withUnsafeBytes { bytes in
            (0..<source.vectorCount).map { i in
                func component(_ c: Int) -> Float {
                    let offset = source.dataOffset+i*source.dataStride+c*source.bytesPerComponent
                    return source.bytesPerComponent == 8 ? Float(bytes.loadUnaligned(fromByteOffset: offset,as: Double.self)) : bytes.loadUnaligned(fromByteOffset: offset,as: Float.self)
                }
                return SCNVector3(component(0),component(1),component(2))
            }
        }
    }
}
