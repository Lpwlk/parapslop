import SceneKit
import simd

/// Buildings and lifts of the real places.
extension Scenery {
    /// Cuts a footprint into triangles.
    private static func triangles(_ q: [V2]) -> [(Int, Int, Int)] {
        var left = Array(q.indices), out: [(Int, Int, Int)] = []
        func cross2(_ a: V2, _ b: V2, _ c: V2) -> Float { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        var area: Float = 0
        for i in q.indices { let a = q[i], b = q[(i + 1) % q.count]; area += a.x * b.y - b.x * a.y }
        var guardN = 0
        while left.count > 3, guardN < 200 {
            guardN += 1
            var cut = false
            for i in left.indices {
                let a = left[(i + left.count - 1) % left.count], b = left[i], c = left[(i + 1) % left.count]
                if cross2(q[a], q[b], q[c]) * area <= 0 { continue }
                if left.contains(where: { $0 != a && $0 != b && $0 != c && RealMap.inside(q[$0], [q[a], q[b], q[c]]) }) { continue }
                out.append((a, b, c)); left.remove(at: i); cut = true
                break
            }
            if !cut { break }
        }
        if left.count == 3 { out.append((left[0], left[1], left[2])) }
        return out
    }

    /// One colour for each roof: its average in the photo, kept within what tiles, slate and gravel look like.
    private func roofColours(_ m: RealMap) -> [V3] {
        let grey = Mesh.rgb(0x8A8580)
        guard let img = m.thumbnail("photo.jpg", 2048), img.width == img.height else { return m.info.buildings.map { _ in grey } }
        let n = img.width
        var px = [UInt8](repeating: 0, count: n * n * 4)
        px.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                .draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        let linear = (0..<256).map { pow(Float($0) / 255, 2.2) }, size = RealMap.half * 2 / Float(n)
        return m.info.buildings.map { b in
            let q = stride(from: 1, to: b.count - 1, by: 2).map { V2(b[$0], b[$0 + 1]) }, mid = q.reduce(V2(), +) / Float(q.count)
            let lo = q.reduce(q[0]) { simd_min($0, $1) }, hi = q.reduce(q[0]) { simd_max($0, $1) }
            func cell(_ v: Float) -> Int { min(max(Int((v + RealMap.half) / size), 0), n - 1) }
            func read(_ i: Int, _ j: Int) -> V3 { let k = (j * n + i) * 4; return V3(linear[Int(px[k])], linear[Int(px[k + 1])], linear[Int(px[k + 2])]) }
            var sum = V3(), hits: Float = 0
            for j in cell(lo.y)...cell(hi.y) { for i in cell(lo.x)...cell(hi.x) where RealMap.inside((V2(Float(i), Float(j)) + 0.5) * size - RealMap.half, q) { sum += read(i, j); hits += 1 } }
            var c = hits > 0 ? sum / hits : read(cell(mid.x), cell(mid.y))
            let l = max(dot(c, V3(0.3, 0.6, 0.1)), 0.02), warm = smooth(0.05, 0.35, (c.x - c.z) / l), want = clamp(l * 0.95, 0.07, 0.34)
            c = simd_mix(V3(0.98, 1.0, 1.03), simd_mix(V3(1.22, 0.95, 0.72), V3(1.62, 0.80, 0.52), V3(repeating: smooth(0.35, 0.8, (c.x - c.z) / l))), V3(repeating: warm))
            return c * want
        }
    }

    func town(_ m: RealMap) {
        var near = Tiles(), far = Tiles()
        near.size = 480; far.size = 480
        let walls = [0xEDE6D8, 0xF3EFE6, 0xE4D6BE, 0xD9C8AC, 0xF0E2CC, 0xC9B79C].map { Mesh.rgb($0) }
        let tops = roofColours(m)
        for (index, b) in m.info.buildings.enumerated() {
            var q = stride(from: 1, to: b.count - 1, by: 2).map { V2(b[$0], b[$0 + 1]) }
            let c = q.reduce(V2(), +) / Float(q.count), hs = q.map { world.height($0.x, $0.y) }, lo = hs.min()!, base = hs.max()!, top = max(base, lo + 1) + clamp(b[0], 2.5, 60)
            let key = V3(c.x, 0, c.y), plaster = walls[index &* 7 % walls.count]
            var col = plaster
            var w = Mesh(), simple = Mesh()
            func quad(_ m: inout Mesh, _ v: [V3], _ n: V3, _ t: [V2]) {
                // Same winding as the normal, so culling and shading agree
                let flip = dot(cross(v[1] - v[0], v[2] - v[0]), n) < 0
                for tr in [(0, 1, 2), (0, 2, 3)] where max(tr.1, tr.2) < v.count {
                    let o = flip ? [tr.0, tr.2, tr.1] : [tr.0, tr.1, tr.2]
                    for i in o { m.p.append(v[i]); m.n.append(n); m.c.append(SIMD4(col, 1)); m.uv.append(t[i]) }
                }
            }
            for i in q.indices {
                let a = q[i], e = q[(i + 1) % q.count], l = distance(a, e)
                if l < 0.3 { continue }
                var n = V3((e - a).y / l, 0, -(e - a).x / l)
                let mid = (a + e) / 2 + V2(n.x, n.z) * 0.2
                if RealMap.inside(mid, q) { n = -n }
                let under: Float = lo - 1, v0: Float = under - base, v1: Float = top - base
                let ring: [V3] = [V3(a.x, under, a.y), V3(e.x, under, e.y), V3(e.x, top, e.y), V3(a.x, top, a.y)]
                let tex: [V2] = [V2(0, v0), V2(l, v0), V2(l, v1), V2(0, v1)]
                quad(&w, ring, n, tex)
            }
            simple = w
            col = tops[index]
            func roof(_ m: inout Mesh, _ v: [V3]) {
                var n = normalize(cross(v[1] - v[0], v[2] - v[0])); if n.y < 0 { n = -n }
                quad(&m, v, n, v.map { V2($0.x, $0.z) })
            }
            var twice: Float = 0
            for i in q.indices { let a = q[i], e = q[(i + 1) % q.count]; twice += a.x * e.y - e.x * a.y }
            let area = abs(twice) / 2
            if q.count == 4, area < 900 {
                // Two-sided chalet roof: ridge along the long side, eaves out over the walls
                if distance(q[0], q[1]) + distance(q[2], q[3]) < distance(q[1], q[2]) + distance(q[3], q[0]) { q = [q[1], q[2], q[3], q[0]] }
                let wide = min(distance(q[1], q[2]), distance(q[3], q[0])), up = clamp(wide * 0.27, 1, 5)
                let g = q.map { p -> V3 in let d = p - c, o = p + d / max(length(d), 1) * 1.1; return V3(o.x, top - 0.35, o.y) }
                let r0 = (g[1] + g[2]) / 2 + V3(0, up, 0), r1 = (g[3] + g[0]) / 2 + V3(0, up, 0)
                for k in 0..<2 {
                    func put(_ m: inout Mesh) { roof(&m, [g[0], g[1], r0, r1]); roof(&m, [g[2], g[3], r1, r0]) }
                    if k == 0 { put(&w) } else { put(&simple) }
                }
                col = plaster
                for (a, e, r) in [(q[1], q[2], r0), (q[3], q[0], r1)] {             // gable ends
                    let l = distance(a, e); var n = V3((e - a).y / l, 0, -(e - a).x / l)
                    if dot(V2(n.x, n.z), (a + e) / 2 - c) < 0 { n = -n }
                    let ins = V3((r.x + (a.x + e.x) / 2) / 2, r.y - 0.3, (r.z + (a.y + e.y) / 2) / 2)
                    quad(&w, [V3(a.x, top, a.y), V3(e.x, top, e.y), ins], n, [V2(-9, 6), V2(-9, 6), V2(-9, 6)])
                }
            } else {
                for t in Scenery.triangles(q) { roof(&w, [t.0, t.1, t.2].map { V3(q[$0].x, top, q[$0].y) }) }
                simple = w
            }
            func join(_ t: inout Tiles, _ s: Mesh) { t[key].p += s.p; t[key].n += s.n; t[key].c += s.c; t[key].uv += s.uv }
            join(&near, w); join(&far, simple)
        }
        let mt = material()
        mt.shaderModifiers = [.surface: Look.town(world), .fragment: Look.hazeAlone]
        Look.follow(mt)
        mt.setValue(Look.prop(Look.noise), forKey: "noiseT"); mt.setValue(Look.prop(Look.materials), forKey: "matT")
        near.attach(to: root, mt, far: far, beyond: 1500)
    }

    /// Cable cars, gondolas and chairlifts along their surveyed lines.
    func lifts(_ m: RealMap) {
        var steelwork = Mesh()
        let steel = Mesh.rgb(0x9AA3AF), rope = Mesh.rgb(0x2B2E36)
        for (index, l) in m.info.cables.enumerated() {
            let pts = stride(from: 0, to: l.pts.count - 1, by: 2).map { V2(l.pts[$0], l.pts[$0 + 1]) }
            if pts.count < 2 { continue }
            let big = l.kind.contains("Téléph") || l.kind.contains("téléph") || l.kind.contains("Câble"), chair = l.kind.contains("Télésiège"), few = big && pts.count < 10
            func g(_ p: V2) -> Float { max(world.height(p.x, p.y), 0) }
            var hs = pts.indices.map { $0 == 0 || $0 == pts.count - 1 ? Float(7) : few ? 26 : 12 }
            func at(_ i: Int, _ u: Float) -> V3 {
                let a = pts[i], b = pts[i + 1], q = a + (b - a) * u, long = distance(a, b)
                return V3(q.x, lerp(g(a) + hs[i], g(b) + hs[i + 1], u) - 4 * long * 0.025 * u * (1 - u), q.y)
            }
            for _ in 0..<16 { for i in 0..<(pts.count - 1) where (1..<12).contains(where: { let p = at(i, Float($0) / 12); return p.y < g(V2(p.x, p.z)) + (chair ? 7 : 10) }) {
                if i > 0 { hs[i] = min(hs[i] + 4, 60) }; if i + 1 < pts.count - 1 { hs[i + 1] = min(hs[i + 1] + 4, 60) }
            } }
            let dir = normalize(pts.last! - pts[0]), side = V3(-dir.y, 0, dir.x), gauge: Float = big && few ? 5 : 3.2
            for i in pts.indices {
                let p = pts[i], a = V3(p.x, g(p), p.y), t = a + V3(0, hs[i], 0)
                if i > 0 && i < pts.count - 1 {
                    let r: Float = few ? 1.8 : 0.7
                    steelwork.loft([.init(c: a - V3(0, 4, 0), rx: r, ry: r), .init(c: t, rx: r * 0.5, ry: r * 0.5)], sides: 8) { _, _ in steel }
                    steelwork.tube(t - side * (gauge + 0.8), t + side * (gauge + 0.8), 0.32, steel, sides: 6)
                } else { steelwork.box(a + V3(0, 3, 0), V3(13, 12, 13), Mesh.rgb(0xC9C4BA)); steelwork.box(a + V3(0, 9.4, 0), V3(15, 0.9, 15), Mesh.rgb(0x5A4038)) }
            }
            var line: [V3] = []
            for i in 0..<(pts.count - 1) { let n = max(4, Int(distance(pts[i], pts[i + 1]) / 45)); for k in 0..<n { line.append(at(i, Float(k) / Float(n))) } }
            line.append(at(pts.count - 2, 1))
            for i in 0..<(line.count - 1) { for s: Float in [-1, 1] { steelwork.tube(line[i] + side * gauge * s, line[i + 1] + side * gauge * s, 0.1, rope, sides: 3) } }
            let long = zip(line, line.dropFirst()).reduce(Float(0)) { $0 + distance($1.0, $1.1) }, count = few ? 2 : min(22, max(4, Int(long / 130)))
            var c = Mesh()
            c.tube(V3(), V3(0, -2.2, 0), 0.08, steel, sides: 5)
            if chair {
                c.box(V3(0, -2.9, 0), V3(2.4, 0.12, 0.6), Mesh.rgb(0x30343C)); c.box(V3(0, -2.5, 0.3), V3(2.4, 0.8, 0.1), Mesh.rgb(0x30343C))
            } else {
                let k: Float = few ? 1.5 : 1, col = Mesh.rgb([0xD8402F, 0x2F62B5, 0xE8E8E8][index % 3])
                c.loft([.init(c: V3(0, -2.2, 0), rx: 1.3 * k, ry: 1.3 * k), .init(c: V3(0, -2.8, 0), rx: 1.65 * k, ry: 1.65 * k), .init(c: V3(0, -3.0, 0), rx: 1.7 * k, ry: 1.7 * k), .init(c: V3(0, -3.0 - 1.2 * k, 0), rx: 1.7 * k, ry: 1.7 * k),
                        .init(c: V3(0, -3.1 - 1.3 * k, 0), rx: 1.7 * k, ry: 1.7 * k), .init(c: V3(0, -3.2 - 2.0 * k, 0), rx: 1.4 * k, ry: 1.4 * k)], sides: 8) { i, _ in i == 2 || i == 3 ? Mesh.rgb(0x22303E) : col }
            }
            for k in 0..<count {
                let nd = c.node(Scenery.props)
                root.addChildNode(nd)
                riders.append((nd, Float(k) / Float(count), line, side * gauge, long / (few ? 9 : chair ? 2.6 : 5)))
            }
        }
        root.addChildNode(steelwork.node(Scenery.props))
    }

    /// Real meadows take the colour of the photo, and stop under the trees.
    func meadow(_ m: RealMap) {
        let tex = Look.texture(RealMap.n, RealMap.n, .r8Unorm, bytes: m.canopy, row: RealMap.n, mips: false)
        for (t, key) in [(tex, "treeT"), (ground.photo!, "photoT"), (ground.roads!.edge, "roadT")] { grass.mat.setValue(Look.prop(t), forKey: key) }
    }
}
