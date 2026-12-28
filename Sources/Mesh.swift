import SceneKit
import simd

/// Smooth noise, 0...1, for cloth and other small irregularities.
func wobble(_ p: V2, _ seed: Int) -> Float {
    func h(_ x: Int, _ y: Int) -> Float {
        var n = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263 &+ seed &* 1274126177)
        n = (n ^ (n >> 13)) &* 1103515245
        return Float((n ^ (n >> 16)) & 0xFFFF) / 65535
    }
    func layer(_ q: V2) -> Float {
        let i = Int(floor(q.x)), j = Int(floor(q.y)), f = V2(q.x - floor(q.x), q.y - floor(q.y)), u = f * f * (3 - 2 * f)
        return lerp(lerp(h(i, j), h(i + 1, j), u.x), lerp(h(i, j + 1), h(i + 1, j + 1), u.x), u.y)
    }
    return layer(p) * 0.65 + layer(p * 2.3 + 11) * 0.35
}

/// Coloured triangles, flat or smooth shaded, built entirely in code.
struct Mesh {
    var p: [V3] = [], n: [V3] = [], c: [SIMD4<Float>] = [], uv: [V2] = []

    static func rgb(_ hex: Int, _ k: Float = 1) -> V3 {
        func f(_ s: Int) -> Float { pow(Float((hex >> s) & 255) / 255, 2.2) * k }   // sRGB -> linear
        return V3(f(16), f(8), f(0))
    }

    /// Flat triangle. `from` is a point behind the face, used to orient it outwards.
    mutating func tri(_ a: V3, _ b: V3, _ d: V3, _ col: V3, from: V3, alpha: Float = 1) {
        var nn = cross(b - a, d - a)
        if length_squared(nn) < 1e-12 { return }
        nn = normalize(nn)
        let flip = dot(nn, (a + b + d) / 3 - from) < 0
        if flip { nn = -nn }
        p += flip ? [a, d, b] : [a, b, d]
        n += [nn, nn, nn]
        let q = SIMD4(col, alpha)
        c += [q, q, q]
    }
    mutating func quad(_ a: V3, _ b: V3, _ d: V3, _ e: V3, _ col: V3, from: V3) {
        tri(a, b, d, col, from: from); tri(a, d, e, col, from: from)
    }
    /// A closed tube of any shape: `f` gives position and colour for v = 0...1 along it and an angle around it. Smooth normals.
    mutating func sheet(rows: Int, cols: Int, _ f: (Float, Float) -> (V3, V3)) {
        var g: [(V3, V3)] = [], n: [V3] = []
        for i in 0...rows { for j in 0..<cols { g.append(f(Float(i) / Float(rows), Float(j) / Float(cols) * 2 * .pi)) } }
        func at(_ i: Int, _ j: Int) -> V3 { g[min(max(i, 0), rows) * cols + (j + cols) % cols].0 }
        for i in 0...rows {
            let mid = (0..<cols).reduce(V3()) { $0 + at(i, $1) } / Float(cols)
            for j in 0..<cols {
                let c = cross(at(i, j + 1) - at(i, j - 1), at(i + 1, j) - at(i - 1, j)), k = c / max(length(c), 1e-9)
                n.append(dot(k, at(i, j) - mid) < 0 ? -k : k)
            }
        }
        for i in 0..<rows { for j in 0..<cols {
            let a = i * cols + j, b = i * cols + (j + 1) % cols, c = a + cols, d = b + cols
            soft(g[a].0, g[b].0, g[d].0, n[a], n[b], n[d], g[a].1, g[b].1, g[d].1)
            soft(g[a].0, g[d].0, g[c].0, n[a], n[d], n[c], g[a].1, g[d].1, g[c].1)
        } }
    }
    /// Down clothing: rows of stuffed baffles between stitched seams, lumpy, with small gathers along each seam.
    /// `f` gives the unstuffed position, the outward direction and the colour.
    mutating func quilt(rows: Int, cols: Int, baffles: Float, puff: Float, seed: Float, _ f: (Float, Float) -> (V3, V3, V3)) {
        sheet(rows: rows, cols: cols) { v, a in
            let (p, d, c) = f(v, a), around = V2(cos(a) * 1.7 + seed, sin(a) * 1.7), k = Int(seed)
            let sag: Float = 0.10 * sin(a * 3 + seed * 2) + 0.12 * (wobble(around * 1.3, k) - 0.5)
            let t: Float = v * baffles + sag, h: Float = pow(abs(sin(t * .pi)), 0.55), row = floor(t)
            let lumps: Float = wobble(around * 2.1 + V2(row * 7.3, t * 0.8), k + 20) - 0.5
            let wave: Float = a * Float(cols / 6) + row * 2.1 + 5 * wobble(around * 2, k + 40)
            let gathers: Float = sin(wave) * (1 - h) * 0.16
            let lift = puff * (h * (1 + lumps * 1.1) + gathers)
            return (p + d * lift, c * (0.55 + 0.45 * smooth(0.0, 0.45, h)))
        }
    }

    /// Smooth triangle with a normal per corner; winding follows the normals.
    mutating func soft(_ a: V3, _ b: V3, _ d: V3, _ na: V3, _ nb: V3, _ nd: V3, _ ca: V3, _ cb: V3, _ cd: V3) {
        let g = cross(b - a, d - a)
        if length_squared(g) < 1e-14 { return }
        if dot(g, na + nb + nd) >= 0 {
            p += [a, b, d]; n += [na, nb, nd]; c += [SIMD4(ca, 1), SIMD4(cb, 1), SIMD4(cd, 1)]
        } else {
            p += [a, d, b]; n += [na, nd, nb]; c += [SIMD4(ca, 1), SIMD4(cd, 1), SIMD4(cb, 1)]
        }
    }
    mutating func cone(_ base: V3, _ r: Float, _ h: Float, _ sides: Int, _ col: V3, spin: Float = 0) {
        for i in 0..<sides {
            let a = spin + Float(i) / Float(sides) * 2 * .pi, b = a + 2 * .pi / Float(sides)
            tri(base + V3(cos(a) * r, 0, sin(a) * r), base + V3(cos(b) * r, 0, sin(b) * r), base + V3(0, h, 0),
                col * (0.88 + 0.24 * Float(i % 2)), from: base)
        }
    }

    struct Ring { var c: V3, rx: Float, ry: Float }
    /// Smooth body through elliptical rings: limbs, torso, harness, pod, balloon.
    mutating func loft(_ rings: [Ring], sides: Int = 14, color: (Int, Float) -> V3) {
        let m = rings.count
        var pos = [[V3]](), nor = [[V3]]()
        for i in 0..<m {
            let t = normalize(rings[min(i + 1, m - 1)].c - rings[max(i - 1, 0)].c)
            let x = abs(t.x) > 0.95 ? V3(0, 0, 1) : normalize(V3(1, 0, 0) - t * t.x)
            let y = cross(t, x), r = rings[i]
            // Slope of the outline tilts the normals towards the ends.
            let a = rings[max(i - 1, 0)], b = rings[min(i + 1, m - 1)]
            let sl = (b.rx + b.ry - a.rx - a.ry) / 2 / max(distance(a.c, b.c), 1e-4)
            var pr = [V3](), nr = [V3]()
            for k in 0...sides {
                let an = Float(k) / Float(sides) * 2 * .pi
                let u = x * cos(an), v = y * sin(an)
                pr.append(r.c + u * r.rx + v * r.ry)
                nr.append(normalize(normalize(u * max(r.ry, 1e-3) + v * max(r.rx, 1e-3)) - t * clamp(sl, -3, 3)))
            }
            pos.append(pr); nor.append(nr)
        }
        for i in 0..<(m - 1) {
            for k in 0..<sides {
                let f = Float(k) / Float(sides), c0 = color(i, f), c1 = c0
                soft(pos[i][k], pos[i][k + 1], pos[i + 1][k + 1], nor[i][k], nor[i][k + 1], nor[i + 1][k + 1], c0, c0, c1)
                soft(pos[i][k], pos[i + 1][k + 1], pos[i + 1][k], nor[i][k], nor[i + 1][k + 1], nor[i + 1][k], c0, c1, c1)
            }
        }
        for (i, j) in [(0, 1), (m - 1, m - 2)] {
            let out = normalize(rings[i].c - rings[j].c)
            for k in 0..<sides { soft(rings[i].c, pos[i][k], pos[i][k + 1], out, out, out, color(i, 0), color(i, 0), color(i, 0)) }
        }
    }
    mutating func tube(_ a: V3, _ b: V3, _ r: Float, _ col: V3, sides: Int = 8) {
        loft([Ring(c: a, rx: r, ry: r), Ring(c: b, rx: r, ry: r)], sides: sides) { _, _ in col }
    }

    private static let ico: [[(V3, V3, V3)]] = {
        let g: Float = 1.618034
        let v = [V3(-1, g, 0), V3(1, g, 0), V3(-1, -g, 0), V3(1, -g, 0), V3(0, -1, g), V3(0, 1, g), V3(0, -1, -g), V3(0, 1, -g),
                 V3(g, 0, -1), V3(g, 0, 1), V3(-g, 0, -1), V3(-g, 0, 1)].map(normalize)
        let f = [(0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11), (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
                 (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9), (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1)]
        var levels = [f.map { (v[$0.0], v[$0.1], v[$0.2]) }]
        for _ in 0..<4 {
            levels.append(levels.last!.flatMap { t -> [(V3, V3, V3)] in
                let a = normalize(t.0 + t.1), b = normalize(t.1 + t.2), c = normalize(t.2 + t.0)
                return [(t.0, a, c), (t.1, b, a), (t.2, c, b), (a, b, c)]
            })
        }
        return levels
    }()
    /// Ellipsoid; `bump` displaces it by direction, `color` paints it by direction.
    mutating func blob(_ at: V3, _ r: V3, detail: Int, smooth: Bool = true, bump: (V3) -> Float = { _ in 1 }, color: (V3) -> V3) {
        for t in Mesh.ico[detail] {
            let a = at + t.0 * r * bump(t.0), b = at + t.1 * r * bump(t.1), d = at + t.2 * r * bump(t.2)
            if smooth {
                soft(a, b, d, normalize(t.0 / r), normalize(t.1 / r), normalize(t.2 / r), color(t.0), color(t.1), color(t.2))
            } else { tri(a, b, d, color(normalize(t.0 + t.1 + t.2)), from: at) }
        }
    }
    /// Piece of an ellipsoid facing -z: visors and stripes with clean edges.
    mutating func patch(_ at: V3, _ r: V3, az: ClosedRange<Float>, el: ClosedRange<Float>, _ col: V3) {
        func d(_ i: Int, _ j: Int) -> V3 {
            let a = az.lowerBound + (az.upperBound - az.lowerBound) * Float(i) / 16, e = el.lowerBound + (el.upperBound - el.lowerBound) * Float(j) / 12
            return V3(sin(a) * cos(e), sin(e), -cos(a) * cos(e))
        }
        for i in 0..<16 {
            for j in 0..<12 {
                let q = [d(i, j), d(i + 1, j), d(i + 1, j + 1), d(i, j + 1)], n = q.map { normalize($0 / r) }, p = q.map { at + $0 * r }
                soft(p[0], p[1], p[2], n[0], n[1], n[2], col, col, col); soft(p[0], p[2], p[3], n[0], n[2], n[3], col, col, col)
            }
        }
    }
    mutating func box(_ at: V3, _ s: V3, _ col: V3) {
        let h = s / 2
        for ax in 0..<3 {
            for sg: Float in [-1, 1] {
                func P(_ u: Float, _ v: Float) -> V3 {
                    var q = V3(); q[ax] = sg * h[ax]; q[(ax + 1) % 3] = u * h[(ax + 1) % 3]; q[(ax + 2) % 3] = v * h[(ax + 2) % 3]
                    return at + q
                }
                quad(P(-1, -1), P(1, -1), P(1, 1), P(-1, 1), col, from: at)
            }
        }
    }
    /// Copies another mesh in, turned and scaled.
    mutating func add(_ m: Mesh, at: V3, yaw: Float = 0, scale: Float = 1, tint: V3 = V3(1, 1, 1)) {
        let cy = cos(yaw), sy = sin(yaw)
        func rot(_ v: V3) -> V3 { V3(v.x * cy + v.z * sy, v.y, v.z * cy - v.x * sy) }
        p += m.p.map { rot($0) * scale + at }
        n += m.n.map(rot)
        c += m.c.map { $0 * SIMD4(tint, 1) }
    }

    func geometry(_ mat: SCNMaterial) -> SCNGeometry {
        func src<T>(_ a: [T], _ s: SCNGeometrySource.Semantic, _ comps: Int) -> SCNGeometrySource {
            SCNGeometrySource(data: a.withUnsafeBytes { Data($0) }, semantic: s, vectorCount: a.count, usesFloatComponents: true,
                              componentsPerVector: comps, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<T>.stride)
        }
        var s = [src(p, .vertex, 3), src(n, .normal, 3), src(c, .color, 4)]
        if uv.count == p.count { s.append(src(uv, .texcoord, 2)) }
        else { s.append(src(p.map { V2($0.x, $0.z) }, .texcoord, 2)) }   // custom textures need some coordinates
        let g = SCNGeometry(sources: s, elements: [SCNGeometryElement(indices: Array(0..<UInt32(p.count)), primitiveType: .triangles)])
        g.materials = [mat]
        return g
    }
    func node(_ mat: SCNMaterial, shadow: Bool = true) -> SCNNode {
        let nd = SCNNode(geometry: geometry(mat))
        nd.castsShadow = shadow
        return nd
    }
}

/// Splits big scenery into tiles, so tiles out of view cost nothing.
struct Tiles {
    private var m: [Int: Mesh] = [:]
    var size: Float = 600
    subscript(_ q: V3) -> Mesh {
        get { m[key(q)] ?? Mesh() }
        _modify { yield &m[key(q), default: Mesh()] }
    }
    private func key(_ q: V3) -> Int { Int(floor(q.x / size) + 50) * 100 + Int(floor(q.z / size) + 50) }
    /// Each tile stands at its own centre: the renderer measures the distance for its level of detail from there.
    private func centre(_ m: Mesh) -> V3 { let lo = m.p.reduce(m.p[0]) { simd_min($0, $1) }, hi = m.p.reduce(m.p[0]) { simd_max($0, $1) }; return (lo + hi) / 2 }
    private func moved(_ m: Mesh, _ c: V3) -> Mesh { var q = m; for i in q.p.indices { q.p[i] -= c }; return q }
    /// Switches to a simpler copy of each tile beyond `distance`. Both must use the same tile size.
    func attach(to root: SCNNode, _ mat: SCNMaterial, far: Tiles, beyond distance: Float) {
        for (k, v) in m where !v.p.isEmpty {
            let at = centre(v), nd = moved(v, at).node(mat, shadow: false)
            nd.simdPosition = at
            if let f = far.m[k], !f.p.isEmpty {
                let s = moved(f, at)
                nd.geometry!.levelsOfDetail = [SCNLevelOfDetail(geometry: s.geometry(mat), worldSpaceDistance: CGFloat(distance))]
                let c = s.node(shadowOnly)
                c.simdPosition = at
                c.categoryBitMask = shadowCategory
                root.addChildNode(c)
            }
            root.addChildNode(nd)
        }
    }
}

/// Nodes in this category are seen by the sun but not by the camera: cheap stand-ins that only cast shadows.
let shadowCategory = 1 << 4
let shadowOnly: SCNMaterial = {
    let m = SCNMaterial()
    m.lightingModel = .constant
    m.isDoubleSided = true
    return m
}()

/// Physically based by default. `gloss` smooths the surface; `grain` is the size in metres of its texture, 0 for none.
func material(_ color: NSColor = .white, unlit: Bool = false, gloss: CGFloat = 0, metal: Double = 0, grain: Float = 0, relief: Float = 1) -> SCNMaterial {
    let m = SCNMaterial()
    m.lightingModel = unlit ? .constant : .physicallyBased
    m.diffuse.contents = color
    if !unlit { m.roughness.contents = NSNumber(value: Double(0.95 - gloss * 0.75)); m.metalness.contents = NSNumber(value: metal) }
    m.isDoubleSided = true
    if grain > 0 {
        m.shaderModifiers = [.surface: Look.grain]
        m.setValue(Look.prop(Look.noise), forKey: "noiseT")
        m.setValue(Look.prop(Look.slopes), forKey: "slopeT")
        m.setValue(NSNumber(value: grain), forKey: "grain")
        m.setValue(NSNumber(value: relief), forKey: "relief")
    }
    return m
}
func hexColor(_ h: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
