import Foundation
import simd

/// The air over one world. Physics, visuals and instruments all ask here, so what is shown is what is flown.
/// `t` is seconds of flight, `share` how much of the flying day has gone (0 at midday, 1 at dusk).
final class Air {
    /// The air at one point, taken apart by cause. Metres per second.
    struct Parts {
        var weather = V3(), valley = V3(), slope = V3(), ridge = V3(), lee = V3(), thermal = V3(), gust = V3()
        /// Size of the gusts to expect here.
        var rough: Float = 0
        var total: V3 { weather + valley + slope + ridge + lee + thermal + gust }
        /// Without the gusts: what an instrument would average.
        var steady: V3 { weather + valley + slope + ridge + lee + thermal }
    }
    /// A thermal at one height: where its core is, how wide, and how strong right now (0 to 1 of its best).
    struct Core { var c: V2, radius: Float, power: Float }

    unowned let w: World
    /// Up the valley, level.
    let axis: V2
    private let valleyBest: Float, deep: Float
    private struct Cycle { var period: Float, phase: Float, seed: Float, mate: Int?, face: V3 }
    private var cycles: [Cycle] = []

    init(_ w: World) {
        self.w = w
        deep = max(w.launch.y - w.lz.y, 200)
        // The valley runs where the ground stays low on both sides of the landing field.
        let c = V2(w.lz.x, w.lz.z), reach: Float = w.real == nil ? 900 : 3200
        var best = Float.infinity, dir = V2(1, 0)
        func rise(_ d: V2) -> Float { (1...12).reduce(Float(0)) { let q = c + d * reach * Float($1) / 12; return $0 + max(w.height(q.x, q.y) - w.lz.y, -20) } / 12 }
        for k in 0..<24 {
            let d = V2(cos(Float(k) * .pi / 24), sin(Float(k) * .pi / 24)), a = rise(d), b = rise(-d)
            if a + b < best { best = a + b; dir = a > b ? d : -d }
        }
        axis = dir
        valleyBest = w.real == nil ? 1.8 : 3.4
        var r = RNG(w.seed ^ 4711)
        for (i, th) in w.thermals.enumerated() {
            let ground = w.height(th.c.x, th.c.y), tall = max(w.cloudBase - ground, 300), n = w.normal(th.c.x, th.c.y)
            // The first one, in front of launch, is in its best years when the flight begins.
            cycles.append(Cycle(period: r.f(260, 420) * max(1, tall / 1300), phase: i == 0 ? 0.30 : r.f(0, 1), seed: r.f(0, 60), mate: nil, face: n))
        }
        for i in cycles.indices {
            let near = w.thermals.indices.filter { $0 != i }.min { distance(w.thermals[$0].c, w.thermals[i].c) < distance(w.thermals[$1].c, w.thermals[i].c) }
            if let k = near, distance(w.thermals[k].c, w.thermals[i].c) < 640 { cycles[i].mate = k }
        }
    }

    // MARK: The day
    static func hour(_ share: Float) -> Float { 12 + share * 8.5 }
    /// How well the sun drives the air: builds up in the morning, fades towards sunset.
    static func heat(_ hour: Float) -> Float { smooth(8.5, 13.6, hour) * (1 - smooth(16.4, 20.3, hour)) }
    /// The same for the weather that was chosen: held back under cloud, and kept alive by the warm ground at dusk.
    func heat(_ hour: Float) -> Float { max(Air.heat(hour), w.weather.evening * (1 - smooth(20.1, 20.5, hour))) * w.weather.warmth }
    private static func breeze(_ hour: Float) -> Float { smooth(11, 14.5, hour) * (1 - smooth(17.8, 20.5, hour)) }
    /// Cloud base rises as the ground warms up.
    func base(_ hour: Float) -> Float { w.cloudBase * (0.80 + 0.20 * smooth(9, 13, hour)) }
    /// Towards the sun.
    func sun(_ share: Float) -> V3 {
        let real = w.real != nil, d = max(real ? 0.18 : 0, smooth(0.3, 1.05, share)), toLZ = normalize(V2(w.lz.x - w.launch.x, w.lz.z - w.launch.z))
        let el = real ? lerp(0.80, 0.10, d) : lerp(0.85, 0.12, d), az = lerp(3.35, 5.0, d)
        // In a real place the sun crosses the real sky, from the south to the west.
        let h = real ? V2(sin(az), -cos(az)) : V2(toLZ.x * 0.75 - toLZ.y * 0.66, toLZ.x * 0.66 + toLZ.y * 0.75)
        return normalize(V3(h.x * cos(el), sin(el), h.y * cos(el)))
    }

    // MARK: Level winds, by height only
    /// The weather's own wind: light in the valley, stronger and turned to the right higher up.
    private func weather(_ y: Float) -> V2 {
        let z = clamp((y - w.lz.y) / deep, 0, 2), k = (0.45 + 0.55 * z) * w.weather.wind, a = (z - 1) * 0.28
        return V2(w.wind.x * cos(a) - w.wind.y * sin(a), w.wind.x * sin(a) + w.wind.y * cos(a)) * k
    }
    private func valley(_ y: Float, _ hour: Float) -> V2 {
        let layer: Float = w.real == nil ? 220 : 520
        return axis * valleyBest * Air.breeze(hour) * w.weather.warmth * (1 - smooth(layer * 0.45, layer * 1.3, y - w.lz.y))
    }
    /// For the windgram: wind and usable climb over the site at an hour and altitude.
    @inline(never) func forecast(_ hour: Float, _ y: Float) -> (wind: V2, climb: Float) {
        let top = base(hour), low = w.lz.y, z = (y - low) / max(top - low, 1), mean = w.thermals.reduce(Float(0)) { $0 + $1.strength } / Float(max(w.thermals.count, 1))
        return (weather(y) + valley(y, hour), z < 0 || z > 1 ? 0 : max(0, mean * 0.80 * heat(hour) * smooth(0, 0.22, z) * (1 - smooth(0.80, 1, z)) * (0.72 + 0.28 * sin(min(z, 1) * .pi)) - 1.0))
    }

    // MARK: Thermals
    /// How old a thermal is, 0 to 1: it grows from the ground, stands, lets go of the ground and dies under its cloud.
    func age(_ i: Int, _ t: Float) -> Float { let a = t / cycles[i].period + cycles[i].phase; return a - floor(a) }
    /// The next moment it stands from ground to cloud.
    func prime(_ i: Int, after t: Float = 0) -> Float { let k = cycles[i]; let a = age(i, t); return t + (a <= 0.45 ? 0.45 - a : 1.45 - a) * k.period }
    @inline(never) func core(_ i: Int, at y: Float, _ t: Float, _ share: Float) -> Core {
        let th = w.thermals[i], k = cycles[i], ground = max(w.height(th.c.x, th.c.y), 0), top = base(Air.hour(share)), tall = max(top - ground, 100), z = clamp((y - ground) / tall, 0, 1.05), a = age(i, t)
        // Rising air is carried along by the wind; the stronger it is, the steeper it stands.
        let mean = (weather(ground) + weather(ground + tall * z)) / 2, up = max(y - ground, 0)
        var lean = mean * up / (th.strength * 0.8 + 1.5)
        let far = length(lean), most = 120 + up * 0.35; if far > most { lean *= most / far }
        let wander = V2(sin(up / 190 + k.seed + t * 0.021), cos(up / 240 + k.seed * 1.7 + t * 0.017)) * th.radius * 0.45 * smooth(0, 0.25, z)
        var c = th.c + lean + wander
        if let m = k.mate { c += (w.thermals[m].c - th.c) * 0.32 * smooth(0.45, 1, z) }
        let front = lerp(0.02, 1.02, smooth(0, 0.26, a)), foot = lerp(-0.1, 1, smooth(0.66, 0.92, a))
        let body = (1 - smooth(front - 0.10, front + 0.02, z)) * smooth(foot - 0.02, foot + 0.12, z)
        // Bubbles rise through the column
        let beat = 0.86 + 0.22 * sin(up / 75 - t * 0.055 + k.seed * 3)
        let lit = 0.72 + 0.42 * max(dot(k.face, sun(share)), 0)
        let power = body * beat * lit * heat(Air.hour(share)) * smooth(0, 60, up) * (1 - smooth(top - 90, top, y))
        return Core(c: c, radius: th.radius * (0.78 + 0.45 * z), power: power)
    }

    // MARK: Everything
    @inline(never) func sample(_ p: V3, _ t: Float, _ share: Float, boost: Float = 1) -> Parts {
        var o = Parts()
        let hour = Air.hour(share), heat = self.heat(hour), g = w.ground(p), agl = max(p.y - g, 0), e: Float = 40
        let grad = V2(w.height(p.x + e, p.z) - w.height(p.x - e, p.z), w.height(p.x, p.z + e) - w.height(p.x, p.z - e)) / (2 * e), steep = length(grad)
        let drag = 0.72 + 0.28 * smooth(0, 45, agl)                          // the ground holds the air back
        var level = weather(p.y) * drag
        // Air behind a ridge is sheltered and tumbles.
        let speed = max(length(level), 0.05), dir = level / speed
        let ridgeTop = max(w.height(p.x - dir.x * 90, p.z - dir.y * 90), w.height(p.x - dir.x * 210, p.z - dir.y * 210))
        let shelter = smooth(-15, 70, ridgeTop - p.y) * smooth(0.8, 2.6, speed)
        level *= 1 - 0.55 * shelter
        o.weather = V3(level.x, 0, level.y)
        // The valley breeze bends along the slopes instead of blowing into them.
        var v = valley(p.y, hour) * drag
        if steep > 0.08 { let up = grad / steep, into = dot(v, up); v -= up * into * smooth(0.08, 0.45, steep) * 0.85 * (1 - smooth(60, 260, agl)) }
        o.valley = V3(v.x, 0, v.y)
        // Wind that meets a slope goes up it, and comes down behind.
        let near = exp(-agl / 110), climb = dot(grad, level + v) * 1.7
        if climb > 0 { o.ridge.y = min(climb, 4.5) * near } else { o.lee.y = max(climb, -1.6) * near }
        o.lee.y -= shelter * 0.9 * speed * 0.4 * exp(-agl / 160)
        // Sunlit slopes breathe upwards, shaded and evening ones downwards.
        if steep > 0.05 {
            let up = grad / steep, n = normalize(V3(-grad.x, 1, -grad.y)), lit = max(dot(n, sun(share)), 0)
            let s = clamp(steep * 1.7, 0, 1) * (2.0 * lit * heat - 0.7 * (1 - heat) - 0.25 * (1 - smooth(0, 0.35, lit))) * exp(-agl / 50) * smooth(-1, 6, agl)
            o.slope = V3(up.x * s * 0.75, s * min(steep, 1.2) * 0.75, up.y * s * 0.75)
        }
        var edge: Float = 0
        for i in w.thermals.indices {
            let th = w.thermals[i]
            if distance_squared(th.c, V2(p.x, p.z)) > 1_440_000 { continue }
            let k = core(i, at: p.y, t, share); if k.power < 0.01 { continue }
            // Never quite round: stretched one way, and the long side turns with height
            var d = V2(p.x, p.z) - k.c
            let far = length(d); if far > k.radius * boost * 3.2 { continue }
            let a = p.y / 260 + cycles[i].seed, ax = V2(cos(a), sin(a)); d += ax * dot(d, ax) * -0.22
            let r = length(d) / (k.radius * boost), s = th.strength * boost * k.power
            o.thermal.y += s * (exp(-r * r) * 1.05 - 0.17 * exp(-(r - 1.6) * (r - 1.6) * 5))
            // Air flows in at the bottom
            if far > 1 { let pull = min(s * 0.32, 1.8) * exp(-agl / 170) * exp(-(r - 1) * (r - 1)); o.thermal.x -= d.x / far * pull; o.thermal.z -= d.y / far * pull }
            edge = max(edge, s * exp(-(r - 0.95) * (r - 0.95) * 5))
        }
        o.rough = 0.05 + 0.05 * speed + 0.17 * edge + shelter * speed * 0.42 + 0.10 * abs(o.lee.y)
        // Gusts: a few eddies of different sizes drifting with the wind
        let q = p - V3(level.x, 0, level.y) * t
        func eddy(_ s: Float, _ f: Float) -> Float { sin(q.x / 23 + s + t * 0.31 * f) * cos(q.z / 19 + s * 2.3 - t * 0.27 * f) + 0.6 * sin(q.x / 9.7 - q.z / 11.3 + s * 4.1 + t * 0.9 * f) * cos(q.y / 13 + s * 1.3) }
        o.gust = V3(eddy(1.3, 1), eddy(4.4, 1.2) * 0.9, eddy(7.9, 0.9)) * o.rough
        return o
    }
}
