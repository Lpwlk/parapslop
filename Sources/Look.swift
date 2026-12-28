import SceneKit
import Metal
import simd

/// GPU resources and shaders shared by the whole scene.
enum Look {
    static let device = MTLCreateSystemDefaultDevice()!
    static let queue = device.makeCommandQueue()!

    static func texture(_ w: Int, _ h: Int, _ f: MTLPixelFormat, bytes: UnsafeRawPointer, row: Int, mips: Bool) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: mips)
        d.usage = .shaderRead
        let t = device.makeTexture(descriptor: d)!
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: row)
        if mips { Look.mips(t) }
        return t
    }
    static func mips(_ t: MTLTexture) {
        let cb = queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
        b.generateMipmaps(for: t); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
    }

    static var noise: MTLTexture { baked.0 }
    /// Slopes of the first two noise channels: rg for soft, ba for craggy.
    static var slopes: MTLTexture { baked.1 }
    /// Tileable noise. r: soft clouds, g: craggy ridges, b: fine grain, a: cracks between cells.
    private static let baked: (MTLTexture, MTLTexture) = {
        let n = 512
        var px = [UInt8](repeating: 0, count: n * n * 4), field = [V2](repeating: V2(), count: n * n)
        func hash(_ x: Int, _ y: Int, _ k: Int) -> Float {
            var h = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263 &+ k &* 1274126177)
            h = (h ^ (h >> 13)) &* 1274126177
            return Float((h ^ (h >> 16)) & 0xFFFF) / 65535
        }
        func value(_ u: Float, _ v: Float, _ per: Int, _ k: Int) -> Float {
            let x = u * Float(per), y = v * Float(per), i = Int(x), j = Int(y)
            var fx = x - Float(i), fy = y - Float(j)
            func ease(_ t: Float) -> Float { let a: Float = t * 6 - 15, b: Float = t * a + 10; return t * t * t * b }
            fx = ease(fx); fy = ease(fy)
            func h(_ a: Int, _ b: Int) -> Float { hash(a % per, b % per, k) }
            return lerp(lerp(h(i, j), h(i + 1, j), fx), lerp(h(i, j + 1), h(i + 1, j + 1), fx), fy)
        }
        px.withUnsafeMutableBufferPointer { out in field.withUnsafeMutableBufferPointer { fb in
            let o = out.baseAddress!, fo = fb.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { j in
                for i in 0..<n {
                    let u = Float(i) / Float(n), v = Float(j) / Float(n)
                    var soft: Float = 0, crag: Float = 0, grain: Float = 0, a: Float = 0.5
                    for q in 0..<6 {
                        soft += a * value(u, v, 4 << q, q)
                        let c = 1 - abs(2 * value(u, v, 5 << q, 20 + q) - 1)
                        crag += a * c * c
                        a *= 0.5
                    }
                    grain = 0.5 * value(u, v, 64, 40) + 0.3 * value(u, v, 128, 41) + 0.2 * value(u, v, 256, 42)
                    // Distance between the two nearest cell centres
                    let per = 12, x = u * Float(per), y = v * Float(per)
                    var d1: Float = 9, d2: Float = 9
                    for dj in -1...1 { for di in -1...1 {
                        let ci = Int(x) + di, cj = Int(y) + dj, wi = (ci + per) % per, wj = (cj + per) % per
                        let d = hypot(Float(ci) + hash(wi, wj, 50) - x, Float(cj) + hash(wi, wj, 51) - y)
                        if d < d1 { d2 = d1; d1 = d } else if d < d2 { d2 = d }
                    } }
                    let p = (j * n + i) * 4
                    fo[j * n + i] = V2(soft * 1.75, crag * 1.15)
                    for (k, val) in [(soft - 0.5) * 1.75 + 0.5, crag * 1.15, (grain - 0.5) * 1.5 + 0.5, (d2 - d1) * 1.6].enumerated() { o[p + k] = UInt8(clamp(val, 0, 1) * 255) }
                }
            }
        } }
        var sl = [Int16](repeating: 0, count: n * n * 4)
        for j in 0..<n { for i in 0..<n {
            let dx = (field[j * n + (i + 1) % n] - field[j * n + (i + n - 1) % n]) * Float(n) / 2, dy = (field[(j + 1) % n * n + i] - field[(j + n - 1) % n * n + i]) * Float(n) / 2
            for (k, v) in [dx.x, dy.x, dx.y, dy.y].enumerated() { sl[(j * n + i) * 4 + k] = Int16(clamp(v / 64, -1, 1) * 32767) }
        } }
        return (texture(n, n, .rgba8Unorm, bytes: px, row: n * 4, mips: true), texture(n, n, .rgba16Snorm, bytes: sl, row: n * 8, mips: true))
    }()
    /// Random texels arranged so one fetch gives smooth 3D noise.
    static let random: MTLTexture = {
        var r = RNG(99)
        let v = (0..<65536).map { _ in UInt8(r.f(0, 255)) }
        var px = [UInt8](repeating: 0, count: 131072)
        for y in 0..<256 { for x in 0..<256 { px[(y * 256 + x) * 2] = v[y * 256 + x]; px[(y * 256 + x) * 2 + 1] = v[((y + 17) & 255) * 256 + ((x + 37) & 255)] } }
        return texture(256, 256, .rg8Unorm, bytes: px, row: 512, mips: false)
    }()
    static func prop(_ t: MTLTexture) -> SCNMaterialProperty { SCNMaterialProperty(contents: t) }

    // MARK: Live light values
    private static let lit = NSHashTable<SCNMaterial>.weakObjects()
    private(set) static var sunDir = V3(0, 1, 0), sunCol = V3(1, 1, 1), skyCol = V3(1, 1, 1)
    /// Materials whose shaders read sunDir, sunCol and skyCol.
    /// New places are built in the background while the current one is still being drawn.
    private static let guardLit = NSLock()
    static func follow(_ m: SCNMaterial) { guardLit.lock(); lit.add(m); push(m); guardLit.unlock() }
    private static func push(_ m: SCNMaterial) {
        for (k, v) in [("sunDir", sunDir), ("sunCol", sunCol), ("skyCol", skyCol), ("volK", volK), ("coverK", coverK)] { m.setValue(NSValue(scnVector3: SCNVector3(v)), forKey: k) }
        if !tuned.contains(m) {
            tuned.add(m)
            for (k, v) in [("hazeK", tuning.haze), ("crisp", tuning.crisp), ("shadeFrom", tuning.shadow.reach), ("cloudSteps", tuning.cloudSteps), ("treeReach", tuning.treeReach), ("treeShade", tuning.shadow.reach)] { m.setValue(NSNumber(value: v), forKey: k) }
            if let c = cells, let o = cover { m.setValue(prop(c), forKey: "volT"); m.setValue(prop(o), forKey: "coverT") }
        }
    }
    /// Settings the shaders read, sent once after each change.
    private static var tuning = Settings()
    private static let tuned = NSHashTable<SCNMaterial>.weakObjects()
    static func tune(_ s: Settings, _ v: Volume) {
        guardLit.lock(); defer { guardLit.unlock() }
        v.resize(s.volume3D); cells = v.cells; cover = v.cover
        tuning = s; tuned.removeAllObjects()
        for m in lit.allObjects { push(m) }
    }
    private static var cells: MTLTexture?, cover: MTLTexture?, volK = V3(1, 1, 1), coverK = V3(0, 1, 0)
    static func light(_ d: V3, _ sun: V3, _ sky: V3, open: V2, clouds: V3) {
        guardLit.lock(); defer { guardLit.unlock() }
        volK = V3(open.x, open.y, 1 / Volume.reach); coverK = clouds
        sunDir = d; sunCol = sun; skyCol = sky
        for m in lit.allObjects { push(m) }
    }

    // MARK: Shader pieces
    static let lightArgs = "float3 sunDir;\n float3 sunCol;\n float3 skyCol;\n float hazeK;\n float crisp;\n float shadeFrom;\n float cloudSteps;\n float3 volK;\n float3 coverK;\n texture3d<float, access::sample> volT;\n texture2d<float, access::sample> coverT;\n"
    /// Where a point of the view lies in the grid of lit air. volK: half width and height of the view as tangents, 1 / reach.
    static let volume = """
    constexpr sampler volS(filter::linear, address::clamp_to_edge);
    float3 volAt(float3 v, float3 k, uint depth) { return float3(v.xy / max(-v.z, 1e-3) / k.xy * 0.5 + 0.5, pow(clamp(length(v) * k.z, 0.0, 1.0), 0.33333) - 0.5 / float(depth)); }
    """
    /// Shadow of the clouds overhead, 0 to 1. coverK: height of the clouds, half the size of the map, strength.
    static let overcast = "coverT.sample(coverS, (wp.xz + sunDir.xz / max(sunDir.y, 0.10) * (coverK.x - wp.y)) / (2.0 * coverK.y) + 0.5).r * coverK.z"
    /// Three-sided texture lookups that skip the sides that do not count, and the matching slope of the relief.
    static let tri = """
    constexpr sampler triS(filter::linear, mip_filter::linear, address::repeat);
    float4 triTex(texture2d<float, access::sample> t, float3 p, float3 w, float3 dx, float3 dy) {
        float4 c = float4(0.0);
        if (w.x > 0.03) c += w.x * t.sample(triS, p.zy, gradient2d(dx.zy, dy.zy));
        if (w.y > 0.03) c += w.y * t.sample(triS, p.xz, gradient2d(dx.xz, dy.xz));
        if (w.z > 0.03) c += w.z * t.sample(triS, p.xy, gradient2d(dx.xy, dy.xy));
        return c;
    }
    float3 triSlope(texture2d<float, access::sample> t, float3 p, float3 w, float3 dx, float3 dy, float2 mixv) {
        float3 g = float3(0.0);
        if (w.x > 0.03) { float4 s = t.sample(triS, p.zy, gradient2d(dx.zy, dy.zy)); float2 q = s.rg * mixv.x + s.ba * mixv.y; g += w.x * float3(0.0, q.y, q.x); }
        if (w.y > 0.03) { float4 s = t.sample(triS, p.xz, gradient2d(dx.xz, dy.xz)); float2 q = s.rg * mixv.x + s.ba * mixv.y; g += w.y * float3(q.x, 0.0, q.y); }
        if (w.z > 0.03) { float4 s = t.sample(triS, p.xy, gradient2d(dx.xy, dy.xy)); float2 q = s.rg * mixv.x + s.ba * mixv.y; g += w.z * float3(q.x, q.y, 0.0); }
        return g * 64.0;
    }
    float3 sideWeights(float3 n, float k) { float3 w = pow(abs(n), k); w = max(w / (w.x + w.y + w.z) - 0.03, 0.0); return w / (w.x + w.y + w.z); }
    """
    /// Surface grain for props, cloth and plants, mapped from three sides in object space.
    static let grain = """
    #pragma arguments
    texture2d<float, access::sample> noiseT;
    texture2d<float, access::sample> slopeT;
    float grain;
    float relief;
    #pragma declaration
    \(tri)
    #pragma body
    float3 op = (scn_node.inverseModelViewTransform * float4(_surface.position, 1.0)).xyz / grain;
    float3 on = normalize((scn_node.inverseModelViewTransform * float4(_surface.normal, 0.0)).xyz), ow = sideWeights(on, 4.0), ox = dfdx(op), oy = dfdy(op);
    float4 gr = triTex(noiseT, op, ow, ox, oy);
    _surface.diffuse.rgb *= 0.80 + gr.r * 0.26 + gr.b * 0.16;
    _surface.roughness = clamp(_surface.roughness + (gr.g - 0.4) * 0.25, 0.05, 1.0);
    float3 gg = triSlope(slopeT, op, ow, ox, oy, float2(0.025, 0.008) * relief);
    _surface.normal = normalize((scn_node.modelViewTransform * float4(normalize(on - gg + on * dot(on, gg)), 0.0)).xyz);
    """
    /// How much turf grows at a spot. Used by the ground shader and by the grass blades, so they agree.
    static let turf = """
    float turfAt(float y, float up, float nB, float nC, float4 data) {
        float mott = (nB - 0.5) * 0.5 + (nC - 0.5) * 0.35;
        float gravel = max(smoothstep(170.0, 270.0, y + mott * 190.0), smoothstep(0.60, 0.70, nB + (nC - 0.5) * 0.5 + (0.9 - up) * 0.6));
        float t = 1.0 - gravel;
        t *= smoothstep(0.64, 0.75, up + mott * 0.16) * smoothstep(1.0, 4.0, y + mott * 3.0);
        t = max(t, data.b);
        return t * (1.0 - smoothstep(0.3, 0.6, data.g)) * smoothstep(0.02, 0.12, data.r);
    }
    """

    static func lin(_ h: Int) -> String { let c = Mesh.rgb(h); return "float3(\(c.x), \(c.y), \(c.z))" }

    static let groundArgs = """
    #pragma arguments
    texture2d<float, access::sample> noiseT;
    texture2d<float, access::sample> slopeT;
    texture2d<float, access::sample> dataT;
    texture2d<float, access::sample> litT;
    \(lightArgs)
    """
    static func ground(_ w: World) -> String { """
    \(groundArgs)
    #pragma declaration
    \(turf)
    \(tri)
    #pragma body
    constexpr sampler rs(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    constexpr sampler cs(filter::linear, address::clamp_to_edge);
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 wn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
    float4 data = dataT.sample(cs, wp.xz / \(w.half * 2) + 0.5);        // r woods, g ice, b hay, a openness to the sky
    float far = length(_surface.position), up = wn.y, y = wp.y;
    float nA = noiseT.sample(rs, wp.xz / 1500.0).r, nB = noiseT.sample(rs, wp.xz / 210.0 + 0.3).r, nC = noiseT.sample(rs, wp.xz / 47.0).r;
    float4 d1 = noiseT.sample(rs, wp.xz / 11.0), d2 = noiseT.sample(rs, wp.xz / 2.7);
    float mott = (nB - 0.5) * 0.5 + (nC - 0.5) * 0.35;
    // A second, rotated lookup hides the repeat of the ground texture
    float2 rot = float2(0.8 * wp.x - 0.6 * wp.z, 0.6 * wp.x + 0.8 * wp.z);
    d1.r = mix(d1.r, noiseT.sample(rs, rot / 29.0).r, 0.35 + 0.65 * smoothstep(60.0, 300.0, far));
    float close = 1.0 - smoothstep(40.0, 320.0, far);

    // Rock, mapped from three sides so cliffs are never stretched
    float3 tw = sideWeights(wn, 5.0), px = dfdx(wp), py = dfdy(wp);
    float4 r1 = triTex(noiseT, wp / 62.0, tw, px / 62.0, py / 62.0);
    float4 r2 = triTex(noiseT, wp / 13.0, tw, px / 13.0, py / 13.0);
    float4 r3 = far < 500.0 ? triTex(noiseT, wp / 2.9, tw, px / 2.9, py / 2.9) : float4(0.5);
    float3 sRock = triSlope(slopeT, wp / 62.0, tw, px / 62.0, py / 62.0, float2(0.03, 0.055)) + triSlope(slopeT, wp / 13.0, tw, px / 13.0, py / 13.0, float2(0.035, 0.045));
    if (far < 500.0) sRock += triSlope(slopeT, wp / 2.9, tw, px / 2.9, py / 2.9, float2(0.05, 0.02)) * (1.0 - far / 500.0);
    float4 s1 = slopeT.sample(rs, wp.xz / 11.0) * 64.0, s2 = slopeT.sample(rs, wp.xz / 2.7) * 64.0;
    float3 rock = mix(\(lin(0x9A948C)), \(lin(0x66636A)), smoothstep(0.35, 0.65, nA + mott * 0.4));
    rock = mix(rock, \(lin(0xA57C5E)), smoothstep(0.58, 0.75, noiseT.sample(rs, wp.xz / 2300.0 + 0.4).r) * 0.75);
    float lay = y * 0.13 + nB * 4.0 + (wp.x + wp.z) * 0.012 + r1.r * 1.6;
    float strata = noiseT.sample(rs, float2(lay * 0.11, 0.37)).r;
    float streak = noiseT.sample(rs, float2((wp.x + wp.z) / 260.0 + nC * 0.05, y / 1500.0 + nB * 0.3)).r;
    float wet = smoothstep(0.58, 0.75, streak) * (1.0 - smoothstep(0.45, 0.7, up));
    rock *= (0.55 + strata * 0.45 + r1.g * 0.35) * (0.72 + r2.r * 0.35 + r3.b * 0.2) * mix(1.0, 0.6, wet);
    float crackR = 1.0 - smoothstep(0.0, 0.10, r2.a);
    rock *= 1.0 - crackR * 0.45;

    // Scree and moraine: angular stones
    float stone = smoothstep(0.02, 0.3, d2.a);
    float3 scree = mix(\(lin(0xB3ADA4)), \(lin(0x8B8782)), nB) * (0.55 + 0.35 * stone + d1.r * 0.3) * (0.85 + d2.b * 0.3);

    // Alpine turf dries with height; woods have a dark floor
    float dry = smoothstep(20.0, 210.0, y + mott * 130.0);
    float3 turfC = mix(mix(\(lin(0x6F9142)), \(lin(0x99904F)), dry), \(lin(0x5E6C34)), smoothstep(0.5, 0.75, nC) * 0.6);
    turfC = mix(turfC, \(lin(0x3C5630)), smoothstep(0.42, 0.54, data.r + mott * 0.1) * (1.0 - smoothstep(170.0, 250.0, y)) * 0.85);
    turfC = mix(turfC, mix(\(lin(0x7C9C4A)), \(lin(0x688C40)), nC), data.b);
    turfC *= 0.62 + d1.r * 0.45 + d2.b * 0.32;

    float turf = turfAt(y, up, nB, nC, data);
    float cliff = (1.0 - smoothstep(0.62, 0.74, up + mott * 0.16 + (r2.g - 0.35) * 0.12)) * (1.0 - data.b);
    float3 c = mix(mix(scree, turfC, turf), rock, cliff);
    float2 flat = mix(s1.ba * 0.03 + s2.ba * 0.05, s1.rg * 0.03 + s2.rg * 0.035, turf) * (0.25 + 0.75 * close);
    float3 relief = mix(float3(flat.x, 0.0, flat.y), sRock, cliff);
    float rough = mix(0.95, mix(0.9, 0.72, wet), cliff);

    // Snow: lower on shaded faces, never on cliffs, collecting in the hollows of the rock
    float line = 350.0 + mott * 230.0 + dot(wn.xz, sunDir.xz) * 95.0 + (nA - 0.5) * 120.0;
    float hold = smoothstep(0.47, 0.60, up + mott * 0.12 - (r1.g - 0.35) * 0.22 - (r2.g - 0.35) * 0.14);
    float snow = smoothstep(-25.0, 25.0, y - line - r2.g * 30.0) * hold;
    snow = max(snow, smoothstep(0.62, 0.68, nB + mott * 0.2) * smoothstep(210.0, 330.0, y) * smoothstep(0.7, 0.82, up));
    float drift = noiseT.sample(rs, wp.xz * float2(1.0, 0.35) / 24.0).r;
    float3 white = mix(\(lin(0xD2DAE4)), \(lin(0xB2C3D8)), drift);
    c = mix(c, white, snow);
    float2 sd = slopeT.sample(rs, wp.xz * float2(1.0, 0.35) / 24.0).rg * float2(1.0, 0.35) * 64.0;
    relief = mix(relief, float3(sd.x, 0.0, sd.y) * 0.022 + float3(s1.x, 0.0, s1.y) * 0.014 * close + sRock * 0.12, snow);
    rough = mix(rough, 0.6, snow);

    // Glacier: blue ice cut by crevasses across the flow, dirty near the snout
    float ice = smoothstep(0.35, 0.65, data.g + mott * 0.25);
    float cv = abs(sin(y * 0.24 + nB * 9.0 + nC * 3.0)), cw = noiseT.sample(rs, wp.xz / 260.0).a;
    float crev = max(1.0 - smoothstep(0.0, 0.2, cv), 1.0 - smoothstep(0.0, 0.05, cw)) * smoothstep(0.3, 0.55, nC + 0.15);
    float3 blue = mix(\(lin(0xCFE8F2)), \(lin(0x8FC4DD)), smoothstep(0.3, 0.7, nC)) * (0.85 + d1.r * 0.25);
    blue = mix(blue, \(lin(0x1C6E9C)), crev * 0.9);
    blue = mix(blue, scree, (1.0 - smoothstep(120.0, 190.0, y + mott * 60.0)) * 0.55);
    float firn = smoothstep(380.0, 500.0, y + mott * 120.0) * (1.0 - crev * 0.7);
    blue = mix(blue, white, firn);
    c = mix(c, blue, ice);
    relief = mix(relief, float3(s1.z, 0.0, s1.w) * 0.025 + float3(sd.x, 0.0, sd.y) * 0.03, ice);
    rough = mix(rough, mix(0.28, 0.6, firn), ice);

    // Shore, trodden paths, cloud shadows and hollows
    float shore = 1.0 - smoothstep(0.2, 2.5, y);
    c *= mix(1.0, 0.55, shore);
    rough = mix(rough, 0.35, shore);
    constexpr sampler coverS(filter::linear, address::clamp_to_zero);
    float shade = \(overcast);
    c *= mix(float3(1.0), float3(0.42, 0.48, 0.58), shade) * mix(0.62, 1.0, data.a);
    {
        constexpr sampler ls(filter::linear, address::clamp_to_edge);
        float2 lu = wp.xz / \(w.half * 2) + 0.5;
        float lit = max(abs(lu.x - 0.5), abs(lu.y - 0.5)) < 0.5 ? litT.sample(ls, lu).r : 1.0;
        c *= mix(float3(0.32, 0.38, 0.50), float3(1.0), mix(1.0, lit, clamp(sunCol.r * 1.3 - 0.3, 0.0, 1.0) * smoothstep(shadeFrom * 0.68, shadeFrom * 1.136, length(_surface.position))));
    }
    _surface.diffuse = float4(c, 1.0);
    _surface.roughness = rough;
    _surface.metalness = 0.0;
    _surface.ambientOcclusion = mix(0.45, 1.0, data.a);
    // Snow crystals catch the sun close up
    float glint = step(0.93, noiseT.sample(rs, wp.xz / 0.9).b) * step(0.6, d2.b) * snow * (1.0 - smoothstep(15.0, 90.0, far));
    _surface.emission.rgb += sunCol * glint * 0.8;
    float3 gn = normalize(wn - relief + wn * dot(wn, relief));
    _surface.normal = normalize((scn_frame.viewTransform * float4(gn, 0.0)).xyz);
    """ }
    /// Haze, shafts of light and mist between the eye and a surface. Shares the light arguments its surface shader declares.
    static let longHaze = """
    #pragma declaration
    \(volume)
    #pragma body
    float4 hzF = volT.sample(volS, volAt(_surface.position, volK, volT.get_depth()));
    _output.color.rgb = _output.color.rgb * hzF.a + hzF.rgb;
    """
    /// The same for things whose surface shader has no light arguments.
    static let hazeAlone = longHaze.replacingOccurrences(of: "#pragma declaration", with: "#pragma arguments\n\(lightArgs)\n#pragma declaration")

    /// Real ground. From afar it is the aerial photo; closer in the photo only gives the colour, and scanned materials give the surface.
    static func photoGround(_ w: World) -> String { """
    #pragma arguments
    texture2d<float, access::sample> noiseT;
    texture2d<float, access::sample> slopeT;
    texture2d<float, access::sample> dataT;
    texture2d<float, access::sample> photoT;
    texture2d<float, access::sample> farT;
    texture2d<float, access::sample> tiltT;
    texture2d<float, access::sample> roadT;
    texture2d<float, access::sample> litT;
    texture2d<float, access::sample> litFarT;
    texture2d_array<float, access::sample> matT;
    float standing;
    float sharpen;
    \(lightArgs)
    #pragma declaration
    \(tri)
    \(graded)
    constexpr sampler matS(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    /// x: brightness around 0, yz: slope along the two axes, w: warmth
    float4 scan(texture2d_array<float, access::sample> t, uint k, float2 p, float2 dx, float2 dy, float size) {
        float4 s = t.sample(matS, p / size, k, gradient2d(dx / size, dy / size));
        return (s - 0.5) * float4(2.0, -2.0, 2.0, 2.0);
    }
    /// The same material twice, small and large and turned, so no repeat shows.
    float4 cover(texture2d_array<float, access::sample> t, uint k, float2 p, float2 dx, float2 dy, float size, float wide) {
        float4 a = scan(t, k, p, dx, dy, size);
        const float2x2 r = float2x2(float2(0.8, 0.6), float2(-0.6, 0.8));
        float4 b = scan(t, k, r * p, r * dx, r * dy, size * 5.3);
        b.yz = b.yz * r;
        return mix(a, b, wide) * (1.0 + 0.45 * wide + 0.7 * wide * (1.0 - wide));
    }
    float4 cliffs(texture2d_array<float, access::sample> t, uint k, float3 p, float3 w, float3 dx, float3 dy, float size, thread float3 &g) {
        float4 c = float4(0.0);
        if (w.x > 0.05) { float4 s = scan(t, k, p.zy, dx.zy, dy.zy, size); c += s * w.x; g += w.x * float3(0.0, s.z, s.y); }
        if (w.y > 0.05) { float4 s = scan(t, k, p.xz, dx.xz, dy.xz, size); c += s * w.y; g += w.y * float3(s.y, 0.0, s.z); }
        if (w.z > 0.05) { float4 s = scan(t, k, p.xy, dx.xy, dy.xy, size); c += s * w.z; g += w.z * float3(s.y, s.z, 0.0); }
        return c;
    }
    #pragma body
    constexpr sampler rs(filter::linear, mip_filter::linear, address::repeat);
    constexpr sampler ps(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
    constexpr sampler cs(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 wn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
    float3 px = dfdx(wp), py = dfdy(wp);
    float2 uv = wp.xz / \(w.half * 2) + 0.5, fuv = wp.xz / \(RealMap.far * 2) + 0.5;
    float inner = smoothstep(0.0, 0.012, 0.5 - max(abs(uv.x - 0.5), abs(uv.y - 0.5)));
    float far = length(_surface.position), y = wp.y;
    float2 gx = px.xz / \(w.half * 2), gy = py.xz / \(w.half * 2);
    // Every place reads only the pictures that count there
    float3 photo = float3(0.0), broad = float3(0.0); float4 data = float4(0.0, 0.0, 0.0, 1.0); float lit = 1.0;
    if (inner > 0.0) {
        photo = photoT.sample(ps, uv, gradient2d(gx, gy)).rgb;
        broad = photoT.sample(cs, uv, level(2.6)).rgb;
        data = dataT.sample(cs, uv, level(0.0));
        if (standing < 0.5 && sharpen < 0.5) { float2 sl = tiltT.sample(ps, uv, gradient2d(gx, gy)).rg * 8.0; wn = normalize(mix(wn, normalize(float3(-sl.x, 1.0, -sl.y)), inner)); }
        if (far > shadeFrom * 0.68) { lit = litT.sample(cs, uv, level(0.0)).r; }
    }
    if (inner < 1.0) {
        float3 f = farT.sample(ps, fuv, gradient2d(px.xz / \(RealMap.far * 2), py.xz / \(RealMap.far * 2))).rgb;
        photo = mix(f, photo, inner); broad = mix(f, broad, inner);
        lit = mix(litFarT.sample(cs, fuv, level(0.0)).r, lit, inner);
    }
    float up = wn.y;
    // Parked cars, old shadows and blur leave the picture as you come down: only the colour of the place stays
    float near = 1.0 - smoothstep(120.0, 650.0, far);
    float3 tone = graded(broad), c = mix(graded(photo), tone, near * 0.85);
    float lum = dot(tone, float3(0.3, 0.6, 0.1));
    float low = min(photo.r, min(photo.g, photo.b));
    float snow = smoothstep(0.50, 0.72, low) * (1.0 - standing) * smoothstep(\(1300 - w.seaLevel), \(1700 - w.seaLevel), y);
    float wet = smoothstep(0.35, 0.75, data.b) * inner * (1.0 - standing) * smoothstep(0.90, 0.97, up);
    float woods = smoothstep(0.30, 0.55, data.r) * inner * (1.0 - standing);
    float4 patchy = noiseT.sample(rs, wp.xz / 83.0);
    float cliff = max(1.0 - smoothstep(0.50, 0.68, up + (patchy.g - 0.35) * 0.16), standing);
    cliff *= mix(0.62, 1.0, max(standing, 1.0 - smoothstep(0.3, 0.5, up)));
    float3 relief = float3(0.0);
    float rough = 0.94;

    // Level ground: what grows or lies there follows from the colour of the photo
    float detail = (1.0 - smoothstep(900.0 * crisp, 2200.0 * crisp, far)) * (1.0 - cliff) * (1.0 - wet);
    if (detail > 0.01) {
        float green = smoothstep(0.98, 1.10, tone.g / max(tone.r, 0.01)) * smoothstep(1.05, 1.35, tone.g / max(tone.b, 0.01));
        float grey = (1.0 - smoothstep(0.16, 0.34, (max(tone.r, max(tone.g, tone.b)) - min(tone.r, min(tone.g, tone.b))) / max(lum, 0.02))) * (1.0 - green);
        float high = smoothstep(\(1700 - w.seaLevel), \(2100 - w.seaLevel), y), steep = 1.0 - smoothstep(0.80, 0.93, up);
        float road = 0.0, paved = 0.0;
        if (inner > 0.0 && far < 1400.0) {
            float e = (roadT.sample(cs, uv).r * 2.0 - 1.0) * \(Roads.reach) + (patchy.b - 0.5) * 0.3, aa = max(length(px.xz) + length(py.xz), 0.12) * 0.7;
            paved = step(0.5, data.g);
            road = (1.0 - smoothstep(-aa, aa, e)) * mix(0.75, 1.0, paved) * (1.0 - smoothstep(900.0, 1400.0, far));
        }
        float bare = (1.0 - green) * (1.0 - snow), rest = 1.0 - road;
        float hay = bare * (1.0 - grey) * (1.0 - woods) * rest, turfy = hay * 0.55 * (1.0 - high);
        float yard = bare * grey * (1.0 - max(high, steep)) * (1.0 - woods) * rest;
        float wt[7] = { green * (1.0 - woods) * (1.0 - snow) * rest + turfy, hay - turfy, woods * (1.0 - snow) * rest,
                        max(yard * 0.4, road * (1.0 - paved)), bare * grey * max(high, steep) * (1.0 - woods) * rest, snow * rest, max(yard * 0.6, road * paved) };
        // layer, size in metres, strength of the light and dark, strength of the relief
        const uint id[7] = { 0, 1, 2, 3, 4, 7, 8 };
        const float size[7] = { 3.4, 13.0, 4.2, 3.6, 5.5, 16.0, 4.5 }, deep[7] = { 1.25, 1.05, 0.85, 0.75, 0.95, 0.5, 0.35 }, bump[7] = { 0.80, 0.70, 0.70, 0.60, 0.80, 0.45, 0.25 };
        float wide = smoothstep(15.0, 220.0, far);
        float4 sum = float4(0.0); float all = 0.0;
        for (uint i = 0; i < 7; i++) {
            if (wt[i] < 0.06) { continue; }
            float4 s = cover(matT, id[i], wp.xz, px.xz, py.xz, size[i], wide);
            sum += float4(s.x * deep[i], s.yz * bump[i], s.w) * wt[i]; all += wt[i];
        }
        sum *= detail / max(all, 0.3);
        // Meadows are never one green: broad drifts of drier and richer grass
        float drift = (patchy.r - 0.5) * detail * (1.0 - snow) * (1.0 - road);
        c = mix(c, mix(\(lin(0x5F5D58)), \(lin(0x9A8D74)), 1.0 - paved) * (0.92 + 0.16 * patchy.r), road * detail);
        c *= max(1.0 + sum.x, 0.12) * (1.0 + drift * 0.45);
        // Tufts, a hand to a step wide
        float tufts = min(wt[0] + wt[1], 1.0) * (1.0 - smoothstep(90.0, 320.0, far));
        if (tufts > 0.02) { float4 t = noiseT.sample(rs, wp.xz / 24.0); c *= 1.0 + ((t.b - 0.5) * 0.75 + (t.g - 0.35) * 0.35) * tufts; }
        c.rg *= 1.0 + float2(0.5, -0.35) * (sum.w + drift * 0.4) * (1.0 - snow) * (1.0 - grey);
        relief = float3(sum.y, 0.0, sum.z);
        float grass = min(wt[0] + wt[1], 1.0);
        // Flowers in the high meadows, in drifts
        if (far < 160.0 && grass > 0.3) {
            float4 fl = noiseT.sample(rs, wp.xz / 5.7), dr = noiseT.sample(rs, wp.xz / 61.0 + 0.6);
            float bloom = smoothstep(0.66, 0.74, fl.b) * smoothstep(0.50, 0.64, dr.r) * smoothstep(\(700 - w.seaLevel), \(1000 - w.seaLevel), y) * grass * (1.0 - smoothstep(60.0, 160.0, far));
            c = mix(c, dr.g > 0.36 ? float3(0.50, 0.40, 0.06) : float3(0.52, 0.50, 0.50), bloom * 0.6);
        }
        rough = mix(rough, 0.82, road * paved);
    }

    // Cliffs: a view from above has nothing to say about them
    if (cliff > 0.01) {
        float3 tw = sideWeights(wn, 5.0), g1 = float3(0.0), g2 = float3(0.0);
        float bl = dot(broad, float3(0.3, 0.6, 0.1)), wide = smoothstep(300.0, 2500.0, far);
        // Large faces far away, ledges closer, cracks right in front of you
        float4 r1 = float4(0.0), r2 = float4(0.0), r0 = triTex(noiseT, wp / 410.0, tw, px / 410.0, py / 410.0);
        if (wide > 0.01) { r1 = cliffs(matT, 6, wp.zxy, tw.zxy, px.zxy, py.zxy, 460.0, g1) * wide; g1 = g1.yzx * wide; }
        if (wide < 0.99) { float3 g = float3(0.0); r1 += cliffs(matT, 6, wp, tw, px, py, 95.0, g) * (1.0 - wide); g1 += g * (1.0 - wide); }
        if (far < 1500.0 * crisp) { r2 = cliffs(matT, 5, wp, tw, px, py, 17.0, g2) * (1.0 - smoothstep(700.0 * crisp, 1500.0 * crisp, far)); }
        float3 stone = mix(\(lin(0x8E877F)), \(lin(0x6A6568)), smoothstep(0.35, 0.65, r0.r)) * mix(float3(1.0), clamp(broad / max(bl, 0.02), 0.6, 1.5), 0.5);
        stone = mix(stone, \(lin(0xA08468)), smoothstep(0.55, 0.8, noiseT.sample(rs, wp.xz / 1700.0 + 0.4).r) * 0.5);
        stone *= max(1.0 + r1.x * 0.80, 0.2) * max(1.0 + r2.x * 0.75, 0.2) * (0.74 + r0.g * 0.5);
        stone.rb *= float2(1.0, -1.0) * (r1.w + r2.w) * 0.35 + 1.0;
        \(w.real?.id == "midi" ? "" : """
        // Limestone lies in beds: pale walls and dark bands that wave along the face
        float beds = y / 34.0 + r0.r * 2.6 + (wp.x + wp.z) * 0.0011, bed = noiseT.sample(rs, float2(beds * 0.13, 0.37)).r, seam = noiseT.sample(rs, float2(beds * 0.61, 0.71)).g;
        stone *= mix(1.0, (0.62 + bed * 0.72) * (0.84 + seam * 0.40), 0.85 * (1.0 - standing));
        """)
        float ledge = smoothstep(0.42, 0.62, up + r1.x * 0.16) * smoothstep(\(2300 - w.seaLevel), \(2900 - w.seaLevel), y);
        stone = mix(stone, float3(0.56, 0.60, 0.66), ledge);
        c = mix(c, stone, cliff);
        relief += (g1 * mix(0.75, 0.55, wide) + g2 * 0.6 * (1.0 - smoothstep(700.0 * crisp, 1500.0 * crisp, far))) * cliff * (1.0 - ledge * 0.7);
        snow = mix(snow, ledge, cliff);
    }
    // Woods seen from afar: crowns catch the light unevenly
    float crowns = woods * (1.0 - cliff) * smoothstep(500.0, 1500.0, far);
    if (crowns > 0.01) {
        relief.xz += slopeT.sample(rs, wp.xz / 37.0).ba * 64.0 * 0.035 * crowns;
        float crown = noiseT.sample(rs, wp.xz / 90.0).a;
        c *= mix(1.0, (0.62 + 0.62 * smoothstep(0.02, 0.55, crown)) * (0.80 + 0.40 * patchy.r), crowns * 0.85);
    }
    if (wet > 0.01) {
        // Rivers and ponds: the photo keeps the colour of the bed, the surface mirrors the sky
        float2 flow = scn_frame.time * float2(0.05, 0.03);
        float2 rip = slopeT.sample(rs, wp.xz / 9.0 + flow).ba + slopeT.sample(rs, wp.xz / 5.0 - flow).ba;
        c = mix(c, c * float3(0.42, 0.55, 0.60) + float3(0.005, 0.016, 0.020), wet);
        relief = mix(relief, float3(rip.x, 0.0, rip.y) * 64.0 * 0.007 * (1.0 - smoothstep(200.0, 1500.0, far)), wet);
        snow *= 1.0 - wet;
    }
    constexpr sampler coverS(filter::linear, address::clamp_to_zero);
    float shade = \(overcast);
    float open = mix(1.0, data.a, inner * (1.0 - standing));
    // Shadows of the mountains, beyond the reach of the sharp ones
    c *= mix(float3(0.30, 0.36, 0.48), float3(1.0), mix(1.0, lit, clamp(sunCol.r * 1.3 - 0.3, 0.0, 1.0) * smoothstep(shadeFrom * 0.68, shadeFrom * 1.136, far)));
    c *= mix(float3(1.0), float3(0.42, 0.48, 0.58), shade) * mix(float3(0.46, 0.50, 0.58), float3(1.0), open);
    _surface.diffuse = float4(c, 1.0);
    _surface.roughness = mix(mix(rough, 0.55, snow), 0.07, wet);
    _surface.metalness = 0.0;
    _surface.ambientOcclusion = mix(0.25, 1.0, open);
    if (snow > 0.01 && far < 90.0) {
        float glint = step(0.93, noiseT.sample(rs, wp.xz / 0.9).b) * step(0.6, noiseT.sample(rs, wp.xz / 2.3).b) * snow * (1.0 - smoothstep(15.0, 90.0, far));
        _surface.emission.rgb += sunCol * glint * 0.8;
    }
    float3 gn = normalize(wn - relief + wn * dot(wn, relief));
    _surface.normal = normalize((scn_frame.viewTransform * float4(gn, 0.0)).xyz);
    """ }

    // MARK: Towns
    /// Roofs take their colour from the photo above them; walls get plaster, wood and rows of windows.
    static func town(_ w: World) -> String { """
    #pragma arguments
    texture2d<float, access::sample> noiseT;
    texture2d_array<float, access::sample> matT;
    #pragma body
    constexpr sampler rs(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 wn = (scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz;
    if (abs(wn.y) > 0.25) {
        // The colour of each roof was measured in the photo; tiles and gravel are laid here
        float3 r = _surface.diffuse.rgb; float2 dx = dfdx(wp.xz), dy = dfdy(wp.xz);
        float old = noiseT.sample(rs, wp.xz / 23.0).r;
        if (abs(wn.y) < 0.985) {
            float2 fall = normalize(wn.xz), q = float2(dot(wp.xz, float2(-fall.y, fall.x)) / 0.26, dot(wp.xz, fall) / abs(wn.y) / 0.38);
            float fade = 1.0 - smoothstep(0.25, 0.9, max(fwidth(q.x), fwidth(q.y)));
            float line = floor(q.y); q.x += 0.5 * fmod(abs(line), 2.0);
            float2 f = fract(q); float one = fract(sin(dot(floor(q), float2(12.9898, 78.233))) * 43758.5453);
            r *= mix(1.0, mix(0.62, 1.08, smoothstep(0.0, 0.30, 1.0 - f.y)) * mix(0.80, 1.0, smoothstep(0.0, 0.10, min(f.x, 1.0 - f.x))) * (0.84 + 0.32 * one), fade);
            r *= 0.78 + 0.44 * old;
            _surface.roughness = 0.78;
        } else {
            float g = matT.sample(rs, wp.xz / 4.0, 3, gradient2d(dx / 4.0, dy / 4.0)).r;
            r *= (0.72 + 0.56 * g) * (0.76 + 0.48 * old);
            _surface.roughness = 0.88;
        }
        _surface.diffuse.rgb = r;
    } else {
        float2 q = _surface.diffuseTexcoord, cell = q / float2(3.1, 2.8), f = fract(cell);
        float fade = 1.0 - smoothstep(0.2, 0.7, max(fwidth(cell.x), fwidth(cell.y)));
        float win = step(0.30, f.x) * step(f.x, 0.70) * step(0.32, f.y) * step(f.y, 0.80), frame = step(0.25, f.x) * step(f.x, 0.75) * step(0.27, f.y) * step(f.y, 0.85);
        win *= step(0.0, q.y); frame *= step(0.0, q.y);
        float3 wall = _surface.diffuse.rgb * (q.y > 5.4 ? float3(0.52, 0.40, 0.31) : float3(1.0));
        float3 c = mix(wall, wall * 0.6, (frame - win) * fade);
        _surface.diffuse.rgb = mix(c, float3(0.05, 0.07, 0.10), win * mix(0.25, 1.0, fade));
        // Walls darken towards the ground and under the eaves, and weather unevenly
        _surface.diffuse.rgb *= (0.60 + 0.40 * smoothstep(-0.5, 3.2, q.y)) * (0.86 + 0.28 * noiseT.sample(rs, q / float2(9.0, 21.0)).r);
        _surface.ambientOcclusion = 0.55 + 0.45 * smoothstep(-0.5, 5.0, q.y);
        _surface.roughness = mix(0.9, 0.12, win * fade);
    }
    """ }

    static func water(_ w: World) -> String { """
    #pragma arguments
    texture2d<float, access::sample> noiseT;
    texture2d<float, access::sample> slopeT;
    texture2d<float, access::sample> heightT;
    \(lightArgs)
    #pragma body
    constexpr sampler rs(filter::linear, mip_filter::linear, address::repeat);
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float2 hp = clamp((wp.xz + \(w.half)) / \(w.cell), 0.0, \(w.cells - 1).0);
    uint2 hi = uint2(hp); float2 hf = fract(hp);
    float gh = mix(mix(heightT.read(hi).r, heightT.read(hi + uint2(1, 0)).r, hf.x), mix(heightT.read(hi + uint2(0, 1)).r, heightT.read(hi + uint2(1, 1)).r, hf.x), hf.y);
    float deep = max(-gh, 0.0), tt = scn_frame.time;
    float w1 = noiseT.sample(rs, wp.xz / 23.0 + tt * float2(0.018, 0.011)).r, w2 = noiseT.sample(rs, wp.xz / 9.0 - tt * float2(0.021, 0.027)).r;
    float w3 = noiseT.sample(rs, wp.xz / 3.1 + tt * float2(-0.05, 0.04)).r;
    // Alpine lake: pale over the shallows, a narrow green shelf, then deep blue-green that takes its brightness from the sky
    float3 c = mix(\(lin(0x5F9A8E)), \(lin(0x2C7680)), smoothstep(0.0, 4.5, deep));
    c = mix(c, \(lin(0x11404F)), smoothstep(3.0, 11.0, deep));
    c = mix(c, \(lin(0x0A2C3D)), smoothstep(10.0, 24.0, deep));
    c = mix(\(lin(0x8A9A88)), c, smoothstep(0.0, 1.8, deep));
    float foam = (1.0 - smoothstep(0.05, 0.25 + w2 * 0.35, deep)) * smoothstep(0.35, 0.8, w3 + w1 * 0.3);
    // Cat's paws: gusts roughen the surface in patches that wander with the wind
    float paws = smoothstep(0.42, 0.66, noiseT.sample(rs, wp.xz / float2(900.0, 520.0) + tt * float2(0.0035, 0.002)).r);
    float seenAt = length(_surface.position), calm = mix(0.35, 1.0, paws) * mix(1.0, 0.30, smoothstep(300.0, 4000.0, seenAt));
    _surface.diffuse = float4(mix(c, float3(0.75), foam * 0.45), 1.0);
    _surface.roughness = mix(mix(0.06, 0.20, paws), 0.8, foam);
    _surface.metalness = 0.0;
    float2 ws = slopeT.sample(rs, wp.xz / 23.0 + tt * float2(0.018, 0.011)).rg * 0.6 + slopeT.sample(rs, wp.xz / 9.0 - tt * float2(0.021, 0.027)).rg * 0.6 + slopeT.sample(rs, wp.xz / 3.1 + tt * float2(-0.05, 0.04)).rg * 0.35;
    ws *= calm;
    _surface.normal = normalize((scn_frame.viewTransform * float4(normalize(float3(-ws.x, 1.0, -ws.y)), 0.0)).xyz);
    """ }

    /// The mountains mirrored in the lake: follows the reflected ray over the terrain, then the haze.
    static func mirror(_ w: World) -> String { guard w.real != nil else { return longHaze }; return """
    #pragma arguments
    texture2d<float, access::sample> landT;
    texture2d<float, access::sample> paintT;
    #pragma declaration
    \(volume)
    \(graded)
    #pragma body
    {
        constexpr sampler ls(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float3 wq = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz, vq = normalize((scn_frame.inverseViewTransform * float4(_surface.position, 0.0)).xyz);
        float3 nq = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        nq = normalize(float3(nq.x * 0.5, nq.y, nq.z * 0.5));
        float3 rq = reflect(vq, nq); rq.y = max(rq.y, 0.015); rq = normalize(rq);
        float fres = 0.02 + 0.98 * pow(1.0 - clamp(dot(-vq, nq), 0.0, 1.0), 5.0);
        if (fres > 0.03) {
            float step_ = 45.0, go = 30.0, hit = 0.0, last = 0.0; float3 at = wq;
            for (int i = 0; i < 22; i++) {
                at = wq + rq * go; float2 u = at.xz / \(RealMap.far * 2) + 0.5;
                float ground = landT.sample(ls, u, level(0.0)).r * 6000.0 - 400.0;
                if (ground > at.y) { float b_ = go; for (int j = 0; j < 4; j++) { float m_ = (last + b_) * 0.5; float3 q_ = wq + rq * m_; if (landT.sample(ls, q_.xz / \(RealMap.far * 2) + 0.5, level(0.0)).r * 6000.0 - 400.0 > q_.y) { b_ = m_; } else { last = m_; } } at = wq + rq * b_; go = b_; hit = 1.0; break; }
                last = go; step_ *= 1.24; go += step_;
            }
            if (hit > 0.5) {
                float2 u = at.xz / \(RealMap.far * 2) + 0.5, e_ = float2(1.0 / 1281.0, 0.0);
                float hx = (landT.sample(ls, u + e_.xy, level(0.0)).r - landT.sample(ls, u - e_.xy, level(0.0)).r) * 6000.0, hz = (landT.sample(ls, u + e_.yx, level(0.0)).r - landT.sample(ls, u - e_.yx, level(0.0)).r) * 6000.0;
                float3 gn_ = normalize(float3(-hx, 50.0, -hz));
                float3 land = graded(paintT.sample(ls, u, level(1.0)).rgb) * (sunCol * max(dot(gn_, sunDir), 0.0) * 1.35 + skyCol * 0.55);
                float air_ = exp(-go * hazeK / 16000.0);
                land = mix(skyCol * 0.75, land, air_);
                _output.color.rgb = mix(_output.color.rgb, land, fres * 0.92);
            }
        }
    }
    float4 hzF = volT.sample(volS, volAt(_surface.position, volK, volT.get_depth()));
    _output.color.rgb = _output.color.rgb * hzF.a + hzF.rgb;
    """ }

    // MARK: Clouds
    /// Ray-marched cumulus inside a unit sphere, scaled per cloud. Flat base, billowing top, lit through its own mass.
    static let cloud = """
    #pragma arguments
    texture3d<float, access::sample> billowT;
    \(lightArgs)
    #pragma declaration
    constexpr sampler cloudS(filter::linear, address::repeat);
    /// A dome of billows on a flat base. p: -1 to 1 across the cloud, size: metres per unit.
    float cloudAt(texture3d<float, access::sample> t, float3 p, float3 off, float size, bool fine) {
        float up = p.y + 0.40, h = clamp(up / 1.15, 0.0, 1.0);
        float edge = 1.0 - length(float3(p.x, max(up, 0.0) * 0.80, p.z)) / 0.98;
        float base = smoothstep(-0.05, 0.05, up);
        if (edge < -0.25 || base <= 0.0) { return 0.0; }
        float3 w = p * max(size, 480.0) / 900.0 + off;
        float4 n = t.sample(cloudS, w, level(0.0));
        float d = (edge * 1.55 + (n.r - 0.42) * 0.85 + (n.g - 0.45) * 0.75) * base;
        if (d <= 0.0) { return 0.0; }
        if (fine) {
            // Cauliflower on top, torn wisps below
            float4 m = t.sample(cloudS, w * 3.1 + 0.31, level(0.0)), m2 = t.sample(cloudS, w * 9.7 + 0.13, level(0.0));
            float e = m.g * 0.36 + m.b * 0.26 + m2.g * 0.24 + m2.b * 0.14;
            d -= mix(e, 1.0 - e, clamp(h * 5.0, 0.0, 1.0)) * 0.62 * (1.0 - clamp(d * 0.9, 0.0, 1.0));
        }
        return clamp(d * 2.4, 0.0, 1.0);
    }
    \(volume)
    float lobe(float mu, float g) { return (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * mu, 1.5); }
    #pragma transparent
    #pragma body
    float4x4 toObj = scn_node.inverseModelViewTransform;
    float3 ro = (toObj * float4(0.0, 0.0, 0.0, 1.0)).xyz, rd = normalize((toObj * float4(_surface.position, 1.0)).xyz - ro);
    float3 mid = scn_node.modelTransform[3].xyz, sc = float3(length(scn_node.modelTransform[0].xyz), length(scn_node.modelTransform[1].xyz), length(scn_node.modelTransform[2].xyz));
    float size = (sc.x + sc.y + sc.z) / 3.0, ray = length((scn_node.modelTransform * float4(rd, 0.0)).xyz);       // metres per step of 1
    float3 off = fract(mid * 0.00137) * 7.0 + scn_frame.time * float3(0.0011, 0.0005, 0.0);
    float b = dot(ro, rd), disc = b * b - dot(ro, ro) + 1.0;
    float4 acc = float4(0.0); float seen = 0.0;
    if (disc > 0.0) {
        float t0 = max(-b - sqrt(disc), 0.0), t1 = -b + sqrt(disc), st = max(t1 - t0, 0.0) / cloudSteps;
        float2 pix = floor(_surface.position.xy / _surface.position.z * 1400.0);
        float t = t0 + st * fract(52.9829 * fract(dot(pix, float2(0.06711, 0.00584))));
        float3 sl = normalize((scn_node.inverseModelTransform * float4(sunDir, 0.0)).xyz);
        float3 vd = normalize((scn_frame.inverseViewTransform * float4(_surface.position, 0.0)).xyz);
        float mu = dot(vd, sunDir), k = 0.030 * size;                                                               // how thick the droplets are
        for (int i = 0; i < int(cloudSteps) && acc.a < 0.985; i++, t += st) {
            float3 p = ro + rd * t;
            float d = cloudAt(billowT, p, off, size, true);
            if (d < 0.01) continue;
            // Towards the sun, in growing steps
            float tau = 0.0, s0 = 0.0;
            for (int j = 0; j < 4; j++) { float s1 = 0.06 * exp2(float(j) * 1.15); tau += cloudAt(billowT, p + sl * (s0 + s1) * 0.5, off, size, false) * (s1 - s0); s0 = s1; }
            tau *= k * 1.1;
            // Light that bounces many times goes deeper and forgets where it came from
            float light = 0.0, a0 = 1.0, b0 = 1.0, g0 = 1.0;
            for (int o = 0; o < 3; o++) { light += a0 * exp(-tau * b0) * mix(lobe(mu, 0.62 * g0), lobe(mu, -0.25 * g0), 0.35); a0 *= 0.62; b0 *= 0.32; g0 *= 0.45; }
            float h = clamp((p.y + 0.40) / 1.15, 0.0, 1.0);
            float3 col = sunCol * min(light, 3.4) * 0.80 * (0.60 + 0.40 * (1.0 - exp(-d * 4.0))) + skyCol * (0.26 + 0.42 * h) + sunCol * 0.07 * (1.0 - h);
            float a = 1.0 - exp(-d * st * k * ray / size);
            acc.rgb += (1.0 - acc.a) * a * col;
            seen += (1.0 - acc.a) * a * t;
            acc.a += (1.0 - acc.a) * a;
        }
    }
    if (acc.a > 0.004) {
        // The air between here and the cloud
        float4 fogged = volT.sample(volS, volAt(normalize(_surface.position) * seen / acc.a * ray, volK, volT.get_depth()));
        acc.rgb = acc.rgb * fogged.a + fogged.rgb * acc.a;
    }
    _output.color = acc;
    """

    // MARK: Grass
    private static func span(_ w: World) -> Float { w.real == nil ? 96 : 52 }
    /// One patch of blades that wraps around the camera; the GPU finds the ground and what grows there.
    static func grass(_ w: World) -> String { """
    #pragma arguments
    texture2d<float, access::sample> noiseT;
    texture2d<float, access::sample> dataT;
    texture2d<float, access::sample> heightT;
    float3 eye;
    float3 target;
    \(w.real == nil ? "" : "texture2d<float, access::sample> roadT;\n    texture2d<float, access::sample> photoT;\n    texture2d<float, access::sample> treeT;")
    #pragma declaration
    \(turf)
    \(w.real == nil ? "" : graded)
    float gHeight(texture2d<float, access::sample> t, float2 p) {
        float2 hp = clamp((p + \(w.half)) / \(w.cell), 0.0, \(w.cells - 1).0);
        uint2 i = uint2(hp); float2 f = fract(hp);
        return mix(mix(t.read(i).r, t.read(i + uint2(1, 0)).r, f.x), mix(t.read(i + uint2(0, 1)).r, t.read(i + uint2(1, 1)).r, f.x), f.y);
    }
    #pragma body
    constexpr sampler rs(filter::linear, address::repeat);
    constexpr sampler cs(filter::linear, address::clamp_to_edge);
    float2 base = _geometry.position.xz;
    float4 rn = _geometry.color;
    float tip = _geometry.texcoords[0].y, side = _geometry.texcoords[0].x;
    float2 p = base + \(span(w)) * round((eye.xz - base) / \(span(w)));
    float h = gHeight(heightT, p);
    float up = 1.0 / sqrt(1.0 + pow((gHeight(heightT, p + float2(4.0, 0.0)) - h) / 4.0, 2.0) + pow((gHeight(heightT, p + float2(0.0, 4.0)) - h) / 4.0, 2.0));
    float4 data = dataT.sample(cs, p / \(w.half * 2) + 0.5, level(0.0));
    float nB = noiseT.sample(rs, p / 210.0 + 0.3, level(0.0)).r, nC = noiseT.sample(rs, p / 47.0, level(0.0)).r;
    \(w.real == nil ? "float grow = turfAt(h, up, nB, nC, data)" : """
    // Real meadows: grass wherever the photo is green or straw-coloured, takes its colour from it
    constexpr sampler ps(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 uv = p / \(w.half * 2) + 0.5;
    float3 ph = graded(photoT.sample(ps, uv, level(2.6)).rgb);
    float green = smoothstep(1.04, 1.30, ph.g / max(ph.b, 0.01)) * smoothstep(0.80, 0.94, ph.g / max(ph.r, 0.01)) * (1.0 - smoothstep(0.30, 0.45, ph.g));
    float grow = green * smoothstep(0.62, 0.78, up) * step(treeT.sample(cs, uv, level(0.0)).r, 0.05) * step(data.b, 0.3) * step(0.53, roadT.sample(cs, uv, level(0.0)).r) * (0.55 + 0.6 * nC)
    """) * (1.0 - smoothstep(\(span(w)) * 0.36, \(span(w)) * 0.49, distance(p, eye.xz)));
    grow *= step(41.0, distance(p, target.xz));
    grow = grow < 0.35 + rn.b * 0.3 ? 0.0 : grow;
    float away = distance(p, eye.xz), lush = \(w.real == nil ? "0.0" : "smoothstep(0.42, 0.62, noiseT.sample(rs, p / 19.0, level(0.0)).r) * smoothstep(90.0, 140.0, distance(p, target.xz))");
    float tall = (\(w.real == nil ? "0.28 + rn.r * 0.5" : "0.10 + rn.r * 0.22 + lush * 0.26")) * mix(1.0, 0.75, \(w.real == nil ? "data.b" : "0.0")) * grow, ang = rn.g * 6.283;
    float2 dir = float2(cos(ang), sin(ang));
    float gust = noiseT.sample(rs, p / 60.0 - scn_frame.time * 0.05, level(1.0)).r;
    float2 bend = (dir.yx * 0.35 + float2(0.9, 0.5) * (gust - 0.3) * (0.7 + 0.3 * sin(scn_frame.time * 6.0 + rn.b * 20.0))) * tip * tall * 0.7;
    _geometry.position = float4(p.x + dir.x * side * \(w.real == nil ? "0.045" : "(0.014 + 0.0011 * away)") + bend.x, h - 0.04 + tip * tall, p.y + dir.y * side * \(w.real == nil ? "0.045" : "(0.014 + 0.0011 * away)") + bend.y, 1.0);
    if (grow <= 0.0) { _geometry.position.y = h - 50.0; }
    _geometry.normal = normalize(float3(dir.y * 0.25, 1.0, -dir.x * 0.25));
    float dry = smoothstep(20.0, 210.0, h);
    float3 gc = mix(mix(\(lin(0x7DA645)), \(lin(0xAFA45A)), dry), \(lin(0x86A84E)), data.b) * (0.7 + rn.b * 0.6);
    \(w.real == nil ? "" : "gc = ph * 1.2 * (0.62 + rn.b * 0.72) * mix(float3(1.0), float3(0.86, 1.04, 0.80), lush); if (rn.b > 0.975 && lush > 0.4 && tip > 0.5) { gc = rn.r > 0.4 ? float3(0.85, 0.68, 0.08) : float3(0.80, 0.78, 0.80); }")
    _geometry.color = float4(gc * (0.45 + 0.75 * tip), 1.0);
    """ }
    static func grassNode(_ w: World) -> (SCNNode, SCNMaterial) {
        var m = Mesh(), r = RNG(5)
        for _ in 0..<Settings.mostBlades {
            let q = V3(r.f(0, span(w)), 0, r.f(0, span(w))), c = SIMD4<Float>(r.f(0, 1), r.f(0, 1), r.f(0, 1), 1)
            m.p += [q, q, q]; m.n += [V3(0, 1, 0), V3(0, 1, 0), V3(0, 1, 0)]; m.c += [c, c, c]
            m.uv += [V2(-1, 0), V2(1, 0), V2(0, 1)]
        }
        let mt = material()
        // Blades take the light of the meadow around them, whichever side faces the camera.
        mt.shaderModifiers = [.geometry: grass(w), .surface: "_surface.normal = normalize((scn_frame.viewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz);"]
        mt.setValue(prop(noise), forKey: "noiseT")
        let n = m.node(mt, shadow: false)
        // The blades move in the shader, so culling by the original box would be wrong.
        n.geometry!.boundingBox = (SCNVector3(-9999, -9999, -9999), SCNVector3(9999, 9999, 9999))
        return (n, mt)
    }

    // MARK: Cloth
    /// Sunlight glows through the wing; fine ripstop grid.
    static let cloth = """
    #pragma arguments
    \(lightArgs)
    #pragma body
    float3 op = (scn_node.inverseModelViewTransform * float4(_surface.position, 1.0)).xyz;
    float2 rg = abs(fract(op.xz * 7.0) - 0.5), fw = fwidth(op.xz * 7.0);
    float2 ln = smoothstep(0.5 - fw * 1.2 - 0.03, float2(0.5), rg) * (1.0 - smoothstep(0.15, 0.5, fw));
    _surface.diffuse.rgb *= 1.0 - max(ln.x, ln.y) * 0.12;
    float3 sv = normalize((scn_frame.viewTransform * float4(sunDir, 0.0)).xyz);
    float through = max(dot(-_surface.normal, sv), 0.0);
    _surface.emission.rgb += _surface.diffuse.rgb * sunCol * through * 0.55;
    """

    // MARK: Sky
    static let sky = """
    #pragma arguments
    texture2d<float, access::sample> noiseT;
    float thin;
    float dusk;
    float grey;
    \(lightArgs)
    #pragma declaration
    \(volume)
    float airMass(float h) { h = max(h, 0.0); return 1.0 / (h + 0.15 * pow(3.885 + 57.3 * asin(min(h, 1.0)), -1.253)); }
    /// Sunlight scattered by clear air: blue by the molecules, white around the sun by the dust. `Look.scatter` is the same in Swift.
    float3 airLight(float3 d, float3 s, float thin, float dusk) {
        float3 ray = float3(0.050, 0.112, 0.262) * thin; float dust = 0.035 * thin * thin * (1.0 + dusk);
        float mu = dot(d, s), g = 0.76, low = airMass(s.y);
        float3 all = ray + dust, sun = exp(-(ray * 1.1 + dust) * low);
        float pr = 0.75 * (1.0 + mu * mu), pm = 0.35 * (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * mu, 1.5);
        float3 once = (ray * pr + dust * pm) / all * sun, again = ray / all * float3(0.48, 0.51, 0.59) * (0.35 + 0.65 * sun);
        float path = min(airMass(d.y), 26.0);
        // Ozone takes some green and orange out of the long paths near the horizon
        return (once + again) * (1.0 - exp(-all * path)) * exp(-float3(0.014, 0.030, 0.0) * thin * min(path + low * 0.5, 9.0)) * 0.98;
    }
    #pragma body
    constexpr sampler rs(filter::linear, address::repeat);
    float3 d = normalize((scn_frame.inverseViewTransform * float4(_surface.position, 0.0)).xyz);
    float h = clamp(d.y, 0.0, 1.0), s = max(dot(d, sunDir), 0.0);
    float3 c = airLight(float3(d.x, h, d.z), sunDir, thin, dusk) + sunCol * pow(s, 90.0) * 0.16;
    // High cirrus, combed by the wind
    float2 uv = d.xz / (h + 0.12);
    float ci = noiseT.sample(rs, uv * float2(0.05, 0.16) + scn_frame.time * 0.0004, level(0.0)).r * 0.65 + noiseT.sample(rs, uv * float2(0.13, 0.42) + 0.3, level(0.0)).g * 0.45;
    ci = smoothstep(0.48, 0.95, ci) * smoothstep(0.03, 0.25, h) * 0.55;
    c = mix(c, skyCol * 0.55 + sunCol * (0.5 + pow(s, 8.0)), ci);
    c += sunCol * smoothstep(0.99945, 0.99975, s) * 14.0 * (1.0 - grey);
    if (grey > 0.0) {
        // A closed layer of cloud, darker where it is thick
        float2 q = d.xz / (h + 0.16) + scn_frame.time * 0.002;
        float n = noiseT.sample(rs, q * 0.06, level(0.0)).r * 0.55 + noiseT.sample(rs, q * 0.17 + 0.4, level(0.0)).r * 0.30 + noiseT.sample(rs, q * 0.5, level(0.0)).g * 0.15;
        c = mix(c, float3(0.50, 0.54, 0.60) * (1.25 - 0.95 * smoothstep(0.30, 0.72, n) * smoothstep(0.0, 0.25, h)), grey * 0.95);
    }
    // Shafts and mist also stand against the sky, low down
    float4 hzS = volT.sample(volS, float3(_surface.position.xy / max(-_surface.position.z, 1e-3) / volK.xy * 0.5 + 0.5, 1.0));
    float low = 0.62 * (1.0 - smoothstep(0.02, 0.42, h));
    c = mix(c, c * hzS.a + hzS.rgb, low);
    _output.color = float4(c, 1.0);
    """
    /// Light of clear air from one direction, as in the sky shader. `thin` is 1 at sea level and falls with height.
    static func scatter(_ d: V3, _ s: V3, thin: Float, dusk: Float) -> V3 {
        func mass(_ h: Float) -> Float { let h = max(h, 0); return 1 / (h + 0.15 * pow(3.885 + 57.3 * asin(min(h, 1)), -1.253)) }
        func e(_ v: V3) -> V3 { V3(exp(-v.x), exp(-v.y), exp(-v.z)) }
        let ray: V3 = V3(0.050, 0.112, 0.262) * thin, dust: Float = 0.035 * thin * thin * (1 + dusk), mu: Float = dot(d, s), g: Float = 0.76, all: V3 = ray + V3(repeating: dust)
        let deep: V3 = ray * Float(1.1) + V3(repeating: dust), sun: V3 = e(deep * mass(s.y))
        let pr: Float = 0.75 * (1 + mu * mu), under: Float = 1 + g * g - 2 * g * mu, pm: Float = 0.35 * (1 - g * g) / pow(under, 1.5)
        // One typed step at a time: long mixed expressions take the compiler minutes
        let both: V3 = ray * pr + V3(repeating: dust * pm), once: V3 = both / all * sun
        let part: V3 = V3(repeating: 0.35) + sun * Float(0.65), tint: V3 = ray / all * V3(0.48, 0.51, 0.59), again: V3 = tint * part
        let path: Float = min(mass(d.y), 26), far: Float = min(path + mass(s.y) * 0.5, 9)
        let seen: V3 = V3(repeating: 1) - e(all * path), haze: V3 = V3(0.014 * thin * far, 0.030 * thin * far, 0), ozone: V3 = e(haze)
        let light: V3 = once + again, left: V3 = seen * ozone
        return light * left * V3(repeating: 0.98)
    }
    /// The same sky as a small panorama in high dynamic range: it lights the scene and shows up in reflections.
    static func panorama(_ sun: V3, _ dir: V3, thin: Float, dusk: Float, grey: Float, bounce: V3) -> CGImage {
        let w = 128, h = 64
        var px = [Float](repeating: 1, count: w * h * 4)
        let hor = (scatter(normalize(V3(dir.z, 0.04, -dir.x)), dir, thin: thin, dusk: dusk) + scatter(normalize(V3(-dir.z, 0.04, dir.x)), dir, thin: thin, dusk: dusk)) / 2
        for j in 0..<h { for i in 0..<w {
            let el = (0.5 - (Float(j) + 0.5) / Float(h)) * .pi, az = ((Float(i) + 0.5) / Float(w) - 0.5) * 2 * .pi
            let d = V3(sin(az) * cos(el), sin(el), -cos(az) * cos(el))
            let glow: Float = pow(max(dot(d, dir), 0), 24) * 0.4, above: Float = 0.75 + 0.45 * max(d.y, 0)
            var c: V3 = scatter(V3(d.x, max(d.y, 0), d.z), dir, thin: thin, dusk: dusk) + sun * glow
            c = simd_mix(c, V3(0.50, 0.54, 0.60) * above, V3(repeating: grey * 0.95))
            // Below the horizon: light bounced off snow, rock and meadows
            if d.y < 0 { let floor: V3 = (hor * Float(0.32) + sun * Float(0.12)) * bounce, k: Float = smooth(0, 0.25, -d.y); c = simd_mix(c, floor, V3(repeating: k)) }
            for k in 0..<3 { px[(j * w + i) * 4 + k] = max(c[k], 0) }
        } }
        return CGImage(width: w, height: h, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: w * 16, space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: CGDataProvider(data: px.withUnsafeBytes { Data($0) } as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}

/// The valley floor and its mountains: one shared grid layout, drawn in tiles with three levels of detail.
final class Ground {
    let root = SCNNode()
    let heightTex: MTLTexture
    private(set) var dataTex: MTLTexture!
    private var data: [UInt8]
    /// Works on any mesh in world coordinates, so things that stand on the ground can use it too.
    let mat = material()
    let n: Int
    private let w: World
    /// The same rock and earth for things that stand on the ground.
    private(set) var solid: SCNMaterial!
    private(set) var photo: MTLTexture?
    /// For the one-metre patches, which bring their own normals.
    private var sharpMat: SCNMaterial?

    init(_ w: World) {
        self.w = w
        shade = Shade(w)
        n = w.cells + 1
        let n = w.cells + 1, cell = w.cell, near0: Float = w.real == nil ? 26 : 45, wide0: Float = w.real == nil ? 210 : 380
        // Sky openness: how far each point sits below its surroundings, from gullies to valleys.
        let blur = { Ground.box($0, $1, n) }
        let hs = w.hs, invented = w.real == nil, tight = blur(hs, max(2, Int(13 / cell))), near = blur(hs, Int((w.real == nil ? 45 : 72) / cell)), wide = blur(hs, Int((w.real == nil ? 190 : 304) / cell))
        var d = [UInt8](repeating: 0, count: n * n * 4), nor = [Float](repeating: 0, count: n * n * 3)
        let lz = V2(w.lz.x, w.lz.z)
        d.withUnsafeMutableBufferPointer { db in nor.withUnsafeMutableBufferPointer { nb in
            let o = db.baseAddress!, q = nb.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { j in
                for i in 0..<n {
                    let k = j * n + i, p = V2(Float(i), Float(j)) * cell - w.half, h = hs[k]
                    let v = normalize(V3(hs[j * n + max(i - 1, 0)] - hs[j * n + min(i + 1, n - 1)], 2 * cell, hs[max(j - 1, 0) * n + i] - hs[min(j + 1, n - 1) * n + i]))
                    q[k * 3] = v.x; q[k * 3 + 1] = v.y; q[k * 3 + 2] = v.z
                    let forest = w.forest(p), dl = distance(p, lz)
                    var hay = 1 - smooth(140, 165, dl)
                    if invented, dl < 420, h > 8, h < 130, forest < 0.45 {
                        let u = p.x * 0.878 - p.y * 0.479, vv = p.x * 0.479 + p.y * 0.878
                        if abs((Int(floor(u / 95)) &* 73856093) ^ (Int(floor(vv / 65)) &* 19349663)) % 3 == 0 { hay = max(hay, 0.6) }
                    }
                    let open = 1 - max(tight[k] - h, 0) / 11 - max(near[k] - h, 0) / near0 - max(wide[k] - h, 0) / wide0
                    for (c, x) in [max(forest, 0.15), w.ice(p), hay, open].enumerated() { o[k * 4 + c] = UInt8(clamp(x, 0, 1) * 255) }
                }
            }
        } }
        data = d
        heightTex = Look.texture(n, n, .r32Float, bytes: hs, row: n * 4, mips: false)

        mat.isDoubleSided = false
        solid = mat
        dress(mat, standing: false)
        if !w.patches.isEmpty { let s = material(); dress(s, standing: false, sharp: true); sharpMat = s }

        // Under a sharp patch the main ground is sunk out of sight.
        let sunk: (V2) -> Float = { p in w.patches.contains { $0.inset(p) > World.Patch.edge } ? 14 : 0 }
        tiles(120, n: n, cell: cell, corner: V2(repeating: -w.half), mat, lods: invented ? [450, 1000, 2200] : [600, 1300, 2800], shadow: true) { i, j in
            let k = j * n + i
            return (hs[k] - (w.patches.isEmpty ? 0 : sunk(V2(Float(i), Float(j)) * cell - w.half)), V3(nor[k * 3], nor[k * 3 + 1], nor[k * 3 + 2]))
        }
        for q in w.patches {
            let k = World.Patch.n
            q.hs.withUnsafeBufferPointer { h in
                tiles(120, n: k, cell: 1, corner: q.c - World.Patch.half, sharpMat!, lods: [130, 280, 620], shadow: true) { i, j in
                    let a = h[j * k + max(i - 1, 0)], b = h[j * k + min(i + 1, k - 1)], c = h[max(j - 1, 0) * k + i], d = h[min(j + 1, k - 1) * k + i]
                    return (h[j * k + i] + 0.03, normalize(V3(a - b, 2, c - d)))
                }
            }
        }

        // Ranges beyond the playable valley, coarser
        let oc: Float = invented ? 20 : 25, reach: Float = invented ? w.half * 2 : RealMap.far, m = Int(reach / oc)
        tiles(invented ? 120 : 128, n: 2 * m + 1, cell: oc, corner: V2(repeating: -reach), mat, lods: invented ? [1500, 3000, 6000] : [5000, 11000, 24000], shadow: false,
              skip: { a, b in max(abs(a.x), abs(a.y), abs(b.x), abs(b.y)) <= w.half + 1 }) { i, j in
            let p = V2(Float(i - m), Float(j - m)) * oc, far = max(abs(p.x), abs(p.y))
            let h = w.raw(p), v = normalize(V3(w.raw(p - V2(oc, 0)) - w.raw(p + V2(oc, 0)), 2 * oc, w.raw(p - V2(0, oc)) - w.raw(p + V2(0, oc))))
            return (h - (far < w.half - 2 * oc ? 400 : far < w.half - oc / 2 ? 16 : far < w.half + 1 ? 1 : 0), v)
        }
    }

    /// Draws a square grid of heights as tiles of c x c cells with four levels of detail, each tile standing at its own centre:
    /// the renderer measures the distance for its level of detail from there.
    private func tiles(_ c: Int, n: Int, cell: Float, corner: V2, _ mat: SCNMaterial, lods: [CGFloat], shadow: Bool, skip: (V2, V2) -> Bool = { _, _ in false }, _ at: (Int, Int) -> (Float, V3)) {
        let row = c + 3, count = (n - 1) / c, stride = 20
        // Index lists are the same for every tile. The outer ring is a skirt that hides seams between levels.
        let elements = [1, 2, 4, 8].map { step -> SCNGeometryElement in
            let ax = [-1] + Swift.stride(from: 0, through: c, by: step) + [c + 1]
            var idx = [UInt16]()
            for b in 0..<(ax.count - 1) { for a in 0..<(ax.count - 1) {
                func v(_ i: Int, _ j: Int) -> UInt16 { UInt16((ax[j] + 1) * row + ax[i] + 1) }
                idx += [v(a, b), v(a, b + 1), v(a + 1, b), v(a + 1, b), v(a, b + 1), v(a + 1, b + 1)]
            } }
            return SCNGeometryElement(indices: idx, primitiveType: .triangles)
        }
        let size = Float(c) * cell, spots = (0..<count * count).map { (i: $0 % count, j: $0 / count) }.filter { let a = corner + V2(Float($0.i), Float($0.j)) * size; return !skip(a, a + size) }
        var made = [(MTLBuffer, Float, Float)?](repeating: nil, count: spots.count)
        let depth = max(14, cell * 1.4)
        made.withUnsafeMutableBufferPointer { out in
            let o = out.baseAddress!
            DispatchQueue.concurrentPerform(iterations: spots.count) { s in
                let buf = Look.device.makeBuffer(length: row * row * stride, options: .storageModeShared)!, raw = buf.contents()
                var lo = Float.infinity, hi = -Float.infinity, q = 0
                for b in -1...(c + 1) { for a in -1...(c + 1) {
                    let x = min(max(a, 0), c), z = min(max(b, 0), c), (h, nn) = at(spots[s].i * c + x, spots[s].j * c + z), y = h - (a < 0 || b < 0 || a > c || b > c ? depth : 0)
                    lo = min(lo, y); hi = max(hi, y)
                    raw.storeBytes(of: (Float(x) - Float(c) / 2) * cell, toByteOffset: q, as: Float.self); raw.storeBytes(of: y, toByteOffset: q + 4, as: Float.self)
                    raw.storeBytes(of: (Float(z) - Float(c) / 2) * cell, toByteOffset: q + 8, as: Float.self)
                    for k in 0..<3 { raw.storeBytes(of: Int16(clamp(nn[k], -1, 1) * 32767), toByteOffset: q + 12 + k * 2, as: Int16.self) }
                    q += stride
                } }
                o[s] = (buf, lo, hi)
            }
        }
        for (s, m) in zip(spots, made) {
            let (buf, lo, hi) = m!, mid = (lo + hi) / 2, count = row * row
            func source(_ f: MTLVertexFormat, _ sem: SCNGeometrySource.Semantic, _ off: Int) -> SCNGeometrySource { SCNGeometrySource(buffer: buf, vertexFormat: f, semantic: sem, vertexCount: count, dataOffset: off, dataStride: stride) }
            // Heights are stored relative to the middle, so the tile's centre is its real centre. Custom textures need some coordinates: positions double as those.
            for k in 0..<count { let p = buf.contents() + k * stride + 4; p.storeBytes(of: p.load(as: Float.self) - mid, as: Float.self) }
            let src = [source(.float3, .vertex, 0), source(.short3Normalized, .normal, 12), source(.float2, .texcoord, 0)]
            let box = (SCNVector3(-size / 2, lo - mid, -size / 2), SCNVector3(size / 2, hi - mid, size / 2))
            func shape(_ k: Int, _ mt: SCNMaterial) -> SCNGeometry { let g = SCNGeometry(sources: src, elements: [elements[k]]); g.materials = [mt]; g.boundingBox = box; return g }
            let g = shape(0, mat), nd = SCNNode(geometry: g), at = corner + (V2(Float(s.i), Float(s.j)) + 0.5) * size
            g.levelsOfDetail = (1...3).map { SCNLevelOfDetail(geometry: shape($0, mat), worldSpaceDistance: lods[$0 - 1]) }
            nd.simdPosition = V3(at.x, mid, at.y)
            nd.castsShadow = false
            root.addChildNode(nd)
            if shadow {
                // A coarser version casts the shadows, sunk a little so it never shades the finer surface above it.
                let c = SCNNode(geometry: shape(cell > 2 ? 1 : 2, shadowOnly))
                c.simdPosition = V3(at.x, mid - (cell > 2 ? 2 : 1), at.y)
                c.categoryBitMask = shadowCategory
                root.addChildNode(c)
            }
        }
    }

    private func dress(_ mat: SCNMaterial, standing: Bool, sharp: Bool = false) {
        mat.isDoubleSided = false
        mat.setValue(Look.prop(Look.noise), forKey: "noiseT")
        mat.setValue(Look.prop(Look.slopes), forKey: "slopeT")
        guard let m = w.real else {
            mat.shaderModifiers = [.surface: Look.ground(w), .fragment: Look.longHaze]
            mat.setValue(Look.prop(shade.near), forKey: "litT")
            Look.follow(mat)
            return
        }
        mat.shaderModifiers = [.surface: Look.photoGround(w), .fragment: Look.longHaze]
        if photo == nil {
            photo = m.texture("photo.jpg")
            roads = Roads(m.dir)
            // Abroad there are no photos: colour by height and slope instead.
            farPhoto = m.texture("far.jpg") { i, j, n in
                let p = (V2(Float(i), Float(j)) + 0.5) / Float(n) * RealMap.far * 2 - RealMap.far, q = (p + RealMap.far) / RealMap.foreignStep
                guard m.foreign[min(Int(q.y + 0.5), RealMap.foreignN - 1) * RealMap.foreignN + min(Int(q.x + 0.5), RealMap.foreignN - 1)] > 0 else { return nil }
                let alt = m.distant(p) + m.info.base, e: Float = 60
                let up = 1 / sqrt(1 + pow((m.distant(p + V2(e, 0)) - m.distant(p - V2(e, 0))) / (2 * e), 2) + pow((m.distant(p + V2(0, e)) - m.distant(p - V2(0, e))) / (2 * e), 2))
                let green = simd_mix(Mesh.rgb(0x3E5233), Mesh.rgb(0x7F8560), V3(repeating: smooth(1500, 2300, alt)))
                let bare = simd_mix(green, Mesh.rgb(0x8B857C), V3(repeating: max(smooth(2200, 2700, alt), 1 - smooth(0.6, 0.75, up))))
                return simd_mix(bare, Mesh.rgb(0xF1F4FA), V3(repeating: smooth(2700, 3200, alt) * smooth(0.5, 0.72, up)))
            }
            let k = RealMap.n
            var sl = [Int16](repeating: 0, count: k * k * 2)
            sl.withUnsafeMutableBufferPointer { b in
                let o = b.baseAddress!
                m.fine.withUnsafeBufferPointer { h in
                    let h = h.baseAddress!
                    DispatchQueue.concurrentPerform(iterations: k) { j in for i in 0..<k {
                        let dx = (h[j * k + min(i + 1, k - 1)] - h[j * k + max(i - 1, 0)]) / (2 * RealMap.step), dz = (h[min(j + 1, k - 1) * k + i] - h[max(j - 1, 0) * k + i]) / (2 * RealMap.step)
                        o[(j * k + i) * 2] = Int16(clamp(dx / 8, -1, 1) * 32767); o[(j * k + i) * 2 + 1] = Int16(clamp(dz / 8, -1, 1) * 32767)
                    } }
                }
            }
            tilt = Look.texture(k, k, .rg16Snorm, bytes: sl, row: k * 4, mips: true)
        }
        for (t, key) in [(photo!, "photoT"), (farPhoto!, "farT"), (tilt!, "tiltT"), (roads!.edge, "roadT"), (Look.materials, "matT"), (shade.near, "litT"), (shade.far, "litFarT")] { mat.setValue(Look.prop(t), forKey: key) }
        mat.setValue(NSNumber(value: standing ? 1 : 0), forKey: "standing")
        mat.setValue(NSNumber(value: sharp ? 1 : 0), forKey: "sharpen")
        Look.follow(mat)
        if !standing, !sharp { let s = material(); dress(s, standing: true); solid = s }
    }
    /// Heights of the whole backdrop for the reflections, 0 to 1 is -400 to 5600 m.
    private(set) lazy var relief: MTLTexture? = w.real.map { m in Look.texture(RealMap.farN, RealMap.farN, .r16Unorm, bytes: m.farHeights.map { UInt16(clamp(($0 + 400) / 6000, 0, 1) * 65535) }, row: RealMap.farN * 2, mips: false) }
    private(set) var farPhoto: MTLTexture?
    private var tilt: MTLTexture?
    private(set) var roads: Roads?
    let shade: Shade

    /// Mean over a square of 2r+1 points.
    private static func box(_ src: [Float], _ r: Int, _ n: Int) -> [Float] {
        func pass(_ a: [Float]) -> [Float] {               // running mean along x, result transposed
            var out = [Float](repeating: 0, count: n * n)
            out.withUnsafeMutableBufferPointer { b in
                let o = b.baseAddress!
                DispatchQueue.concurrentPerform(iterations: n) { j in
                    var s: Float = 0
                    for k in -r...r { s += a[j * n + min(max(k, 0), n - 1)] }
                    for i in 0..<n {
                        o[i * n + j] = s / Float(2 * r + 1)
                        s += a[j * n + min(i + r + 1, n - 1)] - a[j * n + max(i - r, 0)]
                    }
                }
            }
            return out
        }
        return pass(pass(src))
    }
    /// Trees and buildings keep the sky off the ground around them: soft shade under crowns and along walls, worked out once.
    private func shelter() {
        var tall = [Float](repeating: 0, count: n * n)
        let cell = w.cell, half = w.half
        for j in 0..<w.woods.n { for i in 0..<w.woods.n {
            let t = w.woods.list[j * w.woods.n + i]
            if t.z <= 0 { continue }
            let p = (V2(Float(i), Float(j)) * Woods.cell - half + Woods.unpack(t.x) + half) / cell, r = max(Woods.wide[Int(t.w)] * t.z / cell, 0.7)
            for y in max(Int(p.y - r), 0)...min(Int(p.y + r) + 1, n - 1) { for x in max(Int(p.x - r), 0)...min(Int(p.x + r) + 1, n - 1) where distance(V2(Float(x), Float(y)), p) <= r + 0.3 { tall[y * n + x] = max(tall[y * n + x], t.z * 0.8) } }
        } }
        if let m = w.real { for k in 0..<min(tall.count, m.roofs.count) where m.roofs[k] > 0 { tall[k] = max(tall[k], clamp(m.info.buildings[Int(m.roofs[k]) - 1][0], 2.5, 30)) } }
        let by = Ground.box(tall, max(1, Int(6 / cell)), n), round = Ground.box(tall, max(2, Int(22 / cell)), n)
        for k in 0..<(n * n) where by[k] + round[k] > 0 { data[k * 4 + 3] = UInt8(Float(data[k * 4 + 3]) * max(0.30, 1 / (1 + by[k] / 15 + round[k] / 17))) }
    }

    /// Marks bare ground (roads), so no grass grows there.
    func clear(_ p: V2, _ r: Float) {
        let c = (p + w.half) / w.cell, k = Int(ceil(r / w.cell))
        for j in (Int(c.y) - k)...(Int(c.y) + k + 1) { for i in (Int(c.x) - k)...(Int(c.x) + k + 1) where i >= 0 && j >= 0 && i < n && j < n {
            if distance(V2(Float(i), Float(j)), c) * w.cell < r + 1.5 { data[(j * n + i) * 4] = 0 }
        } }
    }
    /// Uploads the data map once roads are known.
    func finish() {
        shelter()
        if let m = w.real { for j in 0..<n { for i in 0..<n { data[(j * n + i) * 4 + 2] = m.wet[j * n + i]; data[(j * n + i) * 4 + 1] = roads?.paved[j * n + i] ?? 0 } } }
        dataTex = Look.texture(n, n, .rgba8Unorm, bytes: data, row: n * 4, mips: false)
        for m in [mat, solid!, sharpMat].compactMap({ $0 }) { m.setValue(Look.prop(dataTex), forKey: "dataT") }
    }
}
