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
    /// Ground measured every metre, laid over the main grid. Drawn and landed on exactly alike.
    struct Patch {
        static let n = 1201, half: Float = 600, edge: Float = 36
        let c: V2
        var hs: [Float]
        /// Distance inside the border, negative outside.
        func inset(_ p: V2) -> Float { Patch.half - max(abs(p.x - c.x), abs(p.y - c.y)) }
    }
    private(set) var patches: [Patch] = []
    var thermals: [Thermal] = []
    var gaps: [Gap] = []
    /// Set once by growWoods.
    var woods = Woods(half: 10)
    /// Winds and thermals, set once everything stands.
    private(set) var air: Air!
    var weather = Weather.fine
    var houses: [(pos: V3, yaw: Float, s: Float)] = []
    var launch = V3()
    var launchHeading: Float = 0
    /// Every place to take off from. Most have one; Saint-Hilaire has two, as in life.
    struct Start {
        var name: String, at: V3, heading: Float
        /// The meadow in front of a take-off, kept free of trees.
        func clears(_ p: V2) -> Bool {
            let d: V2 = p - V2(at.x, at.z), a = V2(sin(heading), -cos(heading))
            let along: Float = dot(d, a), side: Float = abs(d.x * a.y - d.y * a.x)
            return length(d) < 45 || (along > 0 && along < 220 && side < 26 + along * 0.12)
        }
    }
    private(set) var starts: [Start] = []
    private(set) var start = 0
    func takeOff(from i: Int) { guard starts.indices.contains(i) else { return }; start = i; launch = starts[i].at; launchHeading = starts[i].heading }
    var lz = V3()
    var wind = V2()
    private(set) var lake = V2()

    private func hash(_ x: Int, _ y: Int, _ k: UInt64) -> Float {
        var h = UInt64(bitPattern: Int64(x)) &* 0x8DA6B343 ^ UInt64(bitPattern: Int64(y)) &* 0xD8163841 ^ (seed &+ k) &* 0xCB1AB31F
        h = (h ^ (h >> 31)) &* 0x9E3779B97F4A7C15
        h ^= h >> 29
        return Float(h & 0xFFFFFF) / Float(0xFFFFFF)
    }
    /// A fixed random number for a square, and a smooth field of them.
    func speck(_ x: Int, _ y: Int, _ k: UInt64) -> Float { hash(x, y, k) }
    func speckle(_ p: V2, _ k: UInt64) -> Float { noise(p, k) }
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
        cells = real == nil ? 1200 : 2400
        cell = 4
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
        erode(&r)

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
        shape(launchRun())
        launch.y = height(launch.x, launch.z) + 20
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

        for _ in 0..<400 where houses.count < 22 {
            let a = r.f(0, 2 * .pi), p = lzc + V2(cos(a), sin(a)) * r.f(190, 330)
            let h = height(p.x, p.y)
            if h < 6 || normal(p.x, p.y).y < 0.93 || nearGap(p) || houses.contains(where: { distance(V2($0.pos.x, $0.pos.z), p) < 30 }) { continue }
            houses.append((V3(p.x, h, p.y), r.f(0, 6.28), r.f(0.9, 1.4)))
        }
        growWoods()
        air = Air(self)
    }

    /// Middle of the sharp photo over launch (0) and landing (1).
    func spot(_ i: Int) -> V2 { real.map { V2($0.info.spots[i][0], $0.info.spots[i][1]) } ?? V2() }

    /// The run at launch: natural ground, cut down only where it is flatter than 30% in the first 90 m, with gently sloping sides.
    private func launchRun() -> (V2, Float) -> Float {
        let l = V2(launch.x, launch.z), a = V2(sin(launchHeading), -cos(launchHeading)), base = height(l.x, l.y)
        return { p, h in
            let d = p - l, along = dot(d, a), side = abs(d.x * a.y - d.y * a.x)
            if along > 190 || along < -60 || side > 160 { return h }
            // Behind the pilot, just enough even ground for the wing
            if along <= 0 { return lerp(h, base - along * 0.22, (1 - smooth(9, 26, side)) * smooth(-30, -11, along)) }
            // Cut only what is in the way; the banks rise at an easy 38%.
            let bank = max(0, side - 13), cut = base - 0.30 * along + bank * bank / (bank + 14) * 0.38
            return lerp(h, min(h, cut), (1 - smooth(90, 190, along)) * (1 - smooth(110, 160, side)))
        }
    }
    /// Applies a change to every grid that knows about the ground.
    private func shape(_ f: (V2, Float) -> Float) {
        let n = cells + 1
        for j in 0..<n { for i in 0..<n { hs[j * n + i] = f(V2(Float(i), Float(j)) * cell - half, hs[j * n + i]) } }
        for k in patches.indices { let c = patches[k].c
            for j in 0..<Patch.n { for i in 0..<Patch.n { patches[k].hs[j * Patch.n + i] = f(c - Patch.half + V2(Float(i), Float(j)), patches[k].hs[j * Patch.n + i]) } }
        }
    }

    /// Rain on the invented mountains: drops run downhill, dig gullies where they are fast and leave fans where they slow down.
    private func erode(_ r: inout RNG) {
        let n = cells + 1, k = cell
        var hold = [Float](repeating: 0, count: n * n)                      // how much each point may change
        hold.withUnsafeMutableBufferPointer { b in
            let o = b.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { j in for i in 0..<n {
                let p = V2(Float(i), Float(j)) * cell - half
                o[j * n + i] = smooth(0, 220, half - max(abs(p.x), abs(p.y))) * smooth(4, 26, hs[j * n + i]) * (1 - ice(p))
            } }
        }
        var brush: [(Int, Float)] = []
        for y in -2...2 { for x in -2...2 { let w = 2.6 - length(V2(Float(x), Float(y))); if w > 0 { brush.append((y * n + x, w)) } } }
        let sum = brush.reduce(Float(0)) { $0 + $1.1 }
        brush = brush.map { ($0.0, $0.1 / sum) }
        hs.withUnsafeMutableBufferPointer { hb in hold.withUnsafeBufferPointer { mb in brush.withUnsafeBufferPointer { bb in
            let h = hb.baseAddress!, m = mb.baseAddress!
            for _ in 0..<170_000 {
                var p = V2(r.f(4, Float(n) - 5), r.f(4, Float(n) - 5)), d = V2(), speed: Float = 1, water: Float = 1, load: Float = 0
                for _ in 0..<56 {
                    let i = Int(p.x), j = Int(p.y), u = p.x - Float(i), v = p.y - Float(j), q = j * n + i
                    let a = h[q], b = h[q + 1], c = h[q + n], e = h[q + n + 1]
                    let g = V2((b - a) * (1 - v) + (e - c) * v, (c - a) * (1 - u) + (e - b) * u) / k, was = (a * (1 - u) + b * u) * (1 - v) + (c * (1 - u) + e * u) * v
                    d = d * 0.12 - g * 0.88
                    let l = length(d); if l < 1e-4 { break }
                    d /= l
                    let to = p + d
                    if to.x < 4 || to.y < 4 || to.x > Float(n) - 5 || to.y > Float(n) - 5 { break }
                    let i2 = Int(to.x), j2 = Int(to.y), u2 = to.x - Float(i2), v2 = to.y - Float(j2), q2 = j2 * n + i2
                    let now = (h[q2] * (1 - u2) + h[q2 + 1] * u2) * (1 - v2) + (h[q2 + n] * (1 - u2) + h[q2 + n + 1] * u2) * v2, dh = now - was
                    let room = max(-dh / k, 0.01) * speed * water * 8.5
                    if load > room || dh > 0 {
                        let s = (dh > 0 ? min(dh, load) : (load - room) * 0.25) * m[q]
                        load -= s
                        h[q] += s * (1 - u) * (1 - v); h[q + 1] += s * u * (1 - v); h[q + n] += s * (1 - u) * v; h[q + n + 1] += s * u * v
                    } else {
                        let s = min((room - load) * 0.28, -dh) * m[q]
                        for (o, w) in bb { h[q + o] -= s * w }
                        load += s
                    }
                    speed = min(sqrt(max(speed * speed - dh * 0.35, 0)), 5); water *= 0.975
                    p = to
                }
            }
            // Loose ground settles: single points that stick out of their surroundings are taken down, broad shapes stay.
            for _ in 0..<3 {
                let old = UnsafeMutablePointer<Float>.allocate(capacity: n * n); old.update(from: h, count: n * n); defer { old.deallocate() }
                DispatchQueue.concurrentPerform(iterations: n - 2) { j in for i in 1..<(n - 1) {
                    let q = (j + 1) * n + i, mean = (old[q - 1] + old[q + 1] + old[q - n] + old[q + n]) * 0.17 + (old[q - n - 1] + old[q - n + 1] + old[q + n - 1] + old[q + n + 1]) * 0.08, off = abs(old[q] - mean)
                    h[q] += (mean - old[q]) * smooth(0.25, 1.8, off) * 0.85 * m[q]
                } }
            }
        } } }
    }

    /// Fits launch, landing, air and gaps to a real place.
    private func settle(_ m: RealMap, _ r: inout RNG) {
        let f = V2(m.info.field[0], m.info.field[1]), l = V2(m.info.launch[0], m.info.launch[1])
        hs = m.fine
        // The sharp patches fade into the main grid along their border
        patches = m.sharp.enumerated().map { k, s in
            var q = Patch(c: spot(k), hs: s)
            for j in 0..<Patch.n { for i in 0..<Patch.n {
                let p = q.c - Patch.half + V2(Float(i), Float(j)), w = smooth(Patch.edge + 4, Patch.edge + 54, q.inset(p))
                if w < 1 { q.hs[j * Patch.n + i] = lerp(height(p.x, p.y), q.hs[j * Patch.n + i], w) }
            } }
            return q
        }
        // The target needs a level field under it.
        let level = height(f.x, f.y)
        shape { p, h in lerp(level, h, smooth(48, 95, distance(p, f))) }
        lz = V3(f.x, level, f.y)
        let places = m.info.starts ?? [.init(name: "", pos: [l.x, l.y], look: m.info.look)]
        for s in places {
            launch = V3(s.pos[0], height(s.pos[0], s.pos[1]) + 20, s.pos[1]); launchHeading = s.look * .pi / 180
            shape(launchRun())
            launch.y = height(launch.x, launch.z) + 20
            starts.append(Start(name: s.name, at: launch, heading: launchHeading))
        }
        for i in starts.indices { starts[i].at.y = height(starts[i].at.x, starts[i].at.z) + 20 }
        takeOff(from: 0)
        // Grass, trees and shadows read the main grid: give it the sharper values where there are any
        let n = cells + 1
        for q in patches {
            let a = (q.c - Patch.half + half) / cell
            for j in max(Int(a.y), 0)...min(Int(a.y) + 301, n - 1) { for i in max(Int(a.x), 0)...min(Int(a.x) + 301, n - 1) {
                let p = V2(Float(i), Float(j)) * cell - half
                if q.inset(p) > Patch.edge { hs[j * n + i] = height(p.x, p.y) }
            } }
        }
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
        var facing = V2()
        for s in starts { facing += V2(sin(s.heading), -cos(s.heading)) }
        let ahead = normalize(facing), wa = r.f(-0.4, 0.4), w = -ahead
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
            let p = V2(i, j)
            guard distance(p, f) < 135 || starts.contains(where: { $0.clears(p) }) else { continue }
            m.canopy[Int((j + RealMap.half) / q + 0.5) * RealMap.n + Int((i + RealMap.half) / q + 0.5)] = 0
        } }
        placeGaps(&r)
        growWoods()
        m.raise(height)
        air = Air(self)
    }

    /// Terrain height, interpolated on the same triangles that are drawn.
    func height(_ x: Float, _ z: Float) -> Float {
        for q in patches where abs(x - q.c.x) < Patch.half - 0.01 && abs(z - q.c.y) < Patch.half - 0.01 {
            return World.tent(q.hs, Patch.n - 1, x - q.c.x + Patch.half, z - q.c.y + Patch.half)
        }
        return World.tent(hs, cells, (x + half) / cell, (z + half) / cell)
    }
    /// Height on a square grid, each square split into two triangles.
    @inline(__always) private static func tent(_ hs: [Float], _ cells: Int, _ x: Float, _ z: Float) -> Float {
        let n = cells + 1, u = clamp(x, 0, Float(cells) - 0.001), v = clamp(z, 0, Float(cells) - 0.001)
        let i = Int(u), j = Int(v), fu = u - Float(i), fv = v - Float(j)
        let a = hs[j * n + i], b = hs[j * n + i + 1], c = hs[(j + 1) * n + i], d = hs[(j + 1) * n + i + 1]
        return fu + fv < 1 ? a + (b - a) * fu + (c - a) * fv : d + (c - d) * (1 - fu) + (b - d) * (1 - fv)
    }
    func ground(_ p: V3) -> Float { max(height(p.x, p.z), 0) }
    func normal(_ x: Float, _ z: Float) -> V3 {
        let e: Float = 10
        return normalize(V3(height(x - e, z) - height(x + e, z), 2 * e, height(x, z - e) - height(x, z + e)))
    }

    /// Altitude of the roof over a point, in towns and in the invented village.
    func roof(_ p: V2) -> Float? {
        if let m = real { return m.roof(p) }
        for (i, h) in houses.enumerated() {
            let d = p - V2(h.pos.x, h.pos.z)
            if length_squared(d) > 480 { continue }
            let s = i == 0 ? 1.1 : h.s, c = cos(h.yaw), n = sin(h.yaw), q = V2(d.x * c - d.y * n, d.x * n + d.y * c) / s
            if i == 0 {
                if abs(q.x) < 2.7, q.y > -11.2, q.y < -5.8 { return h.pos.y + 30 * s }
                if abs(q.x) < 4.7, q.y > -6.2, q.y < 12.2 { return h.pos.y + 12 * s }
            } else if abs(q.x) < 6.3, abs(q.y) < 5.2 { return h.pos.y + (9.4 - abs(q.y) * 0.65) * s }
        }
        return nil
    }
    func hitsTree(_ p: V3) -> Bool { woods.hit(p) }
}
