import simd

/// The wing in slices from tip to tip. Every slice flies in its own air at its own angle, holds its own pressure, and can fold and fill again by itself.
/// What they do together (lift lost, roll, yaw, how well each brake still works) is what the flight model feels.
struct Canopy {
    static let count = 14
    /// Place of each slice along the span, -1 to 1.
    static let place: [Float] = (0..<count).map { (i: Int) -> Float in let u: Float = (Float(i) + 0.5) / Float(count); return u * 2 - 1 }
    private static let arms = place.reduce(Float(0)) { $0 + abs($1) } / 2

    /// How full each slice is: 1 flying, 0 folded.
    private(set) var fill = [Float](repeating: 1, count: count)
    /// The air each slice has got used to; a sudden change against it is what changes the angle of attack.
    private var used = [Float](repeating: 0, count: count)
    private var held = V2()
    /// How close each side is to folding: 0 firm, 1 about to go. The tips go soft first, and a pilot sees it.
    private(set) var nerveL: Float = 0, nerveR: Float = 0

    /// Share of each half that has folded.
    private(set) var lostL: Float = 0, lostR: Float = 0
    var lost: Float { (lostL + lostR) / 2 }
    /// Roll towards the folded side, -1 to 1.
    private(set) var pull: Float = 0
    /// How uneven the rising air is along the span, as the difference between the tips.
    private(set) var uneven: Float = 0

    /// `air`: rising air at five stations from left tip to right tip. `lean`: how flat the wing flies, 1 at trim, less on the bar. Returns the side that has just folded.
    mutating func step(_ dt: Float, air: SIMD8<Float>, speed: Float, lean: Float, brakes: V2, roll: Float, pitchRate: Float, half: Float, may: Bool) -> Int? {
        var worst = V2(1, 1), from = V2(1, 1), start: Int?, moment: Float = 0
        held = simd_max(held - dt, V2()); news = []
        for i in 0..<Canopy.count {
            let y = Canopy.place[i], u = (y + 1) * 2, k = min(Int(u), 3), w = lerp(air[k], air[k + 1], u - Float(k)), right = y > 0, s = right ? 1 : 0
            // Angle of attack: what the trim leaves, more with brake, less where the air drops away, where the wing rolls up or surges ahead
            let brake = min(brakes[s], 0.5) * mix(0.7, 1, abs(y))
            let angle = 0.128 * lean + 0.20 * brake + (w - used[i] - roll * y * half * 0.05) / max(speed, 6) - 0.012 * max(pitchRate, 0)
            used[i] += (w - used[i]) * min(1, dt * 2.2)
            moment += w * y
            worst[s] = min(worst[s], angle)
            if angle < 0.006, may, abs(y) > 0.2 { from[s] = min(from[s], abs(y)) }
        }
        // The slice nearest the middle that lost its angle decides how much of the side goes with it
        for s in 0...1 where from[s] < 1 && held[s] <= 0 { edge[s] = from[s]; held[s] = 0.5 + 0.5 * (1 - from[s]); start = s == 1 ? 1 : -1 }
        nerveL += ((1 - smooth(0.004, 0.075, worst.x)) - nerveL) * min(1, dt * 8); nerveR += ((1 - smooth(0.004, 0.075, worst.y)) - nerveR) * min(1, dt * 8)
        for i in 0..<Canopy.count {
            let y = Canopy.place[i], s = y > 0 ? 1 : 0
            if held[s] > 0, abs(y) >= edge[s] - 0.01 { fill[i] = max(0, fill[i] - 5.5 * dt) } else if fill[i] < 1 {
                // It fills again from the middle outwards, sooner with speed and a little brake
                let inner = abs(y) < 0.2 ? 1 : fill[s == 1 ? i - 1 : i + 1]
                // A tip caught in the lines stays there until a deep pump of that brake
                if caught[s] > 0, abs(y) > 0.70 { fill[i] = min(fill[i], 0.25); continue }
                if inner > 0.45 { fill[i] = min(1, fill[i] + (0.9 + 1.7 * min(brakes[s], 0.6) + 0.5 * max(speed / 10.8 - 1, 0)) * 1.9 * dt) }
            }
        }
        for s in 0...1 where held[s] <= 0 { edge[s] = 1 }
        var l: Float = 0, r: Float = 0; pull = 0
        for i in 0..<Canopy.count { let gone = 1 - fill[i]; if Canopy.place[i] < 0 { l += gone } else { r += gone }; pull += gone * Canopy.place[i] / Canopy.arms }
        lostL = l / Float(Canopy.count / 2); lostR = r / Float(Canopy.count / 2)
        uneven = moment / Canopy.square * 2
        // A big fold at speed can throw the tip between the lines
        for s in 0...1 {
            let lost = s == 0 ? lostL : lostR
            if caught[s] == 0, lost > 0.72, speed > 14.5, half > 4 { caught[s] = 1; pumped[s] = 0; news.append(s + 1) }
            if caught[s] > 0 {
                if brakes[s] > 0.7 { pumped[s] = 1 }
                if pumped[s] > 0, brakes[s] < 0.4 { caught[s] = 0; news.append(-s - 1) }
            }
        }
        return start
    }
    private var edge = V2(1, 1), caught = V2(), pumped = V2()
    /// Tips that have just caught in the lines (1 left, 2 right) or come free (-1, -2).
    private(set) var news: [Int] = []
    /// Pulls one side down by hand, from this far out to the tip. False if it is folded already.
    mutating func pull(_ side: Int, from: Float) -> Bool {
        let s = side < 0 ? 0 : 1
        if held[s] > 0 { held[s] = max(held[s], 0.2); return false }
        if (s == 0 ? lostL : lostR) > 0.15 { return false }
        edge[s] = from; held[s] = 0.7
        return true
    }
    private static let square = place.reduce(Float(0)) { $0 + $1 * $1 }
    /// How much of its bite a brake has left on a side that is partly folded.
    func grip(_ side: Int) -> Float { 1 - 0.8 * (side < 0 ? lostL : lostR) }
}
private func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
