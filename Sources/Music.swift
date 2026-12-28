import Foundation

/// Quiet music that never repeats: slow chords, a soft bass, and plucked notes with an echo. Made sample by sample on the
/// audio thread, so nothing here allocates once it runs.
struct Music {
    /// 0 calm to 1 climbing well: more and higher notes. 0 to 1: how loud.
    var lift: Float = 0, level: Float = 0
    private let sr: Float
    // D major, moving slowly: D add9, B minor 7, G major 7, A sus, F sharp minor 7, G 6/9 (MIDI notes)
    private let chords: [[Float]] = [[50, 57, 62, 66, 69, 76], [47, 54, 62, 66, 69, 73], [43, 55, 59, 62, 66, 71], [45, 52, 59, 62, 64, 71], [42, 54, 57, 61, 64, 69], [43, 50, 59, 62, 64, 69]]
    private let scale: [Float] = [62, 64, 66, 69, 71, 74, 76, 78, 81, 83, 86, 88]
    private var chord = 0, beat = 0, clock: Float = 0, step = 5
    private struct Pad { var f: Float = 220, to: Float = 220, a: Float = 0, b: Float = 0.33, gain: Float = 0 }
    private var pads = [Pad](repeating: Pad(), count: 6)
    private struct Pluck { var f: Float = 0, t: Float = 9, p: Float = 0, v: Float = 0 }
    private var plucks = [Pluck](repeating: Pluck(), count: 8), nextPluck = 0
    private var echo: [Float], at = 0, low: Float = 0, low2: Float = 0, swell: Float = 0, seed: UInt32 = 2463534242, soft: Float = 0, slow: Float = 0

    init(rate: Float) {
        sr = rate
        echo = [Float](repeating: 0, count: Int(rate * 1.2))
        for i in 0..<6 { let f = Music.hertz(chords[0][i]); pads[i].f = f; pads[i].to = f }
    }
    private static func hertz(_ m: Float) -> Float { 440 * powf(2, (m - 69) / 12) }
    private mutating func dice() -> Float { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return Float(seed >> 8) / 16777216 }

    /// Called every eighth note.
    private mutating func tick() {
        beat += 1
        if beat % 32 == 0 {
            chord = (chord + 1 + (dice() < 0.25 ? 1 : 0)) % chords.count
            for i in 0..<6 { pads[i].to = Music.hertz(chords[chord][i]) }
        }
        // A wandering line that likes to land on the chord
        let busy: Float = 0.16 + 0.42 * lift, strong = beat % 4 == 0
        if dice() < (strong ? busy + 0.2 : busy) {
            step = min(max(step + Int(dice() * 5) - 2, 0), scale.count - 1 - Int((1 - lift) * 4))
            var n = scale[step]
            if strong { var best: Float = 99; for c in chords[chord] { var k = c; while k < n - 6 { k += 12 }; if abs(k - n) < abs(best - n) { best = k } }; n = best }
            plucks[nextPluck] = Pluck(f: Music.hertz(n), t: 0, p: 0, v: (strong ? 0.9 : 0.6) * (0.7 + 0.3 * dice()))
            nextPluck = (nextPluck + 1) % plucks.count
        }
    }
    @inline(never) mutating func next() -> Float {
        clock += 1 / sr
        if clock > 0.42 { clock -= 0.42; tick() }                             // 71 beats a minute
        slow += 1 / sr; if slow > 1000 { slow = 0 }
        soft += (level - soft) * 0.00003
        if soft < 0.0005, level <= 0 { return 0 }
        var pad: Float = 0
        for i in 0..<6 {
            pads[i].f += (pads[i].to - pads[i].f) * (abs(pads[i].to - pads[i].f) > pads[i].to * 0.02 ? 0.00004 : 0.0005)
            // Two voices a hair apart, warm and slowly breathing
            pads[i].a += pads[i].f * 0.9985 / sr; pads[i].b += pads[i].f * 1.0015 / sr
            if pads[i].a > 1 { pads[i].a -= 1 }; if pads[i].b > 1 { pads[i].b -= 1 }
            let x = 1 - 4 * abs(pads[i].a - 0.5), y = 1 - 4 * abs(pads[i].b - 0.5)
            let breath = 0.65 + 0.35 * sinf(slow * (0.21 + 0.037 * Float(i)) + Float(i) * 1.7)
            pad += (x + y) * breath * (i == 0 ? 0.9 : 0.5 - 0.045 * Float(i))
        }
        let open = 0.035 + 0.05 * lift + 0.012 * sinf(slow * 0.13)
        low += (pad - low) * open; low2 += (low - low2) * open
        var s = low2 * 0.16
        var notes: Float = 0
        for i in 0..<plucks.count where plucks[i].t < 4 {
            plucks[i].p += plucks[i].f / sr; if plucks[i].p > 1 { plucks[i].p -= 1 }
            let t = plucks[i].t, w = plucks[i].p * 6.2831853, e = expf(-t * 2.6) * min(1, t * 220)
            notes += (sinf(w) + 0.28 * sinf(w * 2) * expf(-t * 5) + 0.10 * sinf(w * 4.01) * expf(-t * 11)) * e * plucks[i].v
            plucks[i].t += 1 / sr
        }
        // Echo: a dotted eighth apart, each one duller
        let back = at - Int(sr * 0.63), wet = echo[back < 0 ? back + echo.count : back]
        swell += (wet - swell) * 0.25
        echo[at] = notes * 0.5 + swell * 0.46
        at += 1; if at == echo.count { at = 0 }
        s += notes * 0.085 + swell * 0.10
        return s * soft
    }
}
