import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

/// A real place: heights, tree cover, aerial photo, buildings and lifts, prepared by tools/maps.py from IGN open data.
final class RealMap {
    struct Info: Decodable {
        struct Lift: Decodable { var name: String, kind: String, pts: [Float] }
        struct Peak: Decodable {
            var name: String, pos: V2, alt: Float
            init(from d: Decoder) throws { var c = try d.unkeyedContainer(); name = try c.decode(String.self); pos = V2(try c.decode(Float.self), try c.decode(Float.self)); alt = try c.decode(Float.self) }
        }
        struct Start: Decodable { var name: String, pos: [Float], look: Float }
        var starts: [Start]?
        var name: String, place: String, base: Float, lake: Bool, launch: [Float], look: Float, field: [Float], day: Float, cloud: Float
        var buildings: [[Float]], cables: [Lift], peaks: [Peak], spots: [[Float]]
    }
    static let ids = ["midi", "surcou", "forclaz", "plaine", "hilaire"]
    static let half: Float = 4800, step: Float = 4, n = 2401, far: Float = 16000, farStep: Float = 25, farN = 1281, foreignStep: Float = 50, foreignN = 641
    /// Next to the app's other resources, or in the project folder during development.
    static func folder(_ id: String) -> URL? {
        [Bundle.main.resourceURL?.appendingPathComponent("Maps/\(id)"), URL(fileURLWithPath: "Maps/\(id)")].compactMap { $0 }
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("map.json").path) }
    }
    static var available: [String] { ids.filter { folder($0) != nil } }

    let id: String, dir: URL, info: Info
    let fine: [Float]
    /// Heights every metre around launch and landing, when the map has them.
    let sharp: [[Float]]
    let farHeights: [Float], foreign: [UInt8], wet: [UInt8]
    /// Height of trees in fifths of a metre.
    var canopy: [UInt8]
    /// Which building covers a point: its number plus one, 0 for none. And how high each one reaches, known once the ground is.
    private(set) var roofs: [UInt16]
    private(set) var tops: [Float] = []

    init?(_ id: String) {
        guard let dir = RealMap.folder(id), let j = try? Data(contentsOf: dir.appendingPathComponent("map.json")), let info = try? JSONDecoder().decode(Info.self, from: j) else { return nil }
        func inflate(_ f: String) -> Data? {
            // Foundation wants the bare stream, without the zlib header and checksum.
            guard let d = try? Data(contentsOf: dir.appendingPathComponent(f)), d.count > 6 else { return nil }
            return try? (d.subdata(in: 2..<(d.count - 4)) as NSData).decompressed(using: .zlib) as Data
        }
        func heights(_ f: String, _ n: Int) -> [Float]? {
            guard let d = inflate(f), d.count == n * n * 2 else { return nil }
            return d.withUnsafeBytes { $0.bindMemory(to: UInt16.self).map { Float($0) / 10 - 100 } }
        }
        guard let h = heights("ground.z", RealMap.n), var f = heights("far25.z", RealMap.farN) ?? heights("far.z", RealMap.foreignN).map(RealMap.doubled), let c = inflate("trees.z"), let o = inflate("foreign.z"), let wt = inflate("water.z") else { return nil }
        if info.lake { for i in f.indices { if abs(f[i]) < 1.6 { f[i] = -3 } else if f[i] < 1 { f[i] = 1 } } }        // only the lake lies at its own level
        struct Detail: Decodable { var step: Float, origins: [Float] }
        let detail = (try? Data(contentsOf: dir.appendingPathComponent("detail.json"))).flatMap { try? JSONDecoder().decode(Detail.self, from: $0) }
        let patches = (detail?.origins ?? []).enumerated().compactMap { k, o -> [Float]? in
            guard let d = inflate("fine\(k).z"), d.count == World.Patch.n * World.Patch.n * 2 else { return nil }
            return d.withUnsafeBytes { $0.bindMemory(to: UInt16.self).map { Float($0) * detail!.step + o } }
        }
        sharp = patches.count == info.spots.count ? patches : []
        self.id = id; self.dir = dir; self.info = info
        fine = h; farHeights = f; canopy = [UInt8](c); foreign = [UInt8](o); wet = [UInt8](wt)
        roofs = [UInt16](repeating: 0, count: h.count)
        for (index, b) in info.buildings.enumerated() {
            let q = stride(from: 1, to: b.count - 1, by: 2).map { V2(b[$0], b[$0 + 1]) }
            let lo = q.reduce(q[0]) { simd_min($0, $1) }, hi = q.reduce(q[0]) { simd_max($0, $1) }
            func cell(_ v: Float) -> Int { min(max(Int((v + RealMap.half) / RealMap.step), 0), RealMap.n - 1) }
            for j in cell(lo.y)...cell(hi.y) { for i in cell(lo.x)...cell(hi.x) {
                let p = V2(Float(i), Float(j)) * RealMap.step - RealMap.half
                if RealMap.inside(p, q) { roofs[j * RealMap.n + i] = UInt16(index + 1) }
            } }
        }
    }
    /// The older 50 m backdrop, stretched to the grid of the new one.
    private static func doubled(_ a: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: farN * farN)
        for j in 0..<farN { for i in 0..<farN {
            let y = min(j / 2, foreignN - 1), x = min(i / 2, foreignN - 1), y1 = min(y + j % 2, foreignN - 1), x1 = min(x + i % 2, foreignN - 1)
            out[j * farN + i] = (a[y * foreignN + x] + a[y * foreignN + x1] + a[y1 * foreignN + x] + a[y1 * foreignN + x1]) / 4
        } }
        return out
    }
    static func inside(_ p: V2, _ q: [V2]) -> Bool {
        var a = false, j = q.count - 1
        for i in q.indices {
            if (q[i].y > p.y) != (q[j].y > p.y), p.x < (q[j].x - q[i].x) * (p.y - q[i].y) / (q[j].y - q[i].y) + q[i].x { a.toggle() }
            j = i
        }
        return a
    }
    private func at(_ g: [UInt8], _ p: V2) -> Float {
        let q = (p + RealMap.half) / RealMap.step
        guard q.x >= 0, q.y >= 0, q.x < Float(RealMap.n - 1), q.y < Float(RealMap.n - 1) else { return 0 }
        return Float(g[Int(q.y + 0.5) * RealMap.n + Int(q.x + 0.5)]) / 5
    }
    func trees(_ p: V2) -> Float { at(canopy, p) }
    /// Altitude of the roof over a point, or nil beside the buildings.
    func roof(_ p: V2) -> Float? {
        let q = (p + RealMap.half) / RealMap.step
        guard q.x >= 0, q.y >= 0, q.x < Float(RealMap.n - 1), q.y < Float(RealMap.n - 1) else { return nil }
        let k = roofs[Int(q.y + 0.5) * RealMap.n + Int(q.x + 0.5)]
        return k == 0 ? nil : tops.isEmpty ? 0 : tops[Int(k) - 1]
    }
    /// Same rule as the walls that are drawn: up from the highest corner, plus half the gable of a small house.
    func raise(_ height: (Float, Float) -> Float) {
        tops = info.buildings.map { b in
            let q = stride(from: 1, to: b.count - 1, by: 2).map { V2(b[$0], b[$0 + 1]) }, base = q.map { height($0.x, $0.y) }.max()!
            let gable: Float = q.count == 4 ? clamp(min(distance(q[0], q[1]), distance(q[1], q[2])) * 0.135, 0.5, 2.5) : 0
            return base + clamp(b[0], 2.5, 60) + gable
        }
    }
    /// Coarse height anywhere in the backdrop.
    func distant(_ p: V2) -> Float {
        let m = RealMap.farN, q = simd_clamp((p + RealMap.far) / RealMap.farStep, V2(), V2(repeating: Float(m - 1) - 0.001)), i = Int(q.x), j = Int(q.y), f = q - V2(Float(i), Float(j))
        let k = j * m + i
        return lerp(lerp(farHeights[k], farHeights[k + 1], f.x), lerp(farHeights[k + m], farHeights[k + m + 1], f.x), f.y)
    }

    // MARK: Pictures
    func thumbnail(_ file: String, _ px: Int) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(dir.appendingPathComponent(file) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: px] as CFDictionary)
    }
    /// An aerial photo as a compressed texture with all its smaller versions.
    /// The packed result is kept in the caches folder, so only the first visit has to do the work.
    func texture(_ file: String, tint: ((Int, Int, Int) -> V3?)? = nil) -> MTLTexture {
        let src = dir.appendingPathComponent(file), at = try? FileManager.default.attributesOfItem(atPath: src.path)
        let size = (at?[.size] as? Int) ?? 0, date = Int((at?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("local.parapslop.game")
        let kept = folder.appendingPathComponent("\(id)-\(file)-\(size)-\(date).bc1")
        func sizes(_ n: Int) -> [Int] { var a = [n], k = n; while k > 1 { k /= 2; a.append(k) }; return a }
        func blank(_ n: Int) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bc1_rgba_srgb, width: n, height: n, mipmapped: true)
            d.usage = .shaderRead
            return Look.device.makeTexture(descriptor: d)!
        }
        if let d = try? Data(contentsOf: kept, options: .mappedIfSafe), d.count > 8 {
            let n = Int(d.withUnsafeBytes { $0.load(as: UInt32.self) }), want = sizes(n).reduce(8) { $0 + max(1, ($1 + 3) / 4) * max(1, ($1 + 3) / 4) * 8 }
            if n > 0, n <= 16384, d.count == want {
                let t = blank(n)
                d.withUnsafeBytes { b in
                    var o = 8
                    for (l, k) in sizes(n).enumerated() { let m = max(1, (k + 3) / 4); t.replace(region: MTLRegionMake2D(0, 0, k, k), mipmapLevel: l, withBytes: b.baseAddress! + o, bytesPerRow: m * 8); o += m * m * 8 }
                }
                return t
            }
        }
        guard let s = CGImageSourceCreateWithURL(dir.appendingPathComponent(file) as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return Look.texture(4, 4, .rgba8Unorm_srgb, bytes: [UInt8](repeating: 120, count: 64), row: 16, mips: false)
        }
        var n = img.width
        var px = [UInt8](repeating: 0, count: n * n * 4)
        px.withUnsafeMutableBytes { b in
            let c = CGContext(data: b.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.interpolationQuality = .none
            c.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        if let tint {
            for j in 0..<n { for i in 0..<n { if let v = tint(i, j, n) { for k in 0..<3 { px[(j * n + i) * 4 + k] = UInt8(clamp(pow(v[k], 1 / 2.2) * 255, 0, 255)) } } } }
        }
        let t = blank(n)
        var keep = Data(); withUnsafeBytes(of: UInt64(n)) { keep.append(contentsOf: $0) }
        for level in 0..<t.mipmapLevelCount {
            let m = max(1, (n + 3) / 4)
            var out = [UInt64](repeating: 0, count: m * m)
            px.withUnsafeBufferPointer { p in out.withUnsafeMutableBufferPointer { o in
                let src = p.baseAddress!, dst = o.baseAddress!, size = n
                DispatchQueue.concurrentPerform(iterations: m) { y in for x in 0..<m { dst[y * m + x] = RealMap.block(src, size, x * 4, y * 4) } }
            } }
            t.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: level, withBytes: out, bytesPerRow: m * 8)
            out.withUnsafeBytes { keep.append(contentsOf: $0) }
            if n == 1 { break }
            let h = n / 2
            var half = [UInt8](repeating: 255, count: h * h * 4)
            px.withUnsafeBufferPointer { p in half.withUnsafeMutableBufferPointer { o in
                let a = p.baseAddress!, b = o.baseAddress!, w = n * 4
                DispatchQueue.concurrentPerform(iterations: h) { y in for x in 0..<h { for k in 0..<3 {
                    let i = (y * 2) * w + x * 8 + k
                    b[(y * h + x) * 4 + k] = UInt8((Int(a[i]) + Int(a[i + 4]) + Int(a[i + w]) + Int(a[i + w + 4]) + 2) / 4)
                } } }
            } }
            px = half; n = h
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? keep.write(to: kept, options: .atomic)
        return t
    }
    /// Packs 4 x 4 pixels into 8 bytes: two end colours along the brightest-to-darkest line, and two bits per pixel.
    private static func block(_ s: UnsafePointer<UInt8>, _ n: Int, _ x0: Int, _ y0: Int) -> UInt64 {
        var lo = SIMD3<Int32>(repeating: 255), hi = SIMD3<Int32>(repeating: 0)
        var c = (0..<16).reduce(into: [SIMD3<Int32>]()) { a, _ in a.append(SIMD3()) }
        for k in 0..<16 {
            let i = (min(y0 + k / 4, n - 1) * n + min(x0 + k % 4, n - 1)) * 4
            let v = SIMD3<Int32>(Int32(s[i]), Int32(s[i + 1]), Int32(s[i + 2]))
            c[k] = v
            lo = pointwiseMin(lo, v); hi = pointwiseMax(hi, v)
        }
        let inset = (hi &- lo) &>> 4
        lo = lo &+ inset; hi = hi &- inset
        func pack(_ v: SIMD3<Int32>) -> UInt16 { UInt16(((v.x * 31 + 127) / 255) << 11 | ((v.y * 63 + 127) / 255) << 5 | ((v.z * 31 + 127) / 255)) }
        var a = pack(hi), b = pack(lo)
        if a == b { return UInt64(a) | UInt64(b) << 16 }
        let swap = a < b
        if swap { (a, b) = (b, a) }
        let d = hi &- lo, len = max(d.x * d.x + d.y * d.y + d.z * d.z, 1)
        var bits: UInt32 = 0
        for k in 0..<16 {
            let v = c[k] &- lo, t = (v.x * d.x + v.y * d.y + v.z * d.z) * 6 / len        // 0 dark ... 6 bright
            let q: UInt32 = t >= 5 ? 0 : t >= 3 ? 2 : t >= 1 ? 3 : 1
            bits |= (swap ? [1, 0, 3, 2][Int(q)] : q) << UInt32(k * 2)
        }
        return UInt64(a) | UInt64(b) << 16 | UInt64(bits) << 32
    }
}
