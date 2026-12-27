import SceneKit
import simd

/// Everything in one valley that is not the player.
final class Scenery {
    let root = SCNNode()
    private var flags: [(node: SCNNode, mat: SCNMaterial, gap: Int)] = []
    private let water = material()
    let ground: Ground
    let grass: (node: SCNNode, mat: SCNMaterial)
    private(set) var map: CGImage!
    let world: World

    private var spirals: [SCNNode] = [], spiralMats: [SCNMaterial] = []
    private var birds: [(node: SCNNode, l: SCNNode, r: SCNNode, t: Thermal, ph: Float, y: Float)] = []
    private var socks: [SCNNode] = []
    private var cabins: [(node: SCNNode, off: Float)] = []
    var riders: [(node: SCNNode, off: Float, line: [V3], side: V3, time: Float)] = []
    var forests: [SCNMaterial] = []
    private var cable: [V3] = [], cableSide = V3()
    private var boats: [(node: SCNNode, r: Float, ph: Float)] = []
    private var others: [(g: GliderNode, t: Thermal, y: Float, ph: Float)] = []
    private var rng: RNG

    static let props = material(gloss: 0.15, grain: 3.5)

    /// Simplified version of the shader's palette for the minimap.
    private func mapColor(_ q: V3, _ ny: Float, _ data: V3) -> V3 {
        if q.y < 0 { return Mesh.rgb(0x3FA7B5) }
        if data.y > 0.5 { return Mesh.rgb(q.y > 430 ? 0xF0F6FF : 0xA9D6E8) }
        if data.z > 0.5 { return Mesh.rgb(0x8FBA55) }
        if q.y > 365, ny > 0.55 { return Mesh.rgb(0xF2F6FF) }
        if ny < 0.68 { return Mesh.rgb(0x77737A) }
        if q.y > 230 { return Mesh.rgb(0xA19C94) }
        return data.x > 0.47 ? Mesh.rgb(0x4F6E3E) : Mesh.rgb(0x8B9850)
    }

    init(_ w: World) {
        world = w
        rng = RNG(w.seed ^ 77)
        ground = Ground(w)
        grass = Look.grassNode(w)
        root.addChildNode(ground.root)
        let n = world.cells / 2
        if let m = w.real { map = m.thumbnail("photo.jpg", 1400) } else {
        var px = [UInt8](repeating: 255, count: n * n * 4)
        for j in 0..<n {
            for i in 0..<n {
                let p = V2(Float(i), Float(j)) * world.cell * 2 - world.half, h = w.height(p.x, p.y), nn = w.normal(p.x, p.y)
                var m = mapColor(V3(p.x, h, p.y), nn.y, V3(w.forest(p), w.ice(p), distance(p, V2(w.lz.x, w.lz.z)) < 150 ? 1 : 0))
                m *= clamp(1 + nn.x * 0.7, 0.4, 1.3)
                for k in 0..<3 { px[(j * n + i) * 4 + k] = UInt8(clamp(pow(m[k], 1 / 2.2) * 255, 0, 255)) }
            }
        }
        map = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)

        }
        if w.real == nil || w.real!.info.lake { buildWater() }
        plants()
        if let m = w.real { town(m); lifts(m); woods(m) } else { village(); stream(); gondola() }
        buildLandingZone()
        launchSite()
        ground.finish()
        grass.mat.setValue(Look.prop(ground.dataTex), forKey: "dataT")
        grass.mat.setValue(Look.prop(ground.heightTex), forKey: "heightT")
        grass.mat.setValue(NSValue(scnVector3: SCNVector3(w.lz)), forKey: "target")
        root.addChildNode(grass.node)
        for th in w.thermals { thermal(th) }
        if w.real != nil {
            // Fair-weather cumulus over the whole massif, thinner towards the horizon
            for _ in 0..<26 { cloud(V3(rng.f(-8500, 8500), w.cloudBase + rng.f(60, 420), rng.f(-8500, 8500)), rng.f(190, 420)) }
        } else {
            for _ in 0..<14 { cloud(V3(rng.f(-2300, 2300), rng.f(1250, 1500), rng.f(-2300, 2300)), rng.f(150, 290)) }
        }
        for (i, g) in w.gaps.enumerated() { gap(g, i) }

        // Other pilots share the sky
        let looks: [([Int], Int, Int)] = [(GliderNode.Style.spectra, 0x2E8FD0, 0x1D2027), ([0xF4C430, 0xE8541F, 0x2A2F45], 0x333A4D, 0xF25F5C), ([0xEDEEF1, 0x2BB673, 0x1F3D34], 0xC23B3B, 0xFFFFFF)]
        for (i, l) in looks.enumerated() where i + 1 < w.thermals.count {
            var s = GliderNode.Style()
            s.colors = l.0; s.suit = l.1; s.helmet = l.2; s.pod = i == 1
            let g = GliderNode(s, detailed: false)
            root.addChildNode(g.root)
            let low = w.height(w.thermals[i + 1].c.x, w.thermals[i + 1].c.y)
            others.append((g, w.thermals[i + 1], w.real == nil ? rng.f(520, 850) : rng.f(low + 250, max(low + 400, w.launch.y)), rng.f(0, 6)))
        }
    }

    // MARK: Water
    private func buildWater() {
        let plane = SCNPlane(width: CGFloat(world.half * 4), height: CGFloat(world.half * 4))
        water.shaderModifiers = [.surface: Look.water(world), .fragment: world.real == nil ? Look.sunHaze : Look.longHaze]
        water.setValue(Look.prop(Look.noise), forKey: "noiseT")
        water.setValue(Look.prop(Look.slopes), forKey: "slopeT")
        water.setValue(Look.prop(ground.heightTex), forKey: "heightT")
        Look.follow(water)
        plane.materials = [water]
        let wn = SCNNode(geometry: plane)
        wn.eulerAngles.x = -.pi / 2
        wn.castsShadow = false
        root.addChildNode(wn)

        var b = Mesh()
        b.loft([.init(c: V3(0, 0.3, -5), rx: 0.1, ry: 0.4), .init(c: V3(0, 0.2, -2.5), rx: 1.2, ry: 0.8), .init(c: V3(0, 0.2, 1.5), rx: 1.5, ry: 0.9), .init(c: V3(0, 0.3, 4), rx: 1.1, ry: 0.7)], sides: 12) { i, f in
            f > 0.5 ? Mesh.rgb(0xFFFFFF) : Mesh.rgb(0x9A6A3C)
        }
        b.tube(V3(0, 0.5, -0.8), V3(0, 11, -0.8), 0.1, Mesh.rgb(0xDDDDDD), sides: 6)
        b.tri(V3(0, 1.8, -0.6), V3(0, 1.8, 3.8), V3(0, 10.8, -0.7), Mesh.rgb(0xFFFFFF), from: V3(-9, 3, 0))
        b.tri(V3(0, 1.4, -4.6), V3(0.5, 1.5, -1), V3(0, 9.5, -0.9), Mesh.rgb(0xF25F5C), from: V3(-9, 3, 0))
        for k in 0..<3 {
            let r = 50 + Float(k) * 38
            // Only sail where the whole circle is water.
            guard (0..<24).allSatisfy({ let a = Float($0) / 24 * 2 * .pi; return world.height(world.lake.x + cos(a) * r, world.lake.y + sin(a) * r) < -2 }) else { break }
            let nd = b.node(Scenery.props)
            root.addChildNode(nd)
            boats.append((nd, r, Float(k) * 2.2))
        }
    }

    // MARK: Plants and rocks
    private func plants() {
        var t = Tiles(), far = Tiles()
        t.size = 200; far.size = 200
        let trunk = Mesh.rgb(0x6A4A32)
        var rocks = [Mesh](), farRocks = [Mesh]()
        for _ in 0..<5 {
            var m = Mesh()
            let a = rng.f(0, 9)
            m.blob(V3(), V3(1, 0.7, 0.9), detail: 2, smooth: false, bump: { 1 + 0.10 * sin($0.x * 13 + $0.y * 11 + a) + 0.28 * sin($0.x * 4 + a) * cos($0.z * 5 + a * 2) + 0.12 * sin($0.y * 9 + a) }) { Mesh.rgb(0x8D8A8C, 0.8 + 0.3 * max(0, $0.y)) }
            rocks.append(m)
            var f = Mesh()
            f.blob(V3(), V3(1, 0.7, 0.9), detail: 0, smooth: false) { Mesh.rgb(0x8D8A8C, 0.8 + 0.3 * max(0, $0.y)) }
            farRocks.append(f)
        }
        func leafy(_ hex: Int) -> Mesh {
            var m = Mesh()
            m.tube(V3(0, -0.1, 0), V3(0, 0.45, 0), 0.03, trunk, sides: 6)
            let c = Mesh.rgb(hex), a = rng.f(0, 9)
            for _ in 0..<8 {
                let g = rng.f(0, 6.28), d = rng.f(0, 0.2), r = rng.f(0.13, 0.23), at = V3(cos(g) * d, rng.f(0.42, 0.8), sin(g) * d)
                m.blob(at, V3(r, r * 0.85, r) * 0.86, detail: 1, bump: { 1 + 0.16 * sin($0.x * 9 + a) * cos($0.y * 8 + $0.z * 7) }) { c * (0.28 + 0.3 * ($0.y * 0.5 + 0.5)) }
                // Leaf sprays around each bough
                for _ in 0..<60 {
                    let dir = normalize(V3(rng.f(-1, 1), rng.f(-0.7, 1), rng.f(-1, 1))), q = at + dir * V3(r, r * 0.85, r) * rng.f(0.8, 1.12)
                    let u = normalize(cross(dir, V3(rng.f(-1, 1), rng.f(-1, 1), rng.f(-1, 1)))) * rng.f(0.025, 0.05), v = normalize(cross(dir, u) + dir * rng.f(-0.6, 0.6)) * rng.f(0.03, 0.055)
                    let col = c * (0.55 + 0.65 * (dir.y * 0.5 + 0.5) * (0.6 + at.y * 0.6)) * rng.f(0.75, 1.25), n = normalize(dir + V3(0, 0.4, 0))
                    m.soft(q - u, q + v, q + u, n, n, n, col, col * 1.1, col)
                    m.soft(q - u, q + u, q - v, n, n, n, col, col, col * 0.8)
                }
            }
            return m
        }
        /// Spruce or larch, one unit tall: whorls of drooping branches, dark inside and lighter at the tips.
        func conifer(_ hex: Int, _ sparse: Float) -> Mesh {
            var m = Mesh()
            let c = Mesh.rgb(hex)
            m.loft([.init(c: V3(0, -0.06, 0), rx: 0.022, ry: 0.022), .init(c: V3(0, 0.95, 0), rx: 0.004, ry: 0.004)], sides: 6) { _, _ in trunk }
            for k in 0..<11 {
                let f = Float(k) / 11, y = 0.1 + f * 0.84, r = (0.235 - 0.205 * pow(f, 0.85)) * rng.f(0.88, 1.12), arms = max(5, 11 - k / 2), spin = rng.f(0, 6.28)
                for i in 0..<arms {
                    let a = spin + Float(i) / Float(arms) * 6.283 + rng.f(-0.12, 0.12), rr = r * rng.f(0.75, 1.15), half = 3.1 / Float(arms) * sparse
                    let top = V3(0, y + 0.085 * (1 - f * 0.5), 0), tip = V3(cos(a) * rr, y - rr * 0.38, sin(a) * rr)
                    func notch(_ s: Float) -> V3 { V3(cos(a + half * s) * rr * 0.52, y - rr * 0.02, sin(a + half * s) * rr * 0.52) }
                    let l = notch(-1), q = notch(1), nr = normalize(V3(cos(a), 0.9, sin(a)))
                    func nn(_ s: Float) -> V3 { normalize(V3(cos(a + s), 0.7, sin(a + s))) }
                    let dark = c * (0.35 + 0.25 * f), lite = c * (1.05 + 0.45 * f) * rng.f(0.85, 1.15)
                    m.soft(top, l, tip, V3(0, 1, 0), nn(-0.6), nr, dark, dark * 1.3, lite)
                    m.soft(top, tip, q, V3(0, 1, 0), nr, nn(0.6), dark, lite, dark * 1.3)
                }
            }
            return m
        }
        // The same trees with few triangles, for the distance (and its shadows)
        func farLeafy(_ hex: Int) -> Mesh {
            var m = Mesh()
            m.blob(V3(0, 0.6, 0), V3(0.36, 0.36, 0.36), detail: 0) { Mesh.rgb(hex) * (0.6 + 0.4 * $0.y) }
            return m
        }
        func farConifer(_ hex: Int) -> Mesh {
            var m = Mesh()
            for k in 0..<3 { let f = Float(k) / 3; m.cone(V3(0, 0.06 + f * 0.62, 0), 0.215 * (1 - f * 0.75), 0.46 - f * 0.12, 5, Mesh.rgb(hex) * (0.6 + 0.45 * f), spin: Float(k)) }
            return m
        }
        let leafHex = [0x5E8E3C, 0x6E9E42, 0x4C7C3A, 0x86A84A, 0xC98F35], spruceHex = [0x2F6238, 0x38703C, 0x295639, 0x446F3A], larchHex = [0xC29A38, 0x9BA545]
        let farLeaves = leafHex.map(farLeafy), farSpruce = spruceHex.map(farConifer), farLarch = larchHex.map(farConifer)
        var trees = Tiles(), farTrees = Tiles()
        trees.size = 200; farTrees.size = 200
        let leaves = leafHex.map(leafy)
        let spruce = spruceHex.map { conifer($0, 1) }, larch = larchHex.map { conifer($0, 0.75) }
        for tr in world.trees {
            let yaw = rng.f(0, 6), near: Mesh, far: Mesh, scale: Float
            if tr.pos.y < 60, rng.f(0, 1) < 0.22 {
                let k = Int(rng.f(0, 4.12))
                near = leaves[k]; far = farLeaves[k]; scale = tr.h * 0.95
            } else if tr.pos.y > 90, rng.f(0, 1) < 0.35 {
                let k = Int(rng.f(0, 1.99))
                near = larch[k]; far = farLarch[k]; scale = tr.h * 1.05
            } else {
                let k = Int(rng.f(0, 3.99))
                near = spruce[k]; far = farSpruce[k]; scale = tr.h * 1.05
            }
            trees[tr.pos].add(near, at: tr.pos, yaw: yaw, scale: scale)
            farTrees[tr.pos].add(far, at: tr.pos, yaw: yaw, scale: scale)
        }
        trees.attach(to: root, material(grain: 2.2), far: farTrees, beyond: 280)
        if world.real != nil { return }
        // Boulders on the slopes, bushes and flowers in the meadows
        for _ in 0..<4200 {
            let p = V2(rng.f(-2000, 2000), rng.f(-2000, 2000)), h = world.height(p.x, p.y), ny = world.normal(p.x, p.y).y
            if h < 1 || distance(p, V2(world.lz.x, world.lz.z)) < 170 { continue }
            let q = V3(p.x, h, p.y)
            if world.nearGap(p), rng.f(0, 1) < 0.8 { continue }
            if world.ice(p) > 0.1, rng.f(0, 1) < 0.7 { continue }
            if h > 150 || ny < 0.85 || rng.f(0, 1) < 0.45 {
                let k = Int(rng.f(0, 4.99)), yaw = rng.f(0, 6), size = pow(rng.f(0.8, 2.35), 2)
                t[q].add(rocks[k], at: q, yaw: yaw, scale: size)
                far[q].add(farRocks[k], at: q, yaw: yaw, scale: size)
            } else if rng.f(0, 1) < 0.7 {
                t[q].blob(q, V3(rng.f(1.5, 3), rng.f(1, 2), rng.f(1.5, 3)), detail: 2, bump: { 1 + 0.16 * sin($0.x * 8) * cos($0.z * 9 + $0.y * 5) }) { [c = rng.f(0, 1) < 0.3 ? 0xB8447C : 0x5B7A3C] in Mesh.rgb(c, 0.75 + 0.3 * max(0, $0.y)) }
            }
        }
        for _ in 0..<900 {
            let a = rng.f(0, 6.283), d = rng.f(46, 170), x = world.lz.x + cos(a) * d, z = world.lz.z + sin(a) * d
            let q = V3(x, world.height(x, z), z)
            if q.y < 2 { continue }
            t[q].blob(q + V3(0, 0.2, 0), V3(0.2, 0.16, 0.2), detail: 0, smooth: false) { [c = Mesh.rgb([0xFFFFFF, 0xFFD84A, 0xF07AA8, 0x9A7BFF].randomElement(using: &rng)!)] _ in c }
        }
        t.attach(to: root, material(grain: 2.2), far: far, beyond: 330)
    }

    // MARK: Village
    private func chalet(_ wood: Int, _ roof: Int) -> Mesh {
        var m = Mesh()
        let stone = Mesh.rgb(0xCFC8BA), timber = Mesh.rgb(wood), tile = Mesh.rgb(roof), glass = Mesh.rgb(0x33506B), white = Mesh.rgb(0xF7F3EA), beam = Mesh.rgb(0x5A3B26)
        m.box(V3(0, -0.5, 0), V3(12, 7, 8.6), stone)
        m.box(V3(0, 4.6, 0), V3(12.4, 3.4, 9), timber)
        for y: Float in [3.6, 4.3, 5.0, 5.7] { m.box(V3(0, y, 0), V3(12.52, 0.12, 9.12), timber * 0.72) }      // plank shadows
        for s: Float in [-1, 1] {
            m.tri(V3(6.2 * s, 6.3, -4.5), V3(6.2 * s, 6.3, 4.5), V3(6.2 * s, 9.6, 0), timber * 0.9, from: V3(0, 7, 0))
            // Thick roof slab with an overhang
            let a = V3(-7.6, 5.4, 6.1 * s), b = V3(7.6, 5.4, 6.1 * s), c = V3(7.6, 9.9, 0), d = V3(-7.6, 9.9, 0), th = V3(0, 0.45, 0), mid = V3(0, 7.2, 0)
            m.quad(a + th, b + th, c + th, d + th, tile, from: V3(0, 0, 0))
            m.quad(a, b, c, d, tile * 0.5, from: V3(0, 20, 0))
            m.quad(a, b, b + th, a + th, beam, from: mid)
            m.quad(b, c, c + th, b + th, beam, from: mid); m.quad(a, d, d + th, a + th, beam, from: mid)
            for x: Float in [-3.8, 0, 3.8] {
                m.box(V3(x, 4.7, 4.52 * s), V3(1.7, 1.6, 0.14), white); m.box(V3(x, 4.7, 4.58 * s), V3(1.35, 1.25, 0.14), glass)
                for q: Float in [-1, 1] { m.box(V3(x + q * 1.25, 4.7, 4.55 * s), V3(0.65, 1.6, 0.12), Mesh.rgb(0x3F7A4E)) }  // shutters
                if x != 0 { m.box(V3(x, 1.4, 4.34 * s), V3(1.4, 1.3, 0.14), glass) }
            }
        }
        m.box(V3(0, 1.1, 4.36), V3(1.5, 2.6, 0.16), beam)
        m.box(V3(0, 2.95, 5.4), V3(11, 0.22, 1.9), beam)                                       // balcony
        m.box(V3(0, 4.0, 6.3), V3(11, 0.14, 0.12), beam)
        for k in 0...10 { m.box(V3(-5.4 + Float(k) * 1.08, 3.5, 6.3), V3(0.12, 1.0, 0.1), beam) }
        for k in 0..<3 { m.box(V3(-3.8 + Float(k) * 3.8, 3.75, 6.42), V3(1.9, 0.35, 0.35), Mesh.rgb(0xE5484D)) }                // geraniums
        m.box(V3(3.2, 9.4, -1.8), V3(1.1, 3, 1.1), stone * 0.85); m.box(V3(3.2, 11, -1.8), V3(1.4, 0.3, 1.4), beam)
        return m
    }
    private func church() -> Mesh {
        var m = Mesh()
        let wall = Mesh.rgb(0xF5EFE2), slate = Mesh.rgb(0x55606E), glass = Mesh.rgb(0x3A5C8A)
        m.box(V3(0, 3, 3), V3(9, 12, 18), wall)
        for s: Float in [-1, 1] {
            m.quad(V3(5.2 * s, 8.4, -6.6), V3(5.2 * s, 8.4, 12.6), V3(0, 14.5, 12.6), V3(0, 14.5, -6.6), slate, from: V3(0, 5, 3))
            m.tri(V3(-4.5, 9, 3 + 9 * s), V3(4.5, 9, 3 + 9 * s), V3(0, 14.2, 3 + 9 * s), wall, from: V3(0, 9, 3))
            for z: Float in [-2, 3, 8] { m.box(V3(4.52 * s, 5, z), V3(0.14, 4, 1.3), glass) }
        }
        m.box(V3(0, 9, -8.5), V3(5.4, 24, 5.4), wall)
        for a in 0..<4 { let g = Float(a) * .pi / 2; m.blob(V3(sin(g) * 2.75, 17, -8.5 + cos(g) * 2.75), V3(1, 1, 1), detail: 2) { _ in Mesh.rgb(0xF9D65C) } }
        m.cone(V3(0, 21, -8.5), 4.3, 14, 4, slate, spin: .pi / 4)
        m.box(V3(0, 36, -8.5), V3(0.25, 3, 0.25), Mesh.rgb(0xF9D65C)); m.box(V3(0, 36.4, -8.5), V3(1.5, 0.25, 0.25), Mesh.rgb(0xF9D65C))
        return m
    }
    private func cow(_ brown: Bool) -> Mesh {
        var m = Mesh()
        let a = Mesh.rgb(brown ? 0x9A5B32 : 0xF5F2EC), b = Mesh.rgb(brown ? 0x7D4625 : 0x2A2622), pink = Mesh.rgb(0xE9A89B)
        m.blob(V3(0, 1.25, 0), V3(0.5, 0.52, 1.05), detail: 2) { sin($0.x * 5 + 1) * cos($0.z * 6) > 0.25 ? b : a }
        m.blob(V3(0, 1.65, -1.3), V3(0.24, 0.27, 0.4), detail: 2) { $0.z < -0.7 ? pink : a }
        m.tube(V3(0, 1.4, -0.8), V3(0, 1.62, -1.15), 0.24, a)
        for x: Float in [-0.28, 0.28] {
            for z: Float in [-0.65, 0.7] { m.tube(V3(x, 0, z), V3(x, 1, z), 0.1, a, sides: 6) }
            m.tube(V3(x * 0.6, 1.85, -1.2), V3(x * 1.2, 2.1, -1.25), 0.035, Mesh.rgb(0xE8DDB5), sides: 5)
        }
        m.tube(V3(0, 1.5, 1.02), V3(0, 0.7, 1.2), 0.035, a, sides: 5)
        return m
    }
    private func person(_ shirt: Int) -> Mesh {
        var m = Mesh()
        let c = Mesh.rgb(shirt), skin = Mesh.rgb([0xE3AC86, 0x8D5A3B, 0xF1C9A5].randomElement(using: &rng)!), jeans = Mesh.rgb(0x34435E)
        for s: Float in [-1, 1] {
            m.tube(V3(0.11 * s, 0, 0), V3(0.1 * s, 0.85, 0), 0.085, jeans, sides: 7)
            m.tube(V3(0.24 * s, 1.35, 0), V3(0.48 * s, 1.95, -0.05), 0.055, c, sides: 6)           // arms up, cheering
            m.blob(V3(0.5 * s, 2.0, -0.05), V3(0.07, 0.08, 0.07), detail: 1) { _ in skin }
        }
        m.loft([.init(c: V3(0, 0.8, 0), rx: 0.19, ry: 0.13), .init(c: V3(0, 1.3, 0), rx: 0.24, ry: 0.15), .init(c: V3(0, 1.46, 0), rx: 0.1, ry: 0.09)], sides: 10) { _, _ in c }
        m.blob(V3(0, 1.66, 0), V3(0.14, 0.17, 0.15), detail: 2) { $0.y > 0.25 || $0.z > 0.45 ? Mesh.rgb(0x4A2F1D) : skin }
        return m
    }

    /// A strip draped over the terrain: roads.
    private func strip(_ pts: [V2], _ width: Float, _ col: V3, _ m: inout Mesh, lift: Float = 0.45) {
        var prev: (V3, V3)?
        for i in pts.indices {
            let d = normalize(pts[min(i + 1, pts.count - 1)] - pts[max(i - 1, 0)]), s = V2(-d.y, d.x) * width / 2
            ground.clear(pts[i], width / 2 + 0.8)
            func g(_ q: V2) -> V3 { V3(q.x, max(world.height(q.x, q.y), 0.2) + lift, q.y) }
            let l = g(pts[i] - s), r = g(pts[i] + s)
            if let p = prev { let up = V3(0, 1, 0); m.soft(p.0, p.1, r, up, up, up, col, col, col); m.soft(p.0, r, l, up, up, up, col, col, col) }
            prev = (l, r)
        }
    }

    private func village() {
        var m = Mesh(), roads = Mesh()
        let kinds = [chalet(0x9A6238, 0x8E3F2E), chalet(0x7B4A2C, 0x6B4038), chalet(0xB98652, 0x9F4A33)], ch = church()
        let c = V2(world.lz.x, world.lz.z)
        for (i, h) in world.houses.enumerated() {
            let p = V2(h.pos.x, h.pos.z)
            if i == 0 { m.add(ch, at: h.pos, yaw: h.yaw, scale: 1.1) } else { m.add(kinds[i % 3], at: h.pos, yaw: h.yaw, scale: h.s * 0.95) }
            // A path from each house to the ring road
            let dir = normalize(p - c), start = c + dir * 172, far = distance(p, start)
            if distance(p, c) > 172 { strip((0...max(2, Int(far / 6))).map { start + dir * far * (Float($0) / Float(max(2, Int(far / 6)))) }, 2.6, Mesh.rgb(0xCDB98E), &roads) }
        }
        strip((0...110).map { let a = Float($0) / 110 * 2 * .pi; return c + V2(cos(a), sin(a)) * 172 }, 5, Mesh.rgb(0xBDB6AA), &roads)
        // Country road, wandering off along the valley and avoiding water and cliffs
        for s: Float in [0, .pi] {
            var a = atan2(world.lake.y - c.y, world.lake.x - c.x) + .pi / 2 + s, q = c + V2(cos(a), sin(a)) * 172, pts = [q]
            for _ in 0..<170 {
                var best = a, cost = Float.infinity
                for k in -4...4 {
                    let b = a + Float(k) * 0.07, look = q + V2(cos(b), sin(b)) * 45, near = q + V2(cos(b), sin(b)) * 8
                    let h = world.height(look.x, look.y)
                    let v = abs(h - world.height(q.x, q.y)) + abs(world.height(near.x, near.y) - world.height(q.x, q.y)) * 3 + (h < 4 ? 200 : 0) + abs(Float(k)) * 0.3
                    if v < cost { cost = v; best = b }
                }
                a = best; q += V2(cos(a), sin(a)) * 8
                if world.height(q.x, q.y) < 1.5 || length(q) > 1500 { break }
                pts.append(q)
            }
            if pts.count > 8 { strip(pts, 5, Mesh.rgb(0xBDB6AA), &roads) }
        }
        root.addChildNode(roads.node(material(grain: 4), shadow: false))

        // Herds, hay and fences
        let cows = [cow(false), cow(true)]
        for herd in 0..<5 {
            let a = Float(herd) + rng.f(0, 0.8), d = rng.f(200, 420), base = c + V2(cos(a), sin(a)) * d
            for _ in 0..<6 {
                let p = base + V2(rng.f(-22, 22), rng.f(-22, 22)), h = world.height(p.x, p.y)
                if h < 4 || world.normal(p.x, p.y).y < 0.93 { continue }
                m.add(cows[herd % 2], at: V3(p.x, h, p.y), yaw: rng.f(0, 6.28), scale: 1.25)
            }
        }
        let wood = Mesh.rgb(0x8A6A48)
        for _ in 0..<46 {
            let a = rng.f(0, 6.283), d = rng.f(195, 520), x = c.x + cos(a) * d, z = c.y + sin(a) * d, h = world.height(x, z)
            if h < 4 || world.normal(x, z).y < 0.97 || world.forest(V2(x, z)) > 0.45 { continue }
            let g = rng.f(0, 3), v = V3(cos(g), 0, sin(g)) * 0.9
            m.loft([.init(c: V3(x, h + 0.95, z) - v, rx: 1, ry: 1), .init(c: V3(x, h + 0.95, z) + v, rx: 1, ry: 1)], sides: 14) { _, f in Mesh.rgb(Int(f * 14) % 2 == 0 ? 0xD9B95A : 0xC6A44A) }
        }
        for k in 0..<90 {
            let a0 = Float(k) / 90 * 2 * .pi, a1 = Float(k + 1) / 90 * 2 * .pi
            func g(_ a: Float) -> V3 { let x = c.x + cos(a) * 160, z = c.y + sin(a) * 160; return V3(x, world.height(x, z), z) }
            let p = g(a0), q = g(a1)
            m.tube(p - V3(0, 0.3, 0), p + V3(0, 1.4, 0), 0.11, wood, sides: 5)
            if k % 15 == 0 { continue }
            for y: Float in [0.6, 1.15] { m.tube(p + V3(0, y, 0), q + V3(0, y, 0), 0.06, wood, sides: 4) }
        }
        // Spectators, tents and flags beside the target
        for k in 0..<16 {
            let a = 2.2 + Float(k) * 0.07 + rng.f(-0.02, 0.02), d: Float = 50 + rng.f(0, 6)
            m.add(person([0xE5484D, 0x3B82F6, 0xF5A524, 0x22A06B, 0xFFFFFF, 0x9B5DE5].randomElement(using: &rng)!), at: V3(c.x + cos(a) * d, world.lz.y, c.y + sin(a) * d), yaw: .pi / 2 - a, scale: 1.25)
        }
        for k in 0..<3 {
            let a = 2.25 + Float(k) * 0.38, q = V3(c.x + cos(a) * 68, world.lz.y, c.y + sin(a) * 68)
            for s in 0..<4 { let g = Float(s) * .pi / 2 + .pi / 4; m.tube(q + V3(cos(g) * 4, 0, sin(g) * 4), q + V3(cos(g) * 4, 3, sin(g) * 4), 0.09, Mesh.rgb(0xEEEEEE), sides: 5) }
            for i in 0..<8 {
                let g = Float(i) * .pi / 4, col = Mesh.rgb(i % 2 == 0 ? [0xE5484D, 0x3B82F6, 0xF5A524][k] : 0xFFFFFF)
                m.tri(q + V3(cos(g) * 4.6, 3, sin(g) * 4.6), q + V3(cos(g + .pi / 4) * 4.6, 3, sin(g + .pi / 4) * 4.6), q + V3(0, 5.4, 0), col, from: q)
            }
        }
        root.addChildNode(m.node(Scenery.props))
    }

    // MARK: Landing zone and launch
    private func buildLandingZone() {
        let w = world, y = w.lz.y
        for (i, r) in [40, 27, 14, 4].enumerated() {
            let d = SCNCylinder(radius: CGFloat(r), height: 0.3 + CGFloat(i) * 0.12)
            d.radialSegmentCount = 64
            d.materials = [material(hexColor(i % 2 == 0 ? 0xFFFFFF : 0xE8413C))]
            let n = SCNNode(geometry: d)
            n.simdPosition = V3(w.lz.x, y + 0.1, w.lz.z)
            root.addChildNode(n)
        }
        let beam = SCNCylinder(radius: 3, height: 500), bm = material(hexColor(0xFFE27A), unlit: true)
        bm.transparency = 0.22
        bm.writesToDepthBuffer = false
        beam.materials = [bm]
        let b = SCNNode(geometry: beam)
        b.simdPosition = V3(w.lz.x, y + 260, w.lz.z)
        b.castsShadow = false
        b.renderingOrder = 9
        root.addChildNode(b)
        windsock(V3(w.lz.x + 48, y, w.lz.z))
    }
    private func windsock(_ at: V3) {
        var m = Mesh()
        m.tube(at - V3(0, 2, 0), at + V3(0, 12, 0), 0.22, Mesh.rgb(0xF2F2F2))
        root.addChildNode(m.node(Scenery.props))
        var s = Mesh()
        s.loft((0...10).map { .init(c: V3(0, 0, Float($0)), rx: 1.35 - Float($0) * 0.085, ry: 1.35 - Float($0) * 0.085) }, sides: 14) { i, _ in Mesh.rgb(i / 2 % 2 == 0 ? 0xFF6A2B : 0xFFFFFF) }
        let sock = s.node(material())
        sock.simdPosition = at + V3(0, 11.5, 0)
        root.addChildNode(sock)
        socks.append(sock)
    }
    private func launchSite() {
        let f = V3(sin(world.launchHeading), 0, -cos(world.launchHeading)), r = V3(-f.z, 0, f.x), o = V3(world.launch.x, 0, world.launch.z)
        func g(_ a: Float, _ b: Float) -> V3 { let q = o + f * a + r * b; return V3(q.x, world.height(q.x, q.z), q.z) }
        windsock(g(-8, 26))
        var m = Mesh()
        if world.real == nil { m.add(chalet(0x7B4A2C, 0x55606E), at: g(-34, -26), yaw: -world.launchHeading + 0.4, scale: 0.8) }
        // Wings laid out on the ground, waiting their turn
        for (k, hex) in [0xF5A524, 0x22A06B, 0xE5484D].enumerated() {
            let c = g(-9 - Float(k) * 3, [-21, 17, 30][k]), a = Mesh.rgb(hex), b = Mesh.rgb(0xFFFFFF)
            if world.normal(c.x, c.z).y < 0.82 { continue }         // no parking on cliffs
            var prev: (V3, V3)?
            for i in 0...16 {
                let u = Float(i) / 8 - 1, p = c + r * u * 5.5 - f * u * u * 1.8, q = p + f * (2.4 * sqrt(max(0.05, 1 - u * u * 0.9)))
                let A = V3(p.x, world.height(p.x, p.z) + 0.35 + 0.15 * sin(u * 20), p.z), B = V3(q.x, world.height(q.x, q.z) + 0.35, q.z)
                if let z = prev { m.quad(z.0, A, B, z.1, i / 3 % 2 == 0 ? a : b, from: c - V3(0, 50, 0)) }
                prev = (A, B)
            }
            m.add(person(hex), at: g(-1 - Float(k) * 3, [-20, 18, 31][k]), yaw: -world.launchHeading, scale: 1.2)
        }
        root.addChildNode(m.node(Scenery.props))
    }

    /// Meltwater from each glacier snout, tumbling down to the lake.
    private func stream() {
        var m = Mesh()
        for g in world.glaciers {
            let r0: Float = 700, a0 = g.x + 0.2 * sin(r0 / 270 + g.y)
            var q = V2(cos(a0), sin(a0)) * r0, pts = [q], dir = normalize(world.lake - q)
            for _ in 0..<260 {
                let home = normalize(world.lake - q)
                var best = dir, cost = Float.infinity
                for k in -6...6 {
                    let a = atan2(dir.y, dir.x) + Float(k) * 0.16, d = V2(cos(a), sin(a)), n = q + d * 14
                    if distance(n, V2(world.lz.x, world.lz.z)) < 185 { continue }
                    let v = world.height(n.x, n.y) - world.height(q.x, q.y) - dot(d, home) * 3
                    if v < cost { cost = v; best = d }
                }
                dir = best; q += dir * 6
                pts.append(q)
                if world.height(q.x, q.y) < 0 { break }
            }
            strip(pts, 9, Mesh.rgb(0xB9B4AA), &m, lift: 0.3)
            strip(pts, 5, Mesh.rgb(0x9FDCE0), &m, lift: 0.55)
        }
        root.addChildNode(m.node(material(gloss: 0.5), shadow: false))
    }

    // MARK: Gondola
    private func gondola() {
        let lz = V2(world.lz.x, world.lz.z), top = V2(world.launch.x, world.launch.z), dir = normalize(top - lz), sd = V2(-dir.y, dir.x)
        let a = lz + dir * 200 + sd * 90, b = top + sd * 95 - dir * 20
        let spans = max(3, Int(distance(a, b) / 210))
        cableSide = V3(sd.x, 0, sd.y)
        var hs = [Float](repeating: 20, count: spans + 1)
        func ground(_ t: Float) -> V3 { let q = a + (b - a) * t; return V3(q.x, max(world.height(q.x, q.y), 0), q.y) }
        func cablePt(_ i: Int, _ u: Float) -> V3 {
            let p = ground(Float(i) / Float(spans)) + V3(0, hs[i], 0), q = ground(Float(i + 1) / Float(spans)) + V3(0, hs[i + 1], 0)
            return p + (q - p) * u - V3(0, 26 * u * (1 - u), 0)
        }
        // Raise pylons until the cable clears the hills.
        for _ in 0..<14 {
            for i in 0..<spans where (1..<8).contains(where: { let u = Float($0) / 8; return cablePt(i, u).y < ground((Float(i) + u) / Float(spans)).y + 14 }) {
                hs[i] = min(hs[i] + 5, 80); hs[i + 1] = min(hs[i + 1] + 5, 80)
            }
        }
        var m = Mesh()
        let steel = Mesh.rgb(0x9AA3AF), rope = Mesh.rgb(0x2B2E36)
        for i in 0...spans {
            let p = ground(Float(i) / Float(spans)), t = p + V3(0, hs[i], 0)
            m.loft([.init(c: p - V3(0, 4, 0), rx: 1.1, ry: 1.1), .init(c: t, rx: 0.6, ry: 0.6)], sides: 10) { _, _ in steel }
            m.tube(t - cableSide * 5, t + cableSide * 5, 0.35, steel)
            for s: Float in [-1, 1] { m.box(t + cableSide * 4.5 * s + V3(0, 0.1, 0), V3(0.8, 0.8, 0.8), rope) }
        }
        for i in 0..<spans { for k in 0..<10 { cable.append(cablePt(i, Float(k) / 10)) } }
        cable.append(cablePt(spans - 1, 1))
        for i in 0..<(cable.count - 1) { for s: Float in [-1, 1] { m.tube(cable[i] + cableSide * 4.5 * s, cable[i + 1] + cableSide * 4.5 * s, 0.11, rope, sides: 4) } }
        for (q, back) in [(cable[0], hs[0]), (cable.last!, hs[spans])] {
            m.box(q - V3(0, back - 3, 0), V3(16, 12, 16), Mesh.rgb(0xD8CDB8)); m.box(q - V3(0, back - 10, 0), V3(19, 1.2, 19), Mesh.rgb(0x6B4038))
        }
        root.addChildNode(m.node(Scenery.props))

        for k in 0..<14 {
            var c = Mesh()
            let col = Mesh.rgb([0xE5484D, 0xF5A524, 0x3B82F6][k % 3])
            c.tube(V3(0, 0, 0), V3(0, -2.2, 0), 0.1, steel, sides: 5)
            c.loft([.init(c: V3(0, -2.2, 0), rx: 1.1, ry: 1.1), .init(c: V3(0, -2.7, 0), rx: 1.6, ry: 1.6), .init(c: V3(0, -3.0, 0), rx: 1.65, ry: 1.65), .init(c: V3(0, -4.1, 0), rx: 1.65, ry: 1.65),
                    .init(c: V3(0, -4.2, 0), rx: 1.65, ry: 1.65), .init(c: V3(0, -5.1, 0), rx: 1.35, ry: 1.35)], sides: 8) { i, _ in i == 2 || i == 3 ? Mesh.rgb(0x2C3E50) : col }
            let nd = c.node(Scenery.props)
            root.addChildNode(nd)
            cabins.append((nd, Float(k) / 14))
        }
    }

    // MARK: Sky
    private func thermal(_ th: Thermal) {
        let g = world.ground(V3(th.c.x, 0, th.c.y)), top = world.cloudBase - g - 10
        var s = Mesh()
        for h in 0..<3 {
            let steps = max(150, Int(top / 8)), wound = 17 * max(1, top / 1000)
            func pt(_ k: Int, _ off: Float) -> V3 {
                let u = Float(k) / Float(steps), a = u * wound + Float(h) * 2.094, rr = th.radius * (0.42 + 0.22 * u)
                return V3(cos(a) * rr, 15 + u * (top - 15) + off, sin(a) * rr)
            }
            for k in 0..<steps {
                let u = Float(k) / Float(steps), al = 0.32 * smooth(0, 0.12, u) * (1 - smooth(0.8, 1, u)), wd: Float = 5
                s.tri(pt(k, 0), pt(k + 1, 0), pt(k + 1, wd), V3(1, 1, 1), from: V3(), alpha: al)
                s.tri(pt(k, 0), pt(k + 1, wd), pt(k, wd), V3(1, 1, 1), from: V3(), alpha: al)
            }
        }
        let sm = material(unlit: true)
        sm.shaderModifiers = [.fragment: "#pragma transparent\n#pragma body\n_output.color *= mix(0.22, 1.0, smoothstep(40.0, 260.0, length(_surface.position))) * (1.0 - 0.94 * smoothstep(\(world.real == nil ? 3000 : 700).0, \(world.real == nil ? 6000 : 2200).0, length(_surface.position)));"]
        sm.writesToDepthBuffer = false
        sm.blendMode = .alpha
        sm.transparencyMode = .aOne
        let sn = s.node(sm, shadow: false)
        sn.simdPosition = V3(th.c.x, g, th.c.y)
        sn.renderingOrder = 10
        root.addChildNode(sn)
        spirals.append(sn); spiralMats.append(sm)

        for _ in 0..<3 {
            let b = SCNNode(), dark = Mesh.rgb(0x3A2E28), pale = Mesh.rgb(0x8A6F55)
            var body = Mesh()
            body.loft([.init(c: V3(0, 0, -1.15), rx: 0.03, ry: 0.03), .init(c: V3(0, 0.03, -0.9), rx: 0.14, ry: 0.14), .init(c: V3(0, 0, -0.2), rx: 0.24, ry: 0.2),
                       .init(c: V3(0, 0, 0.6), rx: 0.13, ry: 0.1), .init(c: V3(0, 0, 1.4), rx: 0.42, ry: 0.03)], sides: 8) { i, _ in i == 0 ? Mesh.rgb(0xF2B632) : i == 1 ? Mesh.rgb(0xF4F0E8) : dark }
            b.addChildNode(body.node(Scenery.props))
            func wing(_ s: Float) -> SCNNode {
                var q = Mesh()
                let below = V3(0, -9, 0)
                q.quad(V3(0, 0, -0.6), V3(1.6 * s, 0.1, -0.85), V3(1.6 * s, 0.1, 0.35), V3(0, 0, 0.5), dark, from: below)
                for k in 0..<5 {
                    let z0 = -0.85 + Float(k) * 0.24
                    q.quad(V3(1.6 * s, 0.1, z0), V3((3.5 - Float(k) * 0.28) * s, 0.2, z0 + 0.05 + Float(k) * 0.1), V3((3.45 - Float(k) * 0.28) * s, 0.2, z0 + 0.2 + Float(k) * 0.1), V3(1.6 * s, 0.1, z0 + 0.24), k % 2 == 0 ? dark : pale, from: below)
                }
                return q.node(Scenery.props)
            }
            let l = wing(-1), r = wing(1)
            b.addChildNode(l); b.addChildNode(r)
            root.addChildNode(b)
            birds.append((b, l, r, th, rng.f(0, 6.28), world.real == nil ? rng.f(300, 850) : g + rng.f(120, 700)))
        }
        cloud(V3(th.c.x, world.cloudBase + 30, th.c.y), th.radius * 1.25)
    }

    private static let cloudMat: SCNMaterial = {
        let m = material(unlit: true)
        m.shaderModifiers = [.fragment: Look.cloud]
        m.setValue(Look.prop(Look.random), forKey: "rnd")
        m.isDoubleSided = false
        m.cullMode = .front                 // drawn from the far side, so flying inside works
        m.blendMode = .alpha
        m.transparencyMode = .aOne
        m.writesToDepthBuffer = false
        Look.follow(m)
        return m
    }()
    private static let cloudShape: SCNGeometry = {
        let s = SCNSphere(radius: 1.03)
        s.segmentCount = 24
        s.materials = [cloudMat]
        return s
    }()
    private func cloud(_ at: V3, _ r: Float) {
        let n = SCNNode(geometry: Scenery.cloudShape)
        n.simdPosition = at + V3(0, r * 0.4, 0)
        n.simdScale = V3(r * rng.f(1.1, 1.6), r * rng.f(0.75, 1.0), r * rng.f(1.0, 1.4))
        n.simdOrientation = simd_quatf(angle: rng.f(0, 6.28), axis: V3(0, 1, 0))
        n.castsShadow = false
        n.renderingOrder = 5
        root.addChildNode(n)
    }

    /// Smooth 3D noise, 0 to 1.
    private static func bumps(_ p: V3) -> Float {
        let i = floor(p); var t = p - i
        t = t * t * (3 - 2 * t)
        func h(_ x: Float, _ y: Float, _ z: Float) -> Float {
            let a: UInt32 = UInt32(bitPattern: Int32(i.x + x)) &* 0x8DA6B343
            let b: UInt32 = UInt32(bitPattern: Int32(i.y + y)) &* 0xD8163841
            let c: UInt32 = UInt32(bitPattern: Int32(i.z + z)) &* 0xCB1AB31F
            var k: UInt32 = a ^ b ^ c
            k = (k ^ (k >> 15)) &* 0x2C1B3C6D; k ^= k >> 13
            return Float(k & 0xFFFF) / 65535
        }
        func x(_ y: Float, _ z: Float) -> Float { lerp(h(0, y, z), h(1, y, z), t.x) }
        return lerp(lerp(x(0, 0), x(1, 0), t.y), lerp(x(0, 1), x(1, 1), t.y), t.z)
    }
    /// Weathered rock around a centre line: buttresses and gullies, broken ledges, a skirt of rubble.
    /// Inflated race pylons, like the ones at air races: tapered fabric, bright bands, a soft base ring and guy lines.
    private func pylon(_ p: [(c: V3, r: Float)], gold: Bool, _ cap: SCNMaterial, _ index: Int) {
        let foot = p[0].c, H = p[1].c.y - foot.y, r0 = p[0].r, r1 = p[1].r, node = SCNNode()
        let white = Mesh.rgb(0xF3F4F6), band = Mesh.rgb(gold ? 0xE9A712 : 0xDB1F66), deep = Mesh.rgb(gold ? 0x2A2C33 : 0x27445F)
        var m = Mesh(), top = Mesh()
        let rows = 72, cap0: Float = 0.90
        func radius(_ v: Float) -> Float { lerp(r0, r1, pow(v, 0.85)) }
        m.sheet(rows: rows, cols: 32) { v, a in
            // Twelve sewn panels that bulge between their seams, pulled in at each horizontal joint
            let y = v * cap0, seam = pow(abs(sin(a * 6)), 0.5), joint = pow(abs(sin(y * 9 * .pi)), 0.25), q = radius(y) * (0.93 + 0.05 * seam + 0.03 * joint)
            let stripe = Int(y * 9), col = stripe == 1 || stripe == 5 ? deep : stripe == 2 || stripe == 3 || stripe == 6 ? band : white
            return (V3(cos(a) * q, y * H, sin(a) * q), col * (0.86 + 0.14 * seam))
        }
        top.sheet(rows: 12, cols: 32) { v, a in
            let y = lerp(cap0, 1, v), q = radius(y) * sqrt(max(0.0001, 1 - pow(v, 4))) * (0.95 + 0.05 * pow(abs(sin(a * 6)), 0.5))
            return (V3(cos(a) * q, y * H, sin(a) * q), V3(1, 1, 1))
        }
        for k in 0..<18 {
            let a = Float(k) / 18 * 2 * .pi, b = Float(k + 1) / 18 * 2 * .pi, q = r0 * 1.12
            m.tube(V3(cos(a) * q, 1.05, sin(a) * q), V3(cos(b) * q, 1.05, sin(b) * q), 0.42, deep, sides: 10)
        }
        for k in 0..<4 {
            let a = Float(k) * .pi / 2 + 0.6, far = V2(foot.x, foot.z) + V2(cos(a), sin(a)) * (r0 + 6), g = world.height(far.x, far.y) - foot.y
            m.tube(V3(cos(a) * radius(0.4), 0.4 * H, sin(a) * radius(0.4)), V3(cos(a) * (r0 + 6), g, sin(a) * (r0 + 6)), 0.035, Mesh.rgb(0xDDDDDD), sides: 4)
        }
        let cloth = material(gloss: 0.35, grain: 0.25, relief: 0.5)
        node.addChildNode(m.node(cloth)); node.addChildNode(top.node(cap))
        node.simdPosition = foot
        root.addChildNode(node)
        pylons.append((node, index, nil))
    }
    private var pylons: [(node: SCNNode, gap: Int, fell: Float?)] = []
    func topple(_ i: Int, _ t: Float) { for k in pylons.indices where pylons[k].gap == i { pylons[k].fell = t } }

    private func gap(_ g: Gap, _ index: Int) {
        var m = Mesh()
        let steel = Mesh.rgb(0x8E959E)
        let mat = material(hexColor(0xFFFFFF), gloss: 0.1)
        for p in g.paths { pylon(p, gold: g.gold, mat, index) }
        if g.flags.isEmpty { caps.append((mat, index)) }
        for f in g.flags {
            m.tube(f - V3(0, 2, 0), f + V3(0, 7, 0), 0.13, steel, sides: 6)
            // A long pennant with a ripple in it
            var c = Mesh()
            func edge(_ k: Int, _ s: Float) -> V3 { let u = Float(k) / 12; return V3(u * 8, 5.6 + s * 1.3 * (1 - u * 0.75) - u * u * 0.8, sin(u * 9) * 0.45 * u) }
            for k in 0..<12 { c.quad(edge(k, -1), edge(k + 1, -1), edge(k + 1, 1), edge(k, 1), V3(1, 1, 1), from: V3(4, 5, -30)) }
            let n = c.node(mat)
            n.simdPosition = f
            root.addChildNode(n)
            flags.append((n, mat, index))
        }
        root.addChildNode(m.node(Scenery.props))
        paint(mat, g.gold ? 0xFFC21A : 0xFF5A1F)
    }
    private func paint(_ m: SCNMaterial, _ c: Int) { m.diffuse.contents = hexColor(c); m.emission.contents = hexColor(c); m.emission.intensity = 0.35 }
    /// Flags turn green once their gap has been flown.
    private var caps: [(mat: SCNMaterial, gap: Int)] = []
    func gapDone(_ i: Int) { for m in flags.map({ ($0.mat, $0.gap) }) + caps.map({ ($0.mat, $0.gap) }) where m.1 == i { paint(m.0, 0x35C46A) } }
    func resetGaps() {
        for m in flags.map({ ($0.mat, $0.gap) }) + caps.map({ ($0.mat, $0.gap) }) { paint(m.0, world.gaps[m.1].gold ? 0xFFC21A : 0xFF5A1F) }
        for k in pylons.indices { pylons[k].fell = nil; pylons[k].node.simdScale = V3(1, 1, 1); pylons[k].node.simdOrientation = simd_quatf(angle: 0, axis: V3(0, 1, 0)) }
    }

    func update(_ t: Float, thermal: Float, eye: V3) {
        grass.node.isHidden = eye.y - world.ground(eye) > 90
        for f in forests { f.setValue(NSValue(scnVector3: SCNVector3(eye)), forKey: "eye") }
        grass.mat.setValue(NSValue(scnVector3: SCNVector3(eye)), forKey: "eye")
        let wa = atan2(world.wind.x, world.wind.y)
        for s in socks { s.simdOrientation = simd_quatf(angle: wa + sin(t * 1.7) * 0.15, axis: V3(0, 1, 0)) * simd_quatf(angle: 0.2 + sin(t * 2.3) * 0.08, axis: V3(1, 0, 0)) }
        for (i, s) in spirals.enumerated() {
            s.simdOrientation = simd_quatf(angle: t * 0.9 + Float(i), axis: V3(0, 1, 0))
            spiralMats[i].transparency = CGFloat(thermal)
            s.isHidden = thermal < 0.02
        }
        for b in birds {
            let a = t * 0.35 + b.ph, r = b.t.radius * 0.5
            b.node.simdPosition = V3(b.t.c.x + cos(a) * r, max(b.y, world.height(b.t.c.x, b.t.c.y) + 90) + sin(t * 0.3 + b.ph) * 20, b.t.c.y + sin(a) * r)
            b.node.simdOrientation = simd_quatf(angle: .pi - a, axis: V3(0, 1, 0)) * simd_quatf(angle: -0.3, axis: V3(0, 0, 1))
            let flap = 0.2 + 0.45 * sin(t * 7 + b.ph * 3) * max(0, sin(t * 0.8 + b.ph))
            b.l.eulerAngles.z = CGFloat(-flap); b.r.eulerAngles.z = CGFloat(flap)
        }
        for (i, f) in flags.enumerated() {
            f.node.simdOrientation = simd_quatf(angle: wa - .pi / 2 + sin(t * 1.9 + Float(i)) * 0.18, axis: V3(0, 1, 0))
        }
        // Pylons lean in the wind; one that was hit folds down and lets its air out.
        for (k, p) in pylons.enumerated() {
            let sway = 0.012 * sin(t * 1.3 + Float(k) * 2) + 0.006 * sin(t * 3.1 + Float(k)), dir = normalize(V3(world.wind.y, 0, -world.wind.x) + V3(0.001, 0, 0))
            let d = p.fell.map { clamp((t - $0) / 1.6, 0, 1) } ?? 0
            p.node.simdOrientation = simd_quatf(angle: sway + 1.25 * d * d, axis: dir)
            p.node.simdScale = V3(1 + 0.25 * d, 1 - 0.35 * d, 1 - 0.55 * d)
        }
        for o in others { o.g.circle(V3(o.t.c.x, o.y + sin(t * 0.13 + o.ph) * 35, o.t.c.y), o.t.radius * 0.75, t * 10 / (o.t.radius * 0.75) + o.ph) }
        for b in boats {
            let a = t * 2.5 / b.r + b.ph
            b.node.simdPosition = V3(world.lake.x + cos(a) * b.r, 0.1 + 0.12 * sin(t * 1.4 + b.ph), world.lake.y + sin(a) * b.r)
            b.node.simdOrientation = simd_quatf(angle: .pi - a, axis: V3(0, 1, 0)) * simd_quatf(angle: 0.12 + 0.03 * sin(t + b.ph), axis: V3(0, 0, 1))
        }
        for c in riders {
            let s = (t / (c.time * 2) + c.off).truncatingRemainder(dividingBy: 1) * 2, up = s < 1, u = (up ? s : 2 - s) * Float(c.line.count - 1), i = min(Int(u), c.line.count - 2)
            c.node.simdPosition = c.line[i] + (c.line[i + 1] - c.line[i]) * (u - Float(i)) + (up ? c.side : -c.side)
        }
        for c in cabins {
            // Up one side, down the other
            let s = (t / 260 + c.off).truncatingRemainder(dividingBy: 1) * 2, up = s < 1, u = (up ? s : 2 - s) * Float(cable.count - 1)
            let i = min(Int(u), cable.count - 2)
            c.node.simdPosition = cable[i] + (cable[i + 1] - cable[i]) * (u - Float(i)) + cableSide * (up ? 4.5 : -4.5)
        }
    }
}
