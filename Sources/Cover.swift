import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

/// What the ground of the real maps is made of: scanned materials (Poly Haven, CC0) and surveyed roads.
/// The aerial photo says which colour a place has; these say what it looks like from close by.
extension Look {
    /// One layer per material, in the order of tools/materials.py. r: brightness around 0.5, gb: slope, a: warmth.
    static let materials: MTLTexture = {
        let n = 1024
        func strip(_ f: String) -> [UInt8]? {
            guard let u = [Bundle.main.resourceURL?.appendingPathComponent("Maps/materials/\(f)"), URL(fileURLWithPath: "Maps/materials/\(f)")].compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }),
                  let s = CGImageSourceCreateWithURL(u as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil), img.width == n else { return nil }
            var px = [UInt8](repeating: 0, count: n * img.height * 4)
            px.withUnsafeMutableBytes { b in
                // These are figures, not colours: drawn in the picture's own space, so nothing converts them.
                let own = img.colorSpace?.model == .rgb ? img.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
                let c = CGContext(data: b.baseAddress, width: n, height: img.height, bitsPerComponent: 8, bytesPerRow: n * 4, space: own, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                c.draw(img, in: CGRect(x: 0, y: 0, width: n, height: img.height))
            }
            return px
        }
        let relief = strip("relief.jpg"), warmth = strip("warmth.jpg"), layers = max(1, (relief?.count ?? 0) / (n * n * 4))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: true)
        d.textureType = .type2DArray; d.arrayLength = 9; d.usage = .shaderRead
        let t = device.makeTexture(descriptor: d)!
        DispatchQueue.concurrentPerform(iterations: 9) { l in
            var px = [UInt8](repeating: 128, count: n * n * 4)
            if let relief, l < layers {
                let from = l * n * n * 4
                // Every material is centred on its own mean, so it adds detail without changing the colour or the light of a place.
                for k in 0..<4 {
                    guard let src = k < 3 ? relief : warmth, src.count >= from + px.count else { continue }
                    let c = k < 3 ? k : 0
                    var sum = 0; for i in 0..<(n * n) { sum += Int(src[from + i * 4 + c]) }
                    let off = 128 - Int((Double(sum) / Double(n * n)).rounded())
                    for i in 0..<(n * n) { px[i * 4 + k] = UInt8(min(max(Int(src[from + i * 4 + c]) + off, 0), 255)) }
                }
            }
            t.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, slice: l, withBytes: px, bytesPerRow: n * 4, bytesPerImage: px.count)
        }
        mips(t)
        return t
    }()

    /// The photos are a little pale, and slopes that lay in shade when the plane flew over are dark blue. Used by everything that takes its colour from them.
    static let graded = """
    float3 graded(float3 photo) {
        float dim = dot(photo, float3(0.3, 0.6, 0.1)), blue = smoothstep(0.80, 1.05, photo.b / max(photo.g, 0.004)) * (1.0 - smoothstep(0.07, 0.20, dim));
        photo = mix(photo, photo * float3(1.95, 2.05, 1.20) + float3(0.004, 0.007, 0.0), blue);
        float lum = dot(photo, float3(0.3, 0.6, 0.1));
        // The camera turned hay pink and asphalt lilac: hay leans back to straw, and nothing on the ground is magenta
        float ground = 1.0 - smoothstep(0.38, 0.58, lum), hay = smoothstep(0.02, 0.14, (photo.r - photo.b) / max(lum, 0.01)) * (1.0 - smoothstep(1.02, 1.12, photo.g / max(photo.r, 0.01)));
        photo = mix(photo, lum * float3(1.05, 1.06, 0.58), hay * ground * 0.48);
        photo.g = mix(photo.g, max(photo.g, (photo.r + photo.b) * 0.5), ground);
        photo.b = mix(photo.b, min(photo.b, photo.g * 0.92), ground);
        float3 c = max(mix(float3(lum), photo, mix(1.42, 0.95, smoothstep(0.15, 0.50, lum))), 0.0);
        c *= mix(1.32, 0.62, smoothstep(0.04, 0.50, lum));
        // Concrete, gravel and dust are a plain warm grey
        float cl = dot(c, float3(0.3, 0.6, 0.1)), dull = 1.0 - smoothstep(0.14, 0.36, (max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b))) / max(cl, 0.01));
        c = mix(c, cl * float3(1.05, 1.0, 0.86), dull * ground * 0.9);
        return c / max(1.0, max(c.r, max(c.g, c.b)) / 0.62);
    }
    """
}

/// Roads and tracks of a real map as distances to their edge, so they stay crisp however close you come.
final class Roads {
    static let step: Float = 2, n = 4801, reach: Float = 4
    let edge: MTLTexture
    /// On the 4 m grid: 255 where the nearest road is paved, 0 for tracks and paths.
    let paved: [UInt8]

    init(_ dir: URL) {
        let n = Roads.n, step = Roads.step, half = RealMap.half, reach = Roads.reach, m = RealMap.n
        let list = (try? Data(contentsOf: dir.appendingPathComponent("roads.json"))).flatMap { try? JSONDecoder().decode([[Float]].self, from: $0) } ?? []
        var d = [UInt8](repeating: 255, count: n * n), kind = [UInt8](repeating: 0, count: m * m)
        // Bands of rows are independent, so each core takes some
        let bands = 24, rows = (n + bands - 1) / bands
        d.withUnsafeMutableBufferPointer { db in kind.withUnsafeMutableBufferPointer { kb in
            let o = db.baseAddress!, q = kb.baseAddress!
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                let top = band * rows, end = min(top + rows, n)
                for r in list where r.count >= 6 {
                    let w = r[0] / 2, far = w + reach
                    var k = 2
                    while k + 3 < r.count {
                        let a = V2(r[k], r[k + 1]), b = V2(r[k + 2], r[k + 3]), e = b - a, l2 = max(length_squared(e), 1e-4)
                        k += 2
                        let j0 = max(Int(((min(a.y, b.y) - far + half) / step).rounded(.up)), top), j1 = min(Int((max(a.y, b.y) + far + half) / step), end - 1)
                        let i0 = max(Int(((min(a.x, b.x) - far + half) / step).rounded(.up)), 0), i1 = min(Int((max(a.x, b.x) + far + half) / step), n - 1)
                        if j0 > j1 || i0 > i1 { continue }
                        for j in j0...j1 { for i in i0...i1 {
                            let p = V2(Float(i), Float(j)) * step - half, u = clamp(dot(p - a, e) / l2, 0, 1), s = distance(p, a + e * u) - w
                            let v = UInt8(clamp((s / reach + 1) * 127.5, 0, 255))
                            if v < o[j * n + i] {
                                o[j * n + i] = v
                                if i % 2 == 0, j % 2 == 0 { q[j / 2 * m + i / 2] = r[1] > 0 ? 255 : 0 }
                            }
                        } }
                    }
                }
            }
        } }
        edge = Look.texture(n, n, .r8Unorm, bytes: d, row: n, mips: false)
        paved = kind
    }
}
