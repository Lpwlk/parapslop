import Foundation
import Metal
import SceneKit
import simd

/// Every tree of a world, at most one per square of 20 m. What you see is what you can hit: the shaders and the
/// collisions read this same list.
struct Woods {
    enum Kind: Int { case spruce, fir, larch, pine, beech, birch, oak, rowan }
    /// Where the crown starts and how wide it gets, as shares of the tree's height.
    static let bottom: [Float] = [0.05, 0.04, 0.12, 0.46, 0.22, 0.26, 0.18, 0.26]
    static let wide: [Float] = [0.165, 0.195, 0.17, 0.20, 0.29, 0.19, 0.35, 0.26]
    static let cell: Float = 20
    let n: Int, half: Float
    /// x: place in the square (packed), y: ground, z: height (0: no tree), w: kind plus a random number below 1.
    private(set) var list: [SIMD4<Float>]
    private(set) var count = 0

    init(half: Float) { self.half = half; n = Int(half * 2 / Woods.cell); list = [SIMD4<Float>](repeating: SIMD4(), count: n * n) }

    static func pack(_ d: V2) -> Float { (clamp(d.y, 0, 19.9) * 12).rounded(.down) + clamp(d.x / 20, 0, 0.995) }
    static func unpack(_ x: Float) -> V2 { V2((x - floor(x)) * 20, floor(x) / 12) }

    /// Fills the squares in parallel. `f` gives position, height, kind and a random number, or nil for an empty square.
    mutating func fill(_ f: (Int, Int, V2) -> (p: V2, y: Float, h: Float, kind: Kind, rnd: Float)?) {
        let n = self.n, half = self.half
        list.withUnsafeMutableBufferPointer { b in
            let o = b.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { j in for i in 0..<n {
                let a = V2(Float(i), Float(j)) * Woods.cell - half
                if let t = f(i, j, a) { o[j * n + i] = SIMD4(Woods.pack(t.p - a), t.y, t.h, Float(t.kind.rawValue) + clamp(t.rnd, 0, 0.99)) }
            } }
        }
        count = list.reduce(0) { $0 + ($1.z > 0 ? 1 : 0) }
    }
    /// Crown radius at a height above the ground.
    private static func reach(_ t: SIMD4<Float>, _ up: Float) -> Float {
        let k = Int(t.w), u = (up / t.z - bottom[k]) / (1 - bottom[k])
        if u < 0 || u > 1 { return up < t.z && up > -2 ? 0.02 * t.z : 0 }
        return wide[k] * t.z * (k < 3 ? pow(1 - u, 0.8) : sqrt(max(0, 1 - pow(2 * u - 1, 2))))
    }
    private func near(_ p: V2, _ f: (SIMD4<Float>, Float) -> Bool) -> Bool {
        let c = (p + half) / Woods.cell, i = Int(floor(c.x)), j = Int(floor(c.y))
        for b in max(j - 1, 0)...max(min(j + 1, n - 1), max(j - 1, 0)) where b < n { for a in max(i - 1, 0)...max(min(i + 1, n - 1), max(i - 1, 0)) where a < n {
            let t = list[b * n + a]
            if t.z > 0, f(t, distance(p, V2(Float(a), Float(b)) * Woods.cell - half + Woods.unpack(t.x))) { return true }
        } }
        return false
    }
    func hit(_ p: V3, margin: Float = 0.5) -> Bool {
        near(V2(p.x, p.z)) { t, d in let up = p.y - t.y; return up < t.z && up > -3 && d < Woods.reach(t, up) * 0.85 + margin }
    }
    /// Height of the crown above a point, 0 where there is none.
    func top(_ p: V2) -> Float {
        var h: Float = 0
        _ = near(p) { t, d in if d < Woods.wide[Int(t.w)] * t.z { h = max(h, t.z) }; return false }
        return h
    }
}

extension World {
    /// Decides where trees stand, once launch, landing and gaps are known.
    func growWoods() {
        var w = Woods(half: half)
        let lp = V2(launch.x, launch.z), field = V2(lz.x, lz.z)
        func kind(_ alt: Float, _ p: V2, _ a: Float, _ b: Float) -> Woods.Kind {
            // Groups of the same kind, as in real woods
            let patch = clamp(speckle(p / 130, 140) * 0.75 + a * 0.35, 0, 1), high = smooth(650, 1350, alt + (patch - 0.5) * 300)
            if b < high { return alt > 1650 ? (patch < 0.45 ? .larch : patch < 0.72 ? .pine : .spruce) : patch < 0.55 ? .spruce : patch < 0.80 ? .fir : patch < 0.9 ? .larch : .pine }
            return patch < 0.45 ? .beech : patch < 0.62 ? .oak : patch < 0.80 ? .birch : patch < 0.88 ? .rowan : .beech
        }
        w.fill { i, j, a in
            let r0 = speck(i, j, 150), r1 = speck(i, j, 151), r2 = speck(i, j, 152), r3 = speck(i, j, 153)
            if let m = real {
                // On the tallest measured treetop of the square
                var best: (UInt8, V2) = (0, a)
                for y in 0..<5 { for x in 0..<5 {
                    let p = a + V2(Float(x), Float(y)) * RealMap.step, q = (p + RealMap.half) / RealMap.step, k = Int(q.y + 0.5) * RealMap.n + Int(q.x + 0.5)
                    if m.canopy[k] > best.0 { best = (m.canopy[k], p) }
                } }
                let h = Float(best.0) / 5
                if h < 4.5 || r3 > 0.88 { return nil }
                let p = best.1 + V2(r0, r1) * 2, y = height(p.x, p.y)
                return y < 0 ? nil : (p, y - 0.3, min(h, 36) * (0.9 + 0.15 * r2), kind(y + seaLevel, p, r1, r2), r0)
            }
            let p = a + V2(r0, r1) * 19, h = height(p.x, p.y)
            if h < 8 || h > 235 || length(p) > 2150 || normal(p.x, p.y).y < 0.72 { return nil }
            if forest(p) < 0.47 + 0.1 * smooth(120, 235, h) + 0.10 * r2 || ice(p) > 0.02 || distance(p, field) < 175 || distance(p, lp) < 90 || nearGap(p) { return nil }
            if houses.contains(where: { distance(V2($0.pos.x, $0.pos.z), p) < 16 }) { return nil }
            return r3 > 0.55 ? nil : (p, h - 0.3, 12 + 12 * r3 + 5 * r2, kind(560 + h * 5, p, r1, r2), r0)
        }
        woods = w
    }
}

extension Look {
    /// Trees standing in a chunk of squares. Each node is one chunk, so the ones out of view cost nothing; the vertex shader reads
    /// the list of trees and builds spruce, fir, larch, pine, beech, birch, oak and rowan out of branches and leaf sprays.
    enum TreeDetail { case close, middle, distant, shadow }

    private static func treeVertex(_ w: World, _ d: TreeDetail, cards: Int, from: Float, to: Float) -> String {
        func list(_ a: [Float]) -> String { a.map { "\($0)" }.joined(separator: ", ") }
        let real = w.real != nil
        return """
    #pragma arguments
    texture2d<float, access::sample> woodT;
    texture2d<float, access::sample> litT;
    \(real ? "texture2d<float, access::sample> photoT;" : "")
    texture2d<float, access::sample> standT;
    texture2d<float, access::sample> openT;
    float3 eye;
    float treeReach;
    float treeShade;
    #pragma varyings
    float3 leafC;
    float4 leafU;
    float3 leafN;
    #pragma declaration
    float th1(float n) { return fract(sin(n * 12.9898) * 43758.5453); }
    #pragma body
    constexpr sampler cs(filter::linear, address::clamp_to_edge);
    float3 in0 = _geometry.position.xyz;                                  // square inside the chunk, and which piece of the tree
    float2 uvw = _geometry.texcoords[0];
    float3 org = scn_node.modelTransform[3].xyz;
    int2 sq = int2(round((org.xz + \(w.half)) / 20.0)) + int2(in0.xy);
    bool on = sq.x >= 0 && sq.y >= 0 && sq.x < \(w.woods.n) && sq.y < \(w.woods.n);
    float4 tr = on ? woodT.read(uint2(max(sq, int2(0)))) : float4(0.0);
    float tall = tr.z, rnd = fract(tr.w), s1 = fract(rnd * 17.31), s2 = fract(rnd * 91.7), s3 = fract(rnd * 311.9);
    int kind = int(tr.w);
    float2 at = float2(sq) * 20.0 - \(w.half) + float2(fract(tr.x) * 20.0, floor(tr.x) / 12.0);
    float3 base = float3(at.x, tr.y, at.y), mid = base + float3(0.0, tall * 0.5, 0.0);
    float dist = distance(mid, eye), swap = 1.0 + (s2 - 0.5) * 0.12;
    on = on && tall > 0.0 && dist >= \(from) * swap * treeReach && dist < \(to) * swap * treeReach;
    float bot[8] = {\(list(Woods.bottom))}, wid[8] = {\(list(Woods.wide))};
    float bottom = bot[kind], wide = wid[kind] * (0.88 + 0.28 * s1);
    bool cone = kind < 3;
    float3 cols[8] = {\([0x2B4A2C, 0x2C4C3E, 0x74913C, 0x3E5B36, 0x4E7A2E, 0x7FA045, 0x4A6B2A, 0x688C34].map { lin($0) }.joined(separator: ", "))};
    float3 col = cols[kind] * (0.80 + 0.42 * s3);
    if (kind == 2 && s1 > 0.72) { col = \(lin(0xA98A34)); }                     // a few larches have turned
    col.r *= 0.92 + 0.2 * s2;
    \(real ? "float3 ph = photoT.sample(cs, at / \(w.half * 2) + 0.5, level(2.0)).rgb; col = mix(col, min(ph * 1.25, float3(0.30, 0.34, 0.20)), 0.38);" : "")
    // Whole stands differ: older and darker here, fresher there
    constexpr sampler ws(filter::linear, address::repeat);
    float2 stand = float2(standT.sample(ws, at / 310.0, level(0.0)).r, standT.sample(ws, at / 74.0 + 0.4, level(0.0)).g) - float2(0.5, 0.4);
    col *= (0.84 + stand.x * 0.70 + stand.y * 0.45) * float3(1.0 + stand.x * 0.35, 1.0, 1.0 - stand.x * 0.30);
    float openSky = openT.sample(cs, at / \(w.half * 2) + 0.5, level(0.0)).a;
    float lit = litT.sample(cs, at / \(w.half * 2) + 0.5, level(0.0)).r;
    float3 light = mix(float3(0.34, 0.40, 0.52), float3(1.0), mix(1.0, lit, smoothstep(treeShade * 0.636, treeShade * 1.09, dist)));
    float piece = in0.z, turn = rnd * 6.283, tm = scn_frame.time;
    float3 P = float3(0.0), N = float3(0.0, 1.0, 0.0); float shade = 1.0, mode = 0.0;
    float2 leanTo = (float2(s1, s3) - 0.5) * 0.10;
    \(d == .distant ? """
    // A single card facing the camera, seen as a cone from the side and as a round crown from above
    float3 dir = normalize(mid - eye), side = normalize(cross(dir, float3(0.0, 1.0, 0.001))), rise = cross(side, dir);
    float flat = abs(rise.y), hh = 0.5 * tall * (1.0 - bottom * 0.6) * flat + wide * tall * (1.0 - flat), ww = wide * tall * 1.12;
    P = float3(0.0, 0.5 + bottom * 0.25, 0.0) * tall + side * uvw.x * ww + rise * (uvw.y * 2.0 - 1.0) * hh;
    N = normalize(side * uvw.x * 0.9 + rise * (uvw.y * 1.6 - 0.55) - dir * 0.45 + float3(0.0, 0.35, 0.0));
    mode = cone ? 3.0 + min(1.0 - flat, 0.95) : 4.5; shade = 0.50 + 0.62 * uvw.y;
    leanTo = float2(0.0);
    """ : d == .shadow ? """
    float ring = uvw.y, a = uvw.x * 6.2832;
    float y = mix(bottom, 1.0, ring), r = wide * (cone ? pow(max(1.0 - ring, 0.0), 0.8) : sqrt(max(1.0 - pow(2.0 * ring - 1.0, 2.0), 0.0))) * 0.9;
    P = float3(cos(a) * r, y, sin(a) * r) * tall;
    """ : """
    if (piece < 0.0) {
        // Trunk (-1) and six limbs (-2 to -7)
        float a = uvw.x * 6.2832, thick = (kind == 6 ? 0.026 : 0.017) * tall;
        float3 bark = kind == 5 ? float3(0.62, 0.60, 0.55) : kind == 3 || kind == 2 ? \(lin(0x7A5540)) : \(lin(0x5B4A3C));
        if (piece > -1.5) {
            float up = uvw.y * (cone ? 0.96 : 0.72), flare = 1.0 + 0.9 * exp(-up * 30.0);
            P = float3(cos(a) * thick * flare * (1.0 - up * 0.93), up * tall - 0.5 * step(uvw.y, 0.001), sin(a) * thick * flare * (1.0 - up * 0.93));
            N = float3(cos(a), 0.0, sin(a)); shade = 0.55 + 0.45 * smoothstep(0.0, 0.2, up);
        } else if (!cone) {
            float k = -piece - 2.0, b = turn + k * 2.399, from_ = mix(bottom * 0.75, 0.62, k / 6.0), out_ = wide * (0.62 - 0.05 * k), to_ = from_ + 0.14 + 0.05 * k;
            float3 A = float3(0.0, from_, 0.0) * tall, B = float3(cos(b) * out_, to_, sin(b) * out_) * tall, ax = normalize(B - A), e1 = normalize(cross(ax, float3(0.1, 1.0, 0.0))), e2 = cross(ax, e1);
            float3 rr = e1 * cos(a) + e2 * sin(a);
            P = mix(A, B, uvw.y) + rr * thick * 0.42 * (1.0 - 0.75 * uvw.y); N = rr; shade = 0.6;
        }
        col = bark; mode = 0.0;
    } else {
        float h1 = th1(piece * 1.37 + rnd * 53.0), h2 = th1(piece * 2.11 + rnd * 17.0), h3 = th1(piece * 3.7 + rnd * 29.0), t = (piece + 0.5) / \(cards).0;
        float across = uvw.x, along = uvw.y;
        if (cone) {
            // Boughs spiral up the trunk: more and longer ones below, drooping, the top ones reaching up
            float u = 1.0 - sqrt(1.0 - t * 0.995), a = turn + piece * 2.39996 + (h1 - 0.5) * 0.5;
            float reach = wide * pow(1.0 - u, 0.82) * (0.74 + 0.42 * h2) + 0.012, y0 = bottom + u * (0.985 - bottom);
            float droop = mix(0.62, -0.55, smoothstep(0.0, 1.0, u)) * (kind == 2 ? 0.55 : 1.0) + (h3 - 0.5) * 0.3;
            float2 rd = float2(cos(a), sin(a)), tg = float2(-rd.y, rd.x);
            float wdt = reach * \(d == .close ? 0.40 : 0.95) + 0.006;
            float y = y0 + reach * (0.18 - droop * along + 0.30 * along * along * step(0.0, droop));
            bool hang = fract(piece * 0.5) > 0.25;
            float2 xz = rd * reach * along + (hang ? float2(0.0) : tg * across * wdt);
            y -= hang ? (across * 0.5 + 0.35) * wdt * 1.25 : abs(across) * wdt * 0.35;
            P = float3(xz.x, y, xz.y) * tall;
            N = normalize(float3(rd.x, 0.55 + 0.6 * u, rd.y) + float3(tg.x, 0.0, tg.y) * across * 0.6 + (float3(h1, h2, h3) - 0.5) * 0.5);
            shade = (0.30 + 0.78 * along) * (0.62 + 0.48 * u) * (0.82 + 0.36 * h3); mode = 1.0;
        } else {
            // Seven rounded masses of foliage around the limbs, each a cloud of leaf sprays
            float lobe = fmod(piece, 7.0), lb = turn + lobe * 2.399, lh = th1(lobe * 5.3 + rnd * 41.0), hi = (lobe + 0.5) / 7.0;
            float cy = mix(bottom + 0.16, 0.86, hi), rim = sqrt(max(0.05, 1.0 - pow(2.0 * (cy - bottom) / (1.0 - bottom) - 1.0, 2.0)));
            float lr = wide * (0.50 + 0.22 * lh) * (kind == 3 ? 0.9 : 1.0);
            float3 lc = float3(cos(lb) * wide * 0.56 * rim, cy, sin(lb) * wide * 0.56 * rim);
            float k = floor(piece / 7.0) + 0.5, cz = 1.0 - 2.0 * k / (\(cards).0 / 7.0), ph_ = k * 2.39996 + lobe;
            float3 dn = normalize(float3(cos(ph_) * sqrt(max(1.0 - cz * cz, 0.0)), cz, sin(ph_) * sqrt(max(1.0 - cz * cz, 0.0))) + float3(0.0, 0.18, 0.0));
            float3 c0 = lc + dn * lr * (0.72 + 0.38 * h1) * float3(1.0, kind == 3 ? 0.50 : kind == 5 ? 1.15 : 0.85, 1.0);
            float3 e1 = normalize(cross(dn, float3(h1 - 0.5, h2 - 0.5, h3 - 0.5) + float3(0.01, 0.6, 0.0))), e2 = cross(dn, e1);
            // Sprays do not lie flat on the crown: they stick out at all angles
            e2 = normalize(e2 + dn * (h3 - 0.5) * 1.5);
            float sz = lr * \(d == .close ? 0.36 : 0.86) * (0.75 + 0.5 * h2);
            P = (c0 + e1 * across * sz + e2 * (along * 2.0 - 1.0) * sz) * tall;
            float3 whole = normalize(c0 - float3(0.0, mix(bottom, 1.0, 0.42), 0.0));
            N = normalize(dn * 0.7 + whole * 0.9 + float3(0.0, 0.25, 0.0) + (float3(h2, h3, h1) - 0.5) * 0.5);
            shade = (0.42 + 0.62 * smoothstep(-0.7, 0.9, dn.y + whole.y * 0.6)) * (0.80 + 0.38 * h2); mode = 2.0;
            if (kind == 7 && h1 > 0.86) { col = mix(col, \(lin(0xB4442A)), 0.6); }
        }
    }
    """)
    float bendy = P.y / max(tall, 1.0);
    P.xz += leanTo * P.y * bendy + float2(0.8, 0.5) * sin(tm * (0.9 + s1) + rnd * 30.0) * 0.010 * tall * bendy * bendy;
    if (mode > 0.5 && mode < 2.5) { P += N * sin(tm * 3.1 + piece * 1.7) * 0.012; }
    _geometry.position = float4(on ? base + P - org : float3(0.0, -9000.0, 0.0), 1.0);
    _geometry.normal = N;
    // Neighbours and the crown itself keep the sky off the lower branches
    float upTree = clamp(P.y / max(tall, 1.0), 0.0, 1.0);
    shade *= mix(mix(0.42, 0.86, openSky), 1.06, smoothstep(0.05, 0.85, upTree));
    out.leafC = col * shade * light;
    out.leafU = float4(uvw, mode, piece * 0.137 + rnd * 7.0);
    out.leafN = N;
    """
    }

    private static func treeSurface(_ d: TreeDetail) -> String { """
    #pragma arguments
    texture2d<float, access::sample> noiseT;
    \(lightArgs)
    #pragma varyings
    float3 leafC;
    float4 leafU;
    float3 leafN;
    #pragma body
    constexpr sampler rs(filter::linear, mip_filter::linear, address::repeat);
    float4 lu = in.leafU; float md = lu.z, ax = abs(lu.x), ln = lu.y;
    float3 lc = in.leafC;
    float2 off = float2(fract(lu.w), fract(lu.w * 3.7));
    float3 rag = float3(0.0);
    if (md > 0.5) {
        if (md < 1.5) {
            // Needled bough: side twigs swept forward from a stem, thinning towards the tip
            float twig = fract(ln * \(d == .close ? "9.0" : "5.0") - ax * 1.4 + off.x), edge = (1.0 - 0.72 * ln) * (0.62 + 0.38 * sin(ln * 3.14159));
            float n = noiseT.sample(rs, float2(lu.x * 0.30, ln * 0.55) + off).b;
            float gone = max(smoothstep(0.42, 0.62, twig) * smoothstep(0.10, 0.35, ax), smoothstep(edge * 0.85, edge, ax + (n - 0.5) * 0.35));
            if (gone > 0.5) { discard_fragment(); }
            lc *= 0.70 + 0.62 * n + 0.20 * smoothstep(0.3, 0.0, ax);
        } else if (md < 2.5) {
            // Spray of leaves: a ragged cluster cut out of cell noise
            float2 q = float2(lu.x, ln * 2.0 - 1.0); float r = length(q);
            float4 n = noiseT.sample(rs, q * 0.20 + off), m = noiseT.sample(rs, q * 0.46 + off.yx);
            float keep = 1.02 - r + (n.g - 0.45) * 0.9 - (1.0 - smoothstep(0.02, 0.16, m.a)) * 0.75;
            if (keep < 0.22) { discard_fragment(); }
            // Leaves and gaps between them, down to the size of a twig
            float4 k = noiseT.sample(rs, q * 1.15 + off);
            lc *= (0.62 + 0.55 * m.r + 0.35 * n.b) * (0.58 + 0.62 * k.b + 0.34 * k.g);
            rag = (float3(m.r, k.r, n.r) - 0.5) * 1.5;
        } else {
            // Far away: the outline of a whole tree
            float n = noiseT.sample(rs, float2(lu.x * 0.35, ln * 0.6) + off).g, f = noiseT.sample(rs, float2(lu.x, ln * 1.7) * 0.9 + off).b, top = fract(md);
            float2 q = float2(lu.x, ln * 2.0 - 1.0);
            float w = md < 4.0 ? mix((1.0 - ln) * (0.80 + 0.32 * fract(ln * 6.0 + off.x)) + 0.03, sqrt(max(1.0 - q.y * q.y, 0.0)), top) : sqrt(max(1.0 - pow(abs(q.y), 2.4), 0.0));
            // Crowns are heaps of foliage: a broken outline, clumps with lit tops and dark gaps, light above and shade below
            float4 heap = noiseT.sample(rs, float2(lu.x * 0.21, ln * 0.34) + off.yx), leaf = noiseT.sample(rs, float2(lu.x, ln * 1.6) * 0.52 + off);
            float bulk = smoothstep(0.02, 0.42, heap.a), spread = md < 4.0 ? 0.62 + 0.62 * n : 0.50 + 0.34 * n + 0.34 * bulk;
            if (ax > w * spread || (bulk < 0.22 && leaf.g > 0.52 && ax > w * 0.42)) { discard_fragment(); }
            lc *= (0.42 + 0.72 * bulk) * (0.62 + 0.55 * leaf.g + 0.45 * f) * (0.62 + 0.62 * ln);
            rag = float3(heap.r - 0.5, 0.35 * (bulk - 0.4), heap.g - 0.4) * 1.7;
        }
    } else {
        lc *= 0.65 + 0.6 * noiseT.sample(rs, float2(lu.x * 2.0, ln * 5.0) + off).g;
    }
    float3 wn = normalize(normalize(in.leafN) + rag), vd = normalize((scn_frame.inverseViewTransform * float4(_surface.position, 0.0)).xyz);
    constexpr sampler coverS(filter::linear, address::clamp_to_zero);
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    lc *= mix(float3(1.0), float3(0.42, 0.48, 0.58), \(overcast));
    _surface.diffuse = float4(lc, 1.0);
    // Leaves let the sun through
    float back = pow(max(dot(vd, sunDir), 0.0), 3.0) * step(0.5, md);
    _surface.emission.rgb += lc * sunCol * (back * 0.42 + 0.03 * step(0.5, md));
    _surface.normal = normalize((scn_frame.viewTransform * float4(wn, 0.0)).xyz);
    _surface.roughness = 0.92;
    _surface.metalness = 0.0;
    """ }

    /// The pieces of all trees of one chunk; where they go is worked out on the GPU.
    static func treeChunk(_ d: TreeDetail, squares: Int, cards: Int) -> SCNGeometry {
        var v: [Float] = [], idx: [UInt32] = []
        func put(_ i: Int, _ j: Int, _ piece: Float, _ u: Float, _ t: Float) { v += [Float(i), Float(j), piece, 0, 1, 0, u, t] }
        func sheet(_ i: Int, _ j: Int, _ piece: Float, _ us: [Float], _ ts: [Float]) {
            let b = UInt32(v.count / 8), w = UInt32(us.count)
            for t in ts { for u in us { put(i, j, piece, u, t) } }
            for y in 0..<UInt32(ts.count - 1) { for x in 0..<(w - 1) { let a = b + y * w + x; idx += [a, a + 1, a + w, a + w, a + 1, a + w + 1] } }
        }
        func round(_ n: Int) -> [Float] { (0...n).map { Float($0) / Float(n) } }
        for j in 0..<squares { for i in 0..<squares {
            switch d {
            case .distant: sheet(i, j, 0, [-1, 1], [0, 1])
            case .shadow: sheet(i, j, 0, round(5), [0, 0.3, 0.65, 1])
            case .close, .middle:
                sheet(i, j, -1, round(d == .close ? 7 : 3), d == .close ? [0, 0.04, 0.3, 0.65, 1] : [0, 1])
                if d == .close { for k in 2...7 { sheet(i, j, -Float(k), round(3), [0, 1]) } }
                for k in 0..<cards { sheet(i, j, Float(k), [-1, 1], d == .close ? [0, 0.5, 1] : [0, 1]) }
            }
        } }
        let data = v.withUnsafeBytes { Data($0) }, n = v.count / 8
        func src(_ s: SCNGeometrySource.Semantic, _ c: Int, _ o: Int) -> SCNGeometrySource { SCNGeometrySource(data: data, semantic: s, vectorCount: n, usesFloatComponents: true, componentsPerVector: c, bytesPerComponent: 4, dataOffset: o, dataStride: 32) }
        return SCNGeometry(sources: [src(.vertex, 3, 0), src(.normal, 3, 12), src(.texcoord, 2, 24)], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    static func treeMaterial(_ w: World, _ d: TreeDetail, cards: Int, from: Float, to: Float) -> SCNMaterial {
        let mt = material()
        mt.setValue(prop(noise), forKey: "noiseT")
        mt.shaderModifiers = [.geometry: treeVertex(w, d, cards: cards, from: from, to: to), .surface: treeSurface(d), .fragment: longHaze]
        follow(mt)
        return mt
    }
}

/// Chunks of trees that follow the camera: detailed ones close by, simple ones to the horizon.
final class Forest {
    let root = SCNNode()
    private(set) var materials: [SCNMaterial] = []
    private struct Tier { var nodes: [SCNNode], across: Int, size: Float, from: Float, limit: Float, spots: [SIMD2<Int32>], span: [V2], veiled: [Bool] }
    private var tiers: [Tier] = []
    private let w: World
    /// Lowest and highest ground of each 120 m square, for culling.
    private var low: [Float] = [], high: [Float] = [], bn = 0

    init(_ w: World, _ ground: Ground) {
        self.w = w
        bn = Int(w.half * 2 / 120)
        low = [Float](repeating: .infinity, count: bn * bn); high = [Float](repeating: -.infinity, count: bn * bn)
        for j in 0..<w.woods.n { for i in 0..<w.woods.n { let t = w.woods.list[j * w.woods.n + i]; if t.z > 0 { let k = min(j / 6, bn - 1) * bn + min(i / 6, bn - 1); low[k] = min(low[k], t.y); high[k] = max(high[k], t.y + t.z) } } }
        let tex = Look.texture(w.woods.n, w.woods.n, .rgba32Float, bytes: w.woods.list, row: w.woods.n * 16, mips: false)
        for (d, squares, across, cards, from, to) in [(Look.TreeDetail.close, 6, 6, 224, Float(0), Float(260)), (.middle, 12, 9, 42, 260, 900), (.distant, 24, 15, 1, 900, 3400), (.shadow, 12, 7, 1, 0, 700)] {
            let g = Look.treeChunk(d, squares: squares, cards: cards), mt = Look.treeMaterial(w, d, cards: cards, from: from, to: to)
            mt.setValue(Look.prop(tex), forKey: "woodT")
            mt.setValue(Look.prop(Look.noise), forKey: "standT")
            mt.setValue(Look.prop(ground.shade.near), forKey: "litT")
            if let p = ground.photo { mt.setValue(Look.prop(p), forKey: "photoT") }
            materials.append(mt)
            let size = Float(squares) * Woods.cell
            let nodes = (0..<across * across).map { _ -> SCNNode in
                let c = g.copy() as! SCNGeometry; c.materials = [mt]
                let n = SCNNode(geometry: c)
                n.castsShadow = d == .shadow
                if d == .shadow { n.categoryBitMask = shadowCategory }
                n.isHidden = true
                root.addChildNode(n)
                return n
            }
            tiers.append(Tier(nodes: nodes, across: across, size: size, from: from, limit: to, spots: [SIMD2<Int32>](repeating: SIMD2(9999, 9999), count: across * across), span: [V2](repeating: V2(1, 0), count: across * across), veiled: [Bool](repeating: false, count: across * across)))
        }
    }
    /// Share of the full distance trees are drawn to.
    var reach: Float = 1
    /// Moves chunks that fell behind to the front.
    private var turn = 0
    /// Leaves chunks out that the terrain hides. Off to compare.
    var veil = true
    /// True if the ground covers a chunk completely, with room to spare: middle, corners and edges of its top are all out of sight.
    private func behind(_ eye: V3, _ mid: V2, _ half: Float, _ top: Float) -> Bool {
        if !veil { return false }
        for dz in -1...1 { for dx in -1...1 {
            let to = V3(mid.x + Float(dx) * half, top + 20, mid.y + Float(dz) * half), d = to - eye
            var covered = false
            for i in 1..<28 {
                let u = Float(i) / 28, q = eye + d * u
                if max(abs(q.x), abs(q.z)) < w.half, w.height(q.x, q.z) > q.y + 12 { covered = true; break }
            }
            if !covered { return false }
        } }
        return true
    }
    func update(_ eye: V3) {
        turn += 1
        for m in materials { m.setValue(NSValue(scnVector3: SCNVector3(eye)), forKey: "eye") }
        for t in tiers.indices {
            let a = tiers[t].across, s = tiers[t].size, c = SIMD2<Int32>(Int32(floor((eye.x + w.half) / s - Float(a) / 2 + 0.5)), Int32(floor((eye.z + w.half) / s - Float(a) / 2 + 0.5)))
            for j in 0..<a { for i in 0..<a {
                // The chunk that shows square (x, y) is always the same one, so most stay where they are
                func wrap(_ from: Int32, _ k: Int) -> Int32 { let m = Int32(a), r = ((Int32(k) - from) % m + m) % m; return from + r }
                let q = SIMD2(wrap(c.x, i), wrap(c.y, j)), k = j * a + i
                if q == tiers[t].spots[k] { continue }
                tiers[t].spots[k] = q
                tiers[t].span[k] = place(tiers[t].nodes[k], q, s); tiers[t].veiled[k] = false
            } }
            // Chunks with no tree inside this tier's range would cost vertices and show nothing
            for k in tiers[t].nodes.indices {
                let v = tiers[t].span[k], q = tiers[t].spots[k], mid = (V2(Float(q.x), Float(q.y)) + 0.5) * s - w.half, d = abs(V2(eye.x, eye.z) - mid)
                let near = length(simd_max(d - s / 2 - 12, V2())), far = length(V3(d.x + s / 2 + 12, max(abs(eye.y - v.x), abs(eye.y - v.y)), d.y + s / 2 + 12))
                // Looked at in turn, a few each time: is there a mountain in between?
                if (k + turn) % 24 == 0 { tiers[t].veiled[k] = near > 350 && v.x <= v.y && behind(eye, mid, s / 2, v.y) }
                let hide = v.x > v.y || tiers[t].veiled[k] || near > tiers[t].limit * reach * 1.07 || far < tiers[t].from * reach * 0.93
                if tiers[t].nodes[k].isHidden != hide { tiers[t].nodes[k].isHidden = hide }
            }
        }
    }
    /// Puts a chunk on its square; returns its lowest and highest point, the wrong way round if it is empty.
    private func place(_ n: SCNNode, _ q: SIMD2<Int32>, _ s: Float) -> V2 {
        let k = Int(s / 120), x0 = Int(q.x) * k, y0 = Int(q.y) * k
        var lo = Float.infinity, hi = -Float.infinity
        for y in y0..<(y0 + k) where y >= 0 && y < bn { for x in x0..<(x0 + k) where x >= 0 && x < bn { lo = min(lo, low[y * bn + x]); hi = max(hi, high[y * bn + x]) } }
        if lo > hi { return V2(1, 0) }
        n.simdPosition = V3(Float(q.x) * s - w.half, 0, Float(q.y) * s - w.half)
        n.geometry!.boundingBox = (SCNVector3(-12, lo - 3, -12), SCNVector3(s + 12, hi + 3, s + 12))
        return V2(lo, hi)
    }
}
