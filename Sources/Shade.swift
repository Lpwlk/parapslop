import Foundation
import Metal
import simd

/// Shadows of whole mountains. The renderer only shadows what is close; this sweeps the terrain once from the sun's side
/// whenever the sun has moved a little, and hands the shaders a map of what is still lit.
final class Shade {
    let near: MTLTexture, far: MTLTexture
    /// Up to which height the air over each point is in shadow, over the whole backdrop (or the invented valley). 0 to 1 is -400 to 5600 m.
    let tall: MTLTexture
    var tallHalf: Float { w.real == nil ? w.half : RealMap.far }
    private let w: World, n: Int, queue = DispatchQueue(label: "shade", qos: .utility)
    private var last = V3(), busy = false
    private let lock = NSLock()

    init(_ w: World) {
        self.w = w; n = w.cells + 1
        func tex(_ k: Int) -> MTLTexture { Look.texture(k, k, .r8Unorm, bytes: [UInt8](repeating: 255, count: k * k), row: k, mips: false) }
        near = tex(n); far = tex(w.real == nil ? 4 : RealMap.farN)
        let k = w.real == nil ? n : RealMap.farN
        tall = Look.texture(k, k, .r16Unorm, bytes: [UInt16](repeating: 0, count: k * k), row: k * 2, mips: false)
    }
    func update(_ sun: V3, now: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        if busy || dot(sun, last) > 0.99996 { return }
        last = sun; busy = true
        let job = { [self] in
            var edge: [Float]?
            if let m = w.real {
                let e = sweep(m.farHeights, RealMap.farN, RealMap.farStep, sun, nil)
                put(e, m.farHeights, RealMap.farN, 40, far); lift(e, RealMap.farN)
                edge = e
            }
            let s = sweep(w.hs, n, w.cell, sun, edge)
            put(s, w.hs, n, 7, near)
            if w.real == nil { lift(s, n) }
            lock.lock(); busy = false; lock.unlock()
        }
        if now { queue.async(execute: job); lock.unlock(); queue.sync {}; lock.lock() } else { queue.async(execute: job) }
    }
    /// Height of the shadow above every point: the upstream shadow, a little lower, or the ground itself.
    private func sweep(_ h: [Float], _ n: Int, _ cell: Float, _ sun: V3, _ outer: [Float]?) -> [Float] {
        let flat = max(length(V2(sun.x, sun.z)), 1e-4), d = V2(sun.x, sun.z) / flat, alongX = abs(d.x) > abs(d.y)
        let lead = alongX ? d.x : d.y, side = (alongX ? d.y : d.x) / abs(lead), drop = cell / abs(lead) * sun.y / flat
        var out = h
        let half = Float(n - 1) * cell / 2
        func border(_ a: Int, _ b: Float) -> Float {
            guard let o = outer else { return -1e6 }
            let p = alongX ? V2(Float(a) * cell - half, b * cell - half) : V2(b * cell - half, Float(a) * cell - half)
            let q = (p + RealMap.far) / RealMap.farStep
            return o[min(max(Int(q.y + 0.5), 0), RealMap.farN - 1) * RealMap.farN + min(max(Int(q.x + 0.5), 0), RealMap.farN - 1)] - 12
        }
        out.withUnsafeMutableBufferPointer { o in
            let p = o.baseAddress!, up = lead > 0 ? 1 : -1
            for s in 0..<n {
                let a = lead > 0 ? n - 1 - s : s, from = a + up
                for b in 0..<n {
                    let i = alongX ? b * n + a : a * n + b, q = Float(b) + side, k = Int(floor(q)), f = q - Float(k)
                    var v: Float
                    if from < 0 || from >= n || k < 0 || k + 1 >= n { v = border(from, q) } else {
                        let i0 = alongX ? k * n + from : from * n + k, i1 = alongX ? (k + 1) * n + from : from * n + k + 1
                        v = p[i0] + (p[i1] - p[i0]) * f
                    }
                    v -= drop
                    if v > p[i] { p[i] = v }
                }
            }
        }
        return out
    }
    private func lift(_ s: [Float], _ n: Int) {
        let px = s.map { UInt16(clamp(($0 + 400) / 6000, 0, 1) * 65535) }
        tall.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: px, bytesPerRow: n * 2)
    }
    private func put(_ s: [Float], _ h: [Float], _ n: Int, _ soft: Float, _ t: MTLTexture) {
        var px = [UInt8](repeating: 0, count: n * n)
        for i in px.indices { px[i] = UInt8(255 * (1 - clamp((s[i] - h[i] - 1) / soft, 0, 1))) }
        t.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: px, bytesPerRow: n)
    }
}
