import AVFoundation

/// Everything you hear is synthesised here: wind, variometer, effects and music.
final class Audio {
    private let engine = AVAudioEngine()
    // Written by the game, read by the audio thread. Single-word values, so a late read is harmless.
    var climb: Float = 0, wind: Float = 0
    var active = false, muted = false
    var volume: Float = 1
    /// Music on or off, and how well the flight is climbing.
    var music = true
    private var tune = Music(rate: 44100)

    private struct Voice { var f0: Float = 0, f1: Float = 0, dur: Float = 0, t: Float = 0, noise: Float = 0, vol: Float = 0 }
    private var voices = [Voice](repeating: Voice(), count: 12)
    private var pending: [Voice] = []
    private let lock = NSLock()

    func start() {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        var lp: Float = 0, lp2: Float = 0, w: Float = 0, gain: Float = 0
        var phase: Float = 0, beat: Float = 0, env: Float = 0, climbS: Float = 0
        var vp = [Float](repeating: 0, count: 12)
        var seed: UInt32 = 12345
        let sr: Float = 44100
        let node = AVAudioSourceNode(format: fmt) { [unowned self] _, _, count, abl -> OSStatus in
            if self.lock.try() {
                for v in self.pending {
                    if let i = self.voices.firstIndex(where: { $0.t >= $0.dur }) { self.voices[i] = v; vp[i] = 0 }
                }
                self.pending.removeAll(keepingCapacity: true)
                self.lock.unlock()
            }
            let out = UnsafeMutableAudioBufferListPointer(abl)[0].mData!.assumingMemoryBound(to: Float.self)
            let on = self.active, c = self.climb, tw = on ? self.wind : 0
            self.tune.lift += (min(max(c / 4, 0), 1) - self.tune.lift) * 0.02
            for n in 0..<Int(count) {
                seed = seed &* 1664525 &+ 1013904223
                let white = Float(seed >> 8) / Float(1 << 23) - 1
                w += (tw - w) * 0.0001
                let k = 0.012 + 0.05 * w
                lp += (white - lp) * k; lp2 += (lp - lp2) * k
                var s = lp2 * (0.25 + 1.5 * w) * w

                // Vario: quick rising beeps in lift, a low moan in heavy sink.
                climbS += (c - climbS) * 0.0004
                var gate: Float = 0, freq: Float = 300
                if on, climbS > 0.2 {
                    beat += (1.6 + climbS * 0.75) / sr
                    if beat > 1 { beat -= 1 }
                    gate = beat < 0.5 ? 1 : 0
                    freq = 520 + min(climbS, 9) * 95
                } else if on, climbS < -4.5 { gate = 0.55; freq = max(130, 330 + climbS * 14) }
                env += (gate - env) * 0.006
                phase += freq / sr; if phase > 1 { phase -= 1 }
                s += (sinf(phase * 2 * .pi) + 0.25 * sinf(phase * 6 * .pi)) * env * 0.085

                for i in 0..<12 where self.voices[i].t < self.voices[i].dur {
                    let v = self.voices[i]
                    self.voices[i].t += 1 / sr
                    if v.t < 0 { continue }
                    let x = v.t / v.dur
                    vp[i] += (v.f0 + (v.f1 - v.f0) * x) / sr
                    let e = min(1, v.t * 300) * (1 - x) * (1 - x)
                    s += ((1 - v.noise) * sinf(vp[i] * 2 * .pi) + v.noise * white) * e * v.vol
                }
                // Music steps back while the vario talks
                self.tune.level = self.music ? (on ? 0.62 - 0.30 * env : 0.85) : 0
                s += self.tune.next()
                gain += ((self.muted ? 0 : self.volume) - gain) * 0.001
                out[n] = tanhf(s * gain)
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
        do { try engine.start() } catch { NSLog("Parapslop: no audio (\(error))") }
    }

    private func play(_ v: [(f0: Float, f1: Float, dur: Float, delay: Float, noise: Float, vol: Float)]) {
        lock.lock()
        pending += v.map { Voice(f0: $0.f0, f1: $0.f1, dur: $0.dur, t: -$0.delay, noise: $0.noise, vol: $0.vol) }
        lock.unlock()
    }
    func pop(_ combo: Int) {
        let f = 520 * powf(2, Float([0, 2, 4, 7, 9][min(combo, 5) - 1]) / 12)
        play([(900, 200, 0.09, 0, 0.7, 0.4), (f, f, 0.35, 0.04, 0, 0.2), (f * 1.5, f * 1.5, 0.5, 0.11, 0, 0.18)])
    }
    func chime() { play([(660, 660, 0.3, 0, 0, 0.15), (880, 880, 0.45, 0.09, 0, 0.15)]) }
    func fanfare() {
        let notes: [Float] = [523, 659, 784, 1047]
        for (k, f) in notes.enumerated() { let long: Float = k == 3 ? 1.1 : 0.4; play([(f, f, long, Float(k) * 0.13, 0, 0.2)]) }
    }
    func thud() { play([(130, 35, 0.5, 0, 0.25, 0.7), (0, 0, 0.4, 0, 1, 0.25)]) }
    func splash() { play([(0, 0, 1.1, 0, 1, 0.4), (300, 80, 0.4, 0, 0.2, 0.3)]) }
    func boost() { play([(0, 0, 1.5, 0, 1, 0.45), (160, 420, 1.2, 0, 0.3, 0.25)]) }
    func collapse() { play([(95, 45, 0.35, 0, 0.7, 0.6), (0, 0, 0.7, 0.05, 1, 0.3), (120, 60, 0.3, 1.1, 0.8, 0.45)]) }
    func stall() { play([(420, 110, 0.9, 0, 0.15, 0.3)]) }
}
