import Foundation
import simd

typealias V3 = SIMD3<Float>
typealias V2 = SIMD2<Float>

func clamp(_ x: Float, _ a: Float, _ b: Float) -> Float { min(max(x, a), b) }
func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = clamp((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)
}

/// Small seeded generator, so a seed always gives the same valley.
struct RNG: RandomNumberGenerator {
    var s: UInt64
    init(_ seed: UInt64) { s = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 {
        s &+= 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func f(_ a: Float, _ b: Float) -> Float { Float.random(in: a...b, using: &self) }
}

struct Thermal { var c: V2; var radius: Float; var strength: Float }
struct Tree { var pos: V3; var h: Float; var r: Float }

final class World {
    /// The real place this world shows, or nil for an invented valley.
    let real: RealMap?
    let cells: Int, cell: Float, half: Float
    let cloudBase: Float
    /// Added to every altitude shown.
    let seaLevel: Float
    let edge: Float
    /// Bigger mountains, longer days.
    let day: Float

    let seed: UInt64
    let name: String
    private(set) var hs: [Float]
    var thermals: [Thermal] = []
    var gaps: [Gap] = []
    var trees: [Tree] = []
    private var treeGrid: [Int: [Int]] = [:]
    var houses: [(pos: V3, yaw: Float, s: Float)] = []
    var launch = V3()
    var launchHeading: Float = 0
    var lz = V3()
    var wind = V2()
    private(set) var lake = V2()

    private func hash(_ x: Int, _ y: Int, _ k: UInt64) -> Float {
        var h = UInt64(bitPattern: Int64(x)) &* 0x8DA6B343 ^ UInt64(bitPattern: Int64(y)) &* 0xD8163841 ^ (seed &+ k) &* 0xCB1AB31F
        h = (h ^ (h >> 31)) &* 0x9E3779B97F4A7C15
        h ^= h >> 29
        return Float(h & 0xFFFFFF) / Float(0xFFFFFF)
    }
    private func noise(_ p: V2, _ k: UInt64) -> Float {
        let fx = floor(p.x), fy = floor(p.y), ix = Int(fx), iy = Int(fy)
        var t = V2(p.x - fx, p.y - fy)
        t = t * t * (3 - 2 * t)
        return lerp(lerp(hash(ix, iy, k), hash(ix + 1, iy, k), t.x),
                    lerp(hash(ix, iy + 1, k), hash(ix + 1, iy + 1, k), t.x), t.y)
    }
    private func fbm(_ p: V2, _ k: UInt64, ridged: Bool = false, octaves: Int = 5, gain: Float = 0.5) -> Float {
        var a: Float = 0.5, s: Float = 0, q = p
        for i in 0..<octaves {
            var n = noise(q, k + UInt64(i))
            if ridged { n = 1 - abs(2 * n - 1); n *= n }
            s += a * n; a *= gain
            q = V2(q.x * 1.6 - q.y * 1.2, q.x * 1.2 + q.y * 1.6)
        }
        return s
    }

    /// Terrain formula, valid beyond the playable grid too.
    func raw(_ p: V2) -> Float {
        if let m = real { return m.distant(p) }
        let q = p + (V2(noise(p / 260, 90), noise(p / 260, 91)) - 0.5) * 130          // bend the ridges
        let rr = length(p) + (noise(p / 450, 50) - 0.5) * 520
        let mask = smooth(330, 1350, rr)
        let ridge = fbm(q / 1050, 30, ridged: true, octaves: 7, gain: 0.4)
        let hills = fbm(q / 420, 10, octaves: 6) * 150 - 34
        let spurs = smooth(230, 620, rr) * fbm(q / 300, 60, ridged: true, octaves: 4) * 85
        var h = hills + spurs + mask * (40 + 1330 * pow(ridge, 1.35))
        // Rock bands: ledges and cliffs, only where the noise says so.
        let band = smooth(0.56, 0.76, noise(p / 380, 70)) * smooth(110, 190, h) * 0.7
        if band > 0 {
            let step: Float = 105, k = h / step + (noise(p / 120, 71) - 0.5) * 0.5, f = k - floor(k)
            h += (floor(k) + smooth(0.55, 0.85, f) - k) * step * band
        }
        // Gullies running down the faces
        h -= mask * 20 * pow(1 - abs(2 * noise(q / 130, 80) - 1), 4)
        let d = distance(p, lake) / 270
        h -= 100 * exp(-d * d) * (1 - mask)
        for k in 0..<glaciers.count {
            let g = glacier(p, k)
            if g.w > 0 {
                h += 16 * exp(-pow((g.d - 165) / 24, 2)) * g.w                      // moraine
                h = lerp(h, g.h + (noise(p / 38, 85) - 0.5) * 7, g.w * (1 - smooth(105, 215, g.d)))
            }
        }
        return max(h, -30)
    }
    /// Glaciers flow from the outer ranges towards the valley. d: distance to the middle line, w: along-flow weight.
    private(set) var glaciers: [V2] = []
    private func glacier(_ p: V2, _ k: Int) -> (d: Float, w: Float, h: Float) {
        let r = length(p), g = glaciers[k]
        if r < 640 { return (999, 0, 0) }
        let a = g.x + 0.2 * sin(r / 270 + g.y), d = r * abs(remainder(atan2(p.y, p.x) - a, 2 * .pi))
        let s = (r - 700) / 1300
        return (d, smooth(650, 790, r) * (1 - smooth(2050, 2380, r)), 105 + 560 * pow(max(s, 0), 0.85) + 0.0011 * d * d)
    }
    /// 1 on bare ice, 0 off it.
    func ice(_ p: V2) -> Float {
        var m: Float = 0
        for k in 0..<glaciers.count { let g = glacier(p, k); m = max(m, g.w * (1 - smooth(95, 135, g.d))) }
        return m
    }
    /// Above 0.47 trees grow.
    func forest(_ p: V2) -> Float { real.map { $0.trees(p) > 2 ? 0.7 : 0.3 } ?? fbm(p / 260, 70) }

    init(seed: UInt64, map: String? = nil) {
        self.seed = seed
        real = map.flatMap { RealMap($0) }
        cells = real == nil ? 960 : 1200
        cell = real == nil ? 5 : 8
        half = Float(cells) * cell / 2
        seaLevel = real?.info.base ?? 1900
        cloudBase = real.map { $0.info.cloud - $0.info.base } ?? 1080
        edge = real == nil ? 1950 : half - 350
        day = real?.info.day ?? 1
        var r = RNG(seed)
        if let m = real { name = m.info.name; hs = []; settle(m, &r); return }
        let first = ["Col", "Mont", "Pic", "Combe", "Aiguille", "Plateau"].randomElement(using: &r)!
        let last = ["du Bidule", "de la Marmotte", "du Grand Vent", "des Choucas", "de la Raclette", "du Bout du Monde",
                    "de l'Aigle", "des Nuages", "du Reblochon", "des Myrtilles"].randomElement(using: &r)!
        name = "\(first) \(last)"
        let n = cells + 1
        hs = [Float](repeating: 0, count: n * n)

        let la = r.f(0, 2 * .pi)
        lake = V2(cos(la), sin(la)) * r.f(120, 330)
        let ga = r.f(0, 2 * .pi)
        glaciers = [V2(ga, r.f(0, 6)), V2(ga + r.f(1.7, 2.6), r.f(0, 6))]
        var made = hs
        made.withUnsafeMutableBufferPointer { b in
            let o = b.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { j in
                for i in 0..<n { o[j * n + i] = raw(V2(Float(i), Float(j)) * cell - half) }
            }
        }
        hs = made

        // Landing zone: the gentlest dry spot, then flattened.
        var best = Float.infinity
        var lzc = V2()
        for _ in 0..<400 {
            let a = r.f(0, 2 * .pi), p = V2(cos(a), sin(a)) * r.f(150, 620)
            let h = height(p.x, p.y)
            if h < 12 { continue }
            var rough: Float = 0
            for k in 0..<8 {
                let b = Float(k) * .pi / 4
                let q = height(p.x + cos(b) * 140, p.y + sin(b) * 140)
                rough += abs(q - h) + (q < 5 ? 60 : 0)
            }
            if rough < best { best = rough; lzc = p }
        }
        let lh = max(height(lzc.x, lzc.y), 12)
        for j in 0..<n {
            for i in 0..<n {
                let d = distance(V2(Float(i), Float(j)) * cell - half, lzc)
                hs[j * n + i] = lerp(lh, hs[j * n + i], smooth(115, 260, d))
            }
        }
        lz = V3(lzc.x, lh, lzc.y)

        // Launch: a high point with a clear glide towards the landing zone.
        var bestL = -Float.infinity
        for _ in 0..<1500 {
            let a = r.f(0, 2 * .pi), p = V2(cos(a), sin(a)) * r.f(850, 1500)
            let h = height(p.x, p.y)
            if ice(p) > 0.1 { continue }
            let dir = normalize(lzc - p)
            var worst: Float = 0
            for k in 1...45 {
                let d = Float(k) * 20
                let q = p + dir * d
                worst = max(worst, height(q.x, q.y) - (h + 14 - d / 5))
            }
            let score = min(h, 690) - max(0, h - 760) - worst * 8
            if score > bestL {
                bestL = score
                launch = V3(p.x, h + 20, p.y)
                launchHeading = atan2(dir.x, -dir.y)
            }
        }
        carveLaunch()
        let lp = V2(launch.x, launch.z)
        // Wind blows roughly up the launch slope, as every pilot hopes.
        let wa = r.f(-0.5, 0.5), up = normalize(lp - lzc)
        wind = V2(up.x * cos(wa) - up.y * sin(wa), up.x * sin(wa) + up.y * cos(wa)) * r.f(1.5, 3)

        let toLZ = normalize(lzc - lp), side = V2(-toLZ.y, toLZ.x)
        thermals.append(Thermal(c: lp + toLZ * 430 + side * r.f(-60, 60), radius: 85, strength: 6.5))
        for _ in 0..<600 where thermals.count < 10 {
            let a = r.f(0, 2 * .pi), p = V2(cos(a), sin(a)) * sqrt(r.f(0, 1)) * 1450
            if height(p.x, p.y) > 460 || distance(p, lzc) < 280 { continue }
            if thermals.contains(where: { distance($0.c, p) < 400 }) { continue }
            thermals.append(Thermal(c: p, radius: r.f(65, 100), strength: r.f(4.5, 7.5)))
        }

        placeGaps(&r)

        for _ in 0..<60000 where trees.count < 2600 {
            let p = V2(r.f(-1, 1), r.f(-1, 1)) * 2100
            let h = height(p.x, p.y)
            if h < 8 || h > 235 || normal(p.x, p.y).y < 0.72 { continue }
            if forest(p) < 0.46 + 0.1 * smooth(120, 235, h) || ice(p) > 0.02 || distance(p, lzc) < 175 || distance(p, lp) < 90 || nearGap(p) { continue }
            plant(Tree(pos: V3(p.x, h, p.y), h: r.f(11, 20), r: r.f(3, 5)))
        }
        for _ in 0..<400 where houses.count < 22 {
            let a = r.f(0, 2 * .pi), p = lzc + V2(cos(a), sin(a)) * r.f(190, 330)
            let h = height(p.x, p.y)
            if h < 6 || normal(p.x, p.y).y < 0.93 || nearGap(p) || houses.contains(where: { distance(V2($0.pos.x, $0.pos.z), p) < 30 }) { continue }
            houses.append((V3(p.x, h, p.y), r.f(0, 6.28), r.f(0.9, 1.4)))
        }
    }

    /// Middle of the sharp photo over launch (0) and landing (1).
    func spot(_ i: Int) -> V2 { real.map { V2($0.info.spots[i][0], $0.info.spots[i][1]) } ?? V2() }

    /// A take-off slope with room to lay out the wing and run: never flatter than 30% for the first 90 m.
    private func carveLaunch() {
        let l = V2(launch.x, launch.z), a = V2(sin(launchHeading), -cos(launchHeading)), base = height(l.x, l.y), n = cells + 1, k = Int(140 / cell), c = (l + half) / cell
        for j in max(0, Int(c.y) - k)...min(n - 1, Int(c.y) + k) { for i in max(0, Int(c.x) - k)...min(n - 1, Int(c.x) + k) {
            let d = V2(Float(i), Float(j)) * cell - half - l, along = dot(d, a), side = abs(d.x * a.y - d.y * a.x), h = hs[j * n + i]
            let w = (1 - smooth(11, 34, side)) * smooth(-34, -16, along) * (1 - smooth(90, 125, along))
            let want = along > 0 ? min(h, base - 0.30 * along) : base - along * 0.10
            hs[j * n + i] = lerp(h, want, w)
        } }
        launch.y = height(l.x, l.y) + 20
    }

    /// Fits launch, landing, air and gaps to a real place.
    private func settle(_ m: RealMap, _ r: inout RNG) {
        let n = cells + 1, f = V2(m.info.field[0], m.info.field[1]), l = V2(m.info.launch[0], m.info.launch[1])
        var h = [Float](repeating: 0, count: n * n)
        for j in 0..<n { for i in 0..<n { h[j * n + i] = m.fine[j * 2 * RealMap.n + i * 2] } }
        hs = h
        let level = height(f.x, f.y)
        // The target needs a level field under it.
        let c = (f + half) / cell, k = 13
        for j in (Int(c.y) - k)...(Int(c.y) + k) { for i in (Int(c.x) - k)...(Int(c.x) + k) {
            let d = distance(V2(Float(i), Float(j)) * cell - half, f)
            hs[j * n + i] = lerp(level, hs[j * n + i], smooth(48, 95, d))
        } }
        lz = V3(f.x, level, f.y)
        launch = V3(l.x, height(l.x, l.y) + 20, l.y)
        launchHeading = m.info.look * .pi / 180
        carveLaunch()
        lake = f + V2(9999, 0)
        if m.info.lake {                                // boats go where the open water is widest
            var best: Float = 0
            for i in 0..<900 {
                let p = V2(Float(i % 30) - 14.5, Float(i / 30) - 14.5) * 300
                var r: Float = 0
                while r < 400, (0..<12).allSatisfy({ height(p.x + cos(Float($0) * 0.524) * r, p.y + sin(Float($0) * 0.524) * r) < -2 }) { r += 25 }
                if r > best { best = r; lake = p }
            }
        }
        let ahead = V2(sin(launchHeading), -cos(launchHeading)), wa = r.f(-0.4, 0.4), w = -ahead
        wind = V2(w.x * cos(wa) - w.y * sin(wa), w.x * sin(wa) + w.y * cos(wa)) * r.f(1, 2.6)

        // Thermals rise from spurs and slopes between the valley and launch, most of them along the way down.
        let way = f - l, long = length(way), drop = launch.y - lz.y
        func place(_ p: V2, _ q: Float) { thermals.append(Thermal(c: p, radius: r.f(75, 115), strength: q)) }
        for _ in 0..<400 where thermals.isEmpty {
            let a = launchHeading + r.f(-0.9, 0.9), p = l + V2(sin(a), -cos(a)) * r.f(260, 620)
            if height(p.x, p.y) < launch.y - 40 { place(p, 6) }
        }
        for i in 0..<4000 where thermals.count < 18 {
            let u = r.f(0, 1.1), sd = V2(-way.y, way.x) / long, p = i % 3 == 0 ? V2(r.f(-1, 1), r.f(-1, 1)) * (half - 900) : l + way * u + sd * r.f(-1500, 1500)
            if max(abs(p.x), abs(p.y)) > half - 700 || distance(p, f) < 350 { continue }
            let g = height(p.x, p.y), hill = g - (height(p.x + 160, p.y) + height(p.x - 160, p.y) + height(p.x, p.y + 160) + height(p.x, p.y - 160)) / 4
            if g > launch.y - 60 || g < 1 || (hill < 4 && g > lz.y + drop * 0.12) || thermals.contains(where: { distance($0.c, p) < 520 }) { continue }
            place(p, r.f(4, 7))
        }
        // Mown approach around the target, and an open meadow in front of the launch
        let q = RealMap.step
        for j in stride(from: -RealMap.half, through: RealMap.half, by: q) { for i in stride(from: -RealMap.half, through: RealMap.half, by: q) {
            let p = V2(i, j), d = p - l, along = dot(d, ahead), side = abs(d.x * ahead.y - d.y * ahead.x)
            guard distance(p, f) < 135 || length(d) < 45 || (along > 0 && along < 220 && side < 26 + along * 0.12) else { continue }
            m.canopy[Int((j + RealMap.half) / q + 0.5) * RealMap.n + Int((i + RealMap.half) / q + 0.5)] = 0
        } }
        placeGaps(&r)
    }

    private func key(_ x: Float, _ z: Float) -> Int { Int(floor(x / 40) + 500) * 1000 + Int(floor(z / 40) + 500) }

    /// Terrain height, interpolated on the same triangles that are drawn.
    func height(_ x: Float, _ z: Float) -> Float {
        let n = cells + 1
        let u = clamp((x + half) / cell, 0, Float(cells) - 0.001)
        let v = clamp((z + half) / cell, 0, Float(cells) - 0.001)
        let i = Int(u), j = Int(v), fu = u - Float(i), fv = v - Float(j)
        let a = hs[j * n + i], b = hs[j * n + i + 1], c = hs[(j + 1) * n + i], d = hs[(j + 1) * n + i + 1]
        return fu + fv < 1 ? a + (b - a) * fu + (c - a) * fv : d + (c - d) * (1 - fu) + (b - d) * (1 - fv)
    }
    func ground(_ p: V3) -> Float { max(height(p.x, p.z), 0) }
    func normal(_ x: Float, _ z: Float) -> V3 {
        let e: Float = 10
        return normalize(V3(height(x - e, z) - height(x + e, z), 2 * e, height(x, z - e) - height(x, z + e)))
    }

    /// Vertical speed of the air: thermals plus wind deflected up (or down) slopes.
    func lift(_ p: V3, day: Float, boost: Float = 1) -> Float {
        let g = ground(p), agl = p.y - g
        var w: Float = 0
        let env = smooth(0, 60, agl) * (1 - smooth(cloudBase - 90, cloudBase, p.y)) * day
        for t in thermals {
            let d = distance(t.c, V2(p.x, p.z)) / (t.radius * boost)
            if d < 2.5 { w += t.strength * boost * env * (exp(-d * d) * 1.05 - 0.16 * exp(-(d - 1.6) * (d - 1.6) * 5)) }
        }
        let e: Float = 40
        let grad = V2(height(p.x + e, p.z) - height(p.x - e, p.z), height(p.x, p.z + e) - height(p.x, p.z - e)) / (2 * e)
        return w + clamp(dot(grad, wind) * 1.7, -1.5, 4.5) * exp(-max(agl, 0) / 110)
    }

    func plant(_ t: Tree) {
        treeGrid[key(t.pos.x, t.pos.z), default: []].append(trees.count)
        trees.append(t)
    }
    func hitsTree(_ p: V3) -> Bool {
        if let m = real { let c = m.trees(V2(p.x, p.z)); if c > 3, p.y - ground(p) < c * 0.8 { return true } }
        for dx in -1...1 {
            for dz in -1...1 {
                for i in treeGrid[key(p.x + Float(dx) * 40, p.z + Float(dz) * 40)] ?? [] {
                    let t = trees[i], up = p.y - t.pos.y
                    if up < t.h, distance(V2(t.pos.x, t.pos.z), V2(p.x, p.z)) < t.r * (1 - up / t.h) + 1 { return true }
                }
            }
        }
        return false
    }
}
