import Foundation
import simd

/// Something to fly through: a gate of two inflatable race pylons, or the space between two groups of tall trees.
struct Gap {
    enum Kind: CaseIterable { case gate, trees }
    var kind: Kind
    /// Middle of the opening, and the level direction that leads through it (either way counts).
    var pos: V3, dir: V2
    var half: Float, lo: Float, hi: Float
    var gold: Bool, done = false
    /// A pylon was knocked over: the gate is lost.
    var fallen = false
    /// Centre lines and radii of the pylons.
    var paths: [[(c: V3, r: Float)]] = []
    var flags: [V3] = []
    var across: V2 { V2(-dir.y, dir.x) }

    /// Did a step from a to b go through the opening?
    func crossed(_ a: V3, _ b: V3, over: Float) -> Bool {
        let u = V2(a.x - pos.x, a.z - pos.z), v = V2(b.x - pos.x, b.z - pos.z), da = dot(u, dir), db = dot(v, dir)
        guard da * db <= 0, da != db else { return false }
        let q = simd_mix(u, v, V2(repeating: da / (da - db))), y = lerp(a.y, b.y, da / (da - db))
        return abs(dot(q, across)) < half + 2 && y > lo - 5 && y < hi + over
    }
}

extension World {
    /// The gate whose pylon a point touches.
    func pylon(at p: V3, margin: Float) -> Int? { gaps.indices.first { hitsRock(p, margin: margin, in: gaps[$0]) } }
    /// Is a point inside (or within `margin` of) any pylon?
    func hitsRock(_ p: V3, margin: Float = 0) -> Bool { gaps.contains { hitsRock(p, margin: margin, in: $0) } }
    private func hitsRock(_ p: V3, margin: Float, in g: Gap) -> Bool {
        if distance_squared(V2(g.pos.x, g.pos.z), V2(p.x, p.z)) < 6400 {
            for path in g.paths {
                for i in 0..<(path.count - 1) {
                    let a = path[i], b = path[i + 1], d = b.c - a.c, t = clamp(dot(p - a.c, d) / max(length_squared(d), 1e-4), 0, 1)
                    if distance(p, a.c + d * t) < lerp(a.r, b.r, t) * 0.92 + margin { return true }
                }
            }
        }
        return false
    }

    /// How freely the wing can glide in and out along `dir`: the smallest height to spare over the terrain.
    private func clearance(_ c: V3, _ dir: V2, fromLaunch: Bool) -> Float {
        var m = Float.infinity
        for k in 1...9 {
            let d = Float(k) * 28, q = dir * d
            if !fromLaunch || d < distance(V2(c.x, c.z), V2(launch.x, launch.z)) - 60 { m = min(m, c.y + d / (fromLaunch ? 8.8 : 11) - (fromLaunch ? 7 : 13) - max(height(c.x - q.x, c.z - q.y), 0)) }
            m = min(m, c.y - d / 7.5 + 4 - max(height(c.x + q.x, c.z + q.y), 0))
        }
        return m
    }

    /// Builds one gap at p if the terrain allows it.
    private func gap(_ kind: Gap.Kind, _ p: V2, half: Float, tall: Float, via: Float? = nil, dirs: [V2], gold: Bool, _ r: inout RNG) -> Gap? {
        let bed = height(p.x, p.y), wet = bed < 0
        if wet || ice(p) > 0.4 { return nil }
        if kind == .trees && (bed < 8 || bed > (real == nil ? 260 : 1700 - seaLevel) || normal(p.x, p.y).y < 0.8) { return nil }
        // The gondola runs beside the line from the field to launch.
        let l = V2(launch.x, launch.z), z = V2(lz.x, lz.z), up = normalize(l - z), sd = V2(-up.y, up.x)
        let along = dot(p - z, up), beside = dot(p - z, sd)
        if let m = real {
            if max(abs(p.x), abs(p.y)) > self.half - 500 || m.roof(p) > 0 { return nil }
            for c in m.info.cables { for i in stride(from: 0, to: c.pts.count - 3, by: 2) {
                let a = V2(c.pts[i], c.pts[i + 1]), v = V2(c.pts[i + 2], c.pts[i + 3]) - a, t = clamp(dot(p - a, v) / max(length_squared(v), 1), 0, 1)
                if distance(p, a + v * t) < half + 40 { return nil }
            } }
            for k in -3...3 { for s in -3...3 where m.roof(p + V2(Float(k), Float(s)) * 26) > 0 { return nil } }
        } else if along > 120, along < distance(l, z) + 60, abs(beside - 92) < half + 32 { return nil }
        if distance(p, z) < 260 || distance(p, l) < 130 { return nil }
        if gaps.contains(where: { distance(V2($0.pos.x, $0.pos.z), p) < (real == nil ? 230 : 330) }) { return nil }

        var best: (d: V2, m: Float, lo: Float)?
        for d in dirs {
            let ac = V2(-d.y, d.x), hs = [-1, -0.5, 0, 0.5, 1].map { (k: Float) -> Float in let q = p + ac * (k * half); return max(height(q.x, q.y), 0) }
            let feet = [-1, 1].map { (k: Float) -> Float in let q = p + ac * (k * (half + 10)); return height(q.x, q.y) }
            let lo = hs.max()!
            if lo - hs.min()! > (via == nil ? 24 : 45) || max(feet[0], feet[1]) > lo + (via == nil ? 22 : 40) || min(feet[0], feet[1]) < lo - (via == nil ? 45 : 80) { continue }
            if let v = via, v < lo + 9 || v > lo + tall - 8 { continue }
            let m = clearance(V3(p.x, via ?? lo + tall / 2, p.y), d, fromLaunch: via != nil)
            if m > 0, m > best?.m ?? 0 { best = (d, m, lo) }
        }
        guard let (d, _, lo) = best else { return nil }
        let ac = V2(-d.y, d.x), A = V3(ac.x, 0, ac.y), D = V3(d.x, 0, d.y)
        var g = Gap(kind: kind, pos: V3(p.x, via ?? lo + tall / 2, p.y), dir: d, half: half, lo: lo, hi: lo + tall, gold: gold)
        switch kind {
        case .gate:
            for s: Float in [-1, 1] {
                let q = p + ac * (s * (half + 2.4)), h = height(q.x, q.y), top = lo + tall
                if top - h > 62 || h > lo + 9 { return nil }                     // no pylon is that tall, or that short
                g.paths.append([(V3(q.x, h - 1, q.y), 2.3), (V3(q.x, top, q.y), 0.75)])
            }
        case .trees:
            for s: Float in [-1, 1] {
                for k in 0..<3 {
                    let q = p + ac * (s * (half + 6.5 + (k == 0 ? 0 : 5))) + d * (k == 0 ? 0 : k == 1 ? 9 : -9), h = max(height(q.x, q.y), 0), H = tall * (k == 0 ? 1.12 : r.f(0.75, 0.95))
                    plant(Tree(pos: V3(q.x, h - 0.5, q.y), h: H, r: 6.5))
                    if k == 0 { g.flags.append(V3(q.x, h + H * 1.03, q.y)) }
                }
            }
        }
        // The straight way through must be open for the whole wing, with room to spare.
        for k in -8...8 { for s: Float in [-10, -5, 0, 5, 10] { for h: Float in [-6, 0, 9] {
            let q = g.pos + D * (Float(k) * 5) + A * (s * half / 18) + V3(0, h, 0)
            if hitsRock(q, margin: 1.5, in: g) { return nil }
        } } }
        return g
    }

    /// Twelve gaps: three on the way out from launch, two narrow golden ones up high, the rest around the valley.
    func placeGaps(_ r: inout RNG) {
        let l = V2(launch.x, launch.z), z = V2(lz.x, lz.z), out = atan2(z.y - l.y, z.x - l.x)
        let all = (0..<8).map { V2(cos(Float($0) * .pi / 8), sin(Float($0) * .pi / 8)) }.flatMap { [$0, -$0] }
        // On the way out: where the natural glide passes low enough for a pylon to reach.
        for band in 0..<3 {
            for _ in 0..<5000 {
                let a = out + r.f(-1, 1) * (band == 0 ? 1.35 : 0.8), d = r.f(0, 1) * 330 + 140 + Float(band) * 250, v = V2(cos(a), sin(a)), p = l + v * d
                let y = launch.y - 6 - d / 8.8, over = y - ground(V3(p.x, 0, p.y))
                if over < 11 || over > 34 { continue }
                if let g = gap(.gate, p, half: 21, tall: over + r.f(12, 16), via: y, dirs: [v], gold: false, &r) { gaps.append(g); break }
            }
        }
        if real != nil {
            // Along the way down to the field, at every height; the narrow golden ones near the top.
            let way = z - l, sd = normalize(V2(-way.y, way.x))
            for i in 0..<9000 where gaps.count < 14 {
                let gold = gaps.filter(\.gold).count < 2 && i < 3000
                let p = l + way * (gold ? r.f(0.05, 0.45) : r.f(0.05, 0.95)) + sd * r.f(-1, 1) * (gold ? 700 : 1100), kind = r.f(0, 1) < 0.62 ? Gap.Kind.gate : .trees
                let tall: Float = kind == .trees ? r.f(34, 40) : r.f(32, 44)
                if gold && kind == .trees { continue }
                if let g = gap(kind, p, half: gold ? 14.5 : kind == .trees ? 16 : 18, tall: tall, dirs: all, gold: gold, &r) { gaps.append(g) }
            }
            // No trees in the openings
            if let m = real { for g in gaps { let c = (V2(g.pos.x, g.pos.z) + half) / RealMap.step
                for j in (Int(c.y) - 24)...(Int(c.y) + 24) { for i in (Int(c.x) - 24)...(Int(c.x) + 24) where nearGap(V2(Float(i), Float(j)) * RealMap.step - half) { m.canopy[j * RealMap.n + i] = 0 } }
            } }
            return
        }
        for _ in 0..<3000 where gaps.filter(\.gold).count < 2 {
            let a = r.f(0, 2 * .pi), p = V2(cos(a), sin(a)) * r.f(300, 1350), h = height(p.x, p.y)
            if h < 330 || h > 720 { continue }
            if let g = gap(.gate, p, half: 14.5, tall: r.f(34, 44), dirs: all, gold: true, &r) { gaps.append(g) }
        }
        // Half of the rest stand within reach of a thermal, so there is always a way back up.
        for i in 0..<5000 where gaps.count < 12 {
            var p = V2()
            let a = r.f(0, 2 * .pi)
            if i % 2 == 0 { let t = thermals[Int(r.next() % UInt64(thermals.count))]; p = t.c + V2(cos(a), sin(a)) * r.f(120, 260) } else { p = V2(cos(a), sin(a)) * r.f(260, 1150) }
            if length(p) > 1250 { continue }
            let kind = r.f(0, 1) < 0.62 ? Gap.Kind.gate : .trees
            let tall: Float = kind == .trees ? r.f(34, 40) : r.f(32, 44)
            if let g = gap(kind, p, half: kind == .trees ? 16 : 18, tall: tall, dirs: all, gold: false, &r) { gaps.append(g) }
        }
    }
    /// Keeps the opening and its approach free of trees and houses.
    func nearGap(_ p: V2) -> Bool {
        gaps.contains { let q = p - V2($0.pos.x, $0.pos.z), a = abs(dot(q, $0.dir)), s = abs(dot(q, $0.across)); return (a < 70 && s < $0.half + 4) || (a < 22 && s < $0.half + 26) }
    }
}
