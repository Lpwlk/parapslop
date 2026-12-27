import SceneKit
import Metal
import simd

/// GPU resources and shaders shared by the whole scene.
enum Look {
    static let device = MTLCreateSystemDefaultDevice()!
    private static let queue = device.makeCommandQueue()!

    static func texture(_ w: Int, _ h: Int, _ f: MTLPixelFormat, bytes: UnsafeRawPointer, row: Int, mips: Bool) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: mips)
        d.usage = .shaderRead
        let t = device.makeTexture(descriptor: d)!
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: row)
        if mips {
            let cb = queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!
            b.generateMipmaps(for: t); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        return t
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
            fx = fx * fx * fx * (fx * (fx * 6 - 15) + 10); fy = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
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
        for (k, v) in [("sunDir", sunDir), ("sunCol", sunCol), ("skyCol", skyCol)] { m.setValue(NSValue(scnVector3: SCNVector3(v)), forKey: k) }
    }
    static func light(_ d: V3, _ sun: V3, _ sky: V3) {
        guardLit.lock(); defer { guardLit.unlock() }
        sunDir = d; sunCol = sun; skyCol = sky
        for m in lit.allObjects { push(m) }
    }

    // MARK: Shader pieces
    static let lightArgs = "float3 sunDir;\n float3 sunCol;\n float3 skyCol;\n"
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
    float shade = smoothstep(0.50, 0.66, noiseT.sample(rs, (wp.xz + scn_frame.time * float2(7.0, 4.0)) / 2600.0 + 0.7, level(2.0)).r);
    c *= mix(1.0, 0.58, shade) * mix(0.62, 1.0, data.a);
    {
        constexpr sampler ls(filter::linear, address::clamp_to_edge);
        float2 lu = wp.xz / \(w.half * 2) + 0.5;
        float lit = max(abs(lu.x - 0.5), abs(lu.y - 0.5)) < 0.5 ? litT.sample(ls, lu).r : 1.0;
        c *= mix(float3(0.32, 0.38, 0.50), float3(1.0), mix(1.0, lit, smoothstep(750.0, 1250.0, length(_surface.position))));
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
    /// Air glows around the sun. Shares the light arguments its surface shader declares.
    static let sunHaze = """
    #pragma body
    float3 hv = normalize((scn_frame.inverseViewTransform * float4(_surface.position, 0.0)).xyz);
    float hz = smoothstep(400.0, 4200.0, length(_surface.position));
    _output.color.rgb += sunCol * pow(max(dot(hv, sunDir), 0.0), 7.0) * hz * 0.4;
    """

    /// Haze lies in the valleys: thick low down, clear on the summits.
    static let longHaze = """
    #pragma body
    float3 hzHp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz, hzHc = scn_frame.inverseViewTransform[3].xyz;
    float3 hzHd = hzHp - hzHc; float hzHl = max(length(hzHd), 1.0); hzHd /= hzHl;
    float hzDy = hzHp.y - hzHc.y, hzScaleh = 950.0;
    float hzDens = exp(-max(hzHc.y, 0.0) / hzScaleh) * (abs(hzDy) > 1.0 ? (1.0 - exp(-hzDy / hzScaleh)) / (hzDy / hzScaleh) : 1.0);
    float hzVeil = 1.0 - exp(-hzHl * clamp(hzDens, 0.0, 1.5) / 15000.0);
    float hzTosun = max(dot(hzHd, sunDir), 0.0);
    float3 hzAir = skyCol * float3(0.58, 0.76, 0.98) + sunCol * (0.10 + 0.55 * pow(hzTosun, 6.0));
    _output.color.rgb = mix(_output.color.rgb, hzAir, hzVeil * 0.85);
    """

    /// Real ground: the aerial photo, sharpened close up with fine relief, and proper rock on faces too steep for a view from above.
    static func photoGround(_ w: World) -> String { """
    #pragma arguments
    texture2d<float, access::sample> noiseT;
    texture2d<float, access::sample> slopeT;
    texture2d<float, access::sample> dataT;
    texture2d<float, access::sample> photoT;
    texture2d<float, access::sample> farT;
    texture2d<float, access::sample> tiltT;
    texture2d<float, access::sample> near0T;
    texture2d<float, access::sample> near1T;
    texture2d<float, access::sample> litT;
    texture2d<float, access::sample> litFarT;
    float standing;
    \(lightArgs)
    #pragma declaration
    \(tri)
    #pragma body
    constexpr sampler rs(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    constexpr sampler ps(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 wn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
    float2 uv = wp.xz / \(w.half * 2) + 0.5, fuv = wp.xz / \(RealMap.far * 2) + 0.5;
    float inner = smoothstep(0.0, 0.012, 0.5 - max(abs(uv.x - 0.5), abs(uv.y - 0.5)));
    float far = length(_surface.position), y = wp.y;
    float2 sl = tiltT.sample(ps, uv).rg * 8.0;
    if (standing < 0.5) wn = normalize(mix(wn, normalize(float3(-sl.x, 1.0, -sl.y)), inner));
    float up = wn.y;
    float4 data = dataT.sample(ps, uv);
    float4 d1 = noiseT.sample(rs, wp.xz / 11.0), d2 = noiseT.sample(rs, wp.xz / 2.3);
    float close = 1.0 - smoothstep(30.0, 260.0, far);
    float3 photo = mix(farT.sample(ps, fuv).rgb, photoT.sample(ps, uv).rgb, inner);
    // Launch and landing have photos four times as sharp
    float sharp = 0.0;
    if (standing < 0.5 && far < 1600.0) {
        float2 n0 = (wp.xz - float2(\(w.spot(0).x), \(w.spot(0).y))) / 1200.0 + 0.5, n1 = (wp.xz - float2(\(w.spot(1).x), \(w.spot(1).y))) / 1200.0 + 0.5;
        float i0 = smoothstep(0.0, 0.08, 0.5 - max(abs(n0.x - 0.5), abs(n0.y - 0.5))), i1 = smoothstep(0.0, 0.08, 0.5 - max(abs(n1.x - 0.5), abs(n1.y - 0.5)));
        if (i0 > 0.0) { photo = mix(photo, near0T.sample(ps, n0).rgb, i0); }
        if (i1 > 0.0) { photo = mix(photo, near1T.sample(ps, n1).rgb, i1); }
        sharp = max(i0, i1);
    }
    float3 broad = mix(farT.sample(ps, fuv, bias(2.0)).rgb, photoT.sample(ps, uv, level(5.0)).rgb, inner);
    // Slopes that were in shade when the plane flew over are dark blue: give them their daylight colours back
    float dim = dot(photo, float3(0.3, 0.6, 0.1)), blue = smoothstep(0.80, 1.05, photo.b / max(photo.g, 0.004)) * (1.0 - smoothstep(0.07, 0.20, dim));
    photo = mix(photo, photo * float3(1.95, 2.05, 1.20) + float3(0.004, 0.007, 0.0), blue);
    // The photos are a little pale: give shade and colour back
    float lum = dot(photo, float3(0.3, 0.6, 0.1));
    float3 c = max(mix(float3(lum), photo, mix(1.32, 0.95, smoothstep(0.12, 0.45, lum))), 0.0);
    // Lift the dark valley greens, hold back the snow so it keeps its shapes
    c *= mix(1.75, 0.66, smoothstep(0.05, 0.60, lum));
    c = c / max(1.0, max(c.r, max(c.g, c.b)) / 0.62);
    float snow = smoothstep(0.50, 0.72, min(photo.r, min(photo.g, photo.b)));
    c *= mix(1.0, 0.72 + d1.r * 0.34 + d2.b * 0.34, close * (1.0 - snow * 0.8));

    float wet = smoothstep(0.35, 0.75, data.b) * inner * (1.0 - standing) * smoothstep(0.90, 0.97, up);
    // Cliffs
    float3 tw = sideWeights(wn, 5.0), px = dfdx(wp), py = dfdy(wp);
    float cliff = max(1.0 - smoothstep(0.50, 0.68, up + (d1.g - 0.35) * 0.16), standing);
    cliff *= mix(0.55, 1.0, max(standing, 1.0 - smoothstep(0.3, 0.5, up)));
    float3 relief = float3(0.0);
    if (cliff > 0.01) {
        float4 r1 = triTex(noiseT, wp / 71.0, tw, px / 71.0, py / 71.0), r2 = triTex(noiseT, wp / 15.0, tw, px / 15.0, py / 15.0);
        float4 r3 = far < 500.0 ? triTex(noiseT, wp / 3.1, tw, px / 3.1, py / 3.1) : float4(0.5);
        float bl = dot(broad, float3(0.3, 0.6, 0.1));
        float3 stone = mix(\(lin(0x8E877F)), \(lin(0x6A6568)), smoothstep(0.35, 0.65, r1.r)) * mix(float3(1.0), clamp(broad / max(bl, 0.02), 0.6, 1.5), 0.45);
        stone = mix(stone, \(lin(0xA08468)), smoothstep(0.55, 0.8, noiseT.sample(rs, wp.xz / 1700.0 + 0.4).r) * 0.5);
        stone *= (0.50 + r1.g * 0.55 + r1.b * 0.15) * (0.70 + r2.r * 0.4 + r3.b * 0.22) * (1.0 - (1.0 - smoothstep(0.0, 0.10, r2.a)) * 0.45);
        float ledge = smoothstep(0.42, 0.62, up + (r2.g - 0.35) * 0.4) * smoothstep(\(2300 - w.seaLevel), \(2900 - w.seaLevel), y);
        stone = mix(stone, float3(0.56, 0.60, 0.66), ledge);
        c = mix(c, stone, cliff);
        relief = (triSlope(slopeT, wp / 71.0, tw, px / 71.0, py / 71.0, float2(0.03, 0.055)) + triSlope(slopeT, wp / 15.0, tw, px / 15.0, py / 15.0, float2(0.035, 0.045))) * cliff;
        if (far < 500.0) relief += triSlope(slopeT, wp / 3.1, tw, px / 3.1, py / 3.1, float2(0.05, 0.02)) * (1.0 - far / 500.0) * cliff;
        snow = mix(snow, ledge, cliff);
    }
    float2 s1 = slopeT.sample(rs, wp.xz / 11.0).ba * 64.0, s2 = slopeT.sample(rs, wp.xz / 2.3).rg * 64.0, sd = slopeT.sample(rs, wp.xz * float2(1.0, 0.35) / 24.0).rg * float2(1.0, 0.35) * 64.0;
    float2 fl = mix(s1 * 0.022 + s2 * 0.035, sd * 0.02, snow) * close * (1.0 - cliff);
    relief += float3(fl.x, 0.0, fl.y);
    // Woods seen from afar: crowns catch the light unevenly
    float woods = smoothstep(0.45, 0.65, data.r) * inner * (1.0 - cliff) * (1.0 - standing);
    float2 cr = noiseT.sample(rs, wp.xz / 95.0).ab;
    relief.xz += slopeT.sample(rs, wp.xz / 37.0).ba * 64.0 * 0.035 * woods;
    c *= mix(1.0, 0.72 + cr.x * 0.35, woods * 0.7);

    if (wet > 0.01) {
        // Rivers and ponds: the photo keeps the colour of the bed, the surface mirrors the sky
        float2 flow = scn_frame.time * float2(0.05, 0.03);
        float2 rip = slopeT.sample(rs, wp.xz / 9.0 + flow).ba + slopeT.sample(rs, wp.xz / 5.0 - flow).ba;
        c = mix(c, c * float3(0.42, 0.55, 0.60) + float3(0.005, 0.016, 0.020), wet);
        relief = mix(relief, float3(rip.x, 0.0, rip.y) * 64.0 * 0.007 * (1.0 - smoothstep(200.0, 1500.0, far)), wet);
        snow *= 1.0 - wet;
    }
    float shade = smoothstep(0.50, 0.66, noiseT.sample(rs, (wp.xz + scn_frame.time * float2(7.0, 4.0)) / 5200.0 + 0.7, level(2.0)).r);
    float open = mix(1.0, data.a, inner * (1.0 - standing));
    // Shadows of the mountains, beyond the reach of the sharp ones
    float litFar = litFarT.sample(ps, fuv).r, lit = mix(litFar, litT.sample(ps, uv).r, inner);
    lit = mix(1.0, lit, smoothstep(750.0, 1250.0, far));
    c *= mix(float3(0.30, 0.36, 0.48), float3(1.0), lit);
    c *= mix(1.0, 0.60, shade) * mix(0.72, 1.0, open);
    _surface.diffuse = float4(c, 1.0);
    _surface.roughness = mix(mix(0.94, 0.55, snow), 0.07, wet);
    _surface.metalness = 0.0;
    _surface.ambientOcclusion = mix(0.5, 1.0, open);
    float glint = step(0.93, noiseT.sample(rs, wp.xz / 0.9).b) * step(0.6, d2.b) * snow * (1.0 - smoothstep(15.0, 90.0, far));
    _surface.emission.rgb += sunCol * glint * 0.8;
    float3 gn = normalize(wn - relief + wn * dot(wn, relief));
    _surface.normal = normalize((scn_frame.viewTransform * float4(gn, 0.0)).xyz);
    """ }

    // MARK: Forests
    /// Trees that wrap around the camera like the grass does. The measured height of the woods says where they stand and how tall.
    static func forest(_ w: World, span: Float, from: Float, to: Float) -> String { """
    #pragma arguments
    texture2d<float, access::sample> heightT;
    texture2d<float, access::sample> treeT;
    texture2d<float, access::sample> photoT;
    texture2d<float, access::sample> litT;
    float3 eye;
    #pragma declaration
    float fHeight(texture2d<float, access::sample> t, float2 p) {
        float2 hp = clamp((p + \(w.half)) / \(w.cell), 0.0, \(w.cells - 1).0);
        uint2 i = uint2(hp); float2 f = fract(hp);
        return mix(mix(t.read(i).r, t.read(i + uint2(1, 0)).r, f.x), mix(t.read(i + uint2(0, 1)).r, t.read(i + uint2(1, 1)).r, f.x), f.y);
    }
    #pragma body
    constexpr sampler cs(filter::linear, address::clamp_to_edge);
    constexpr sampler ts(filter::nearest, address::clamp_to_edge);
    float2 base = _geometry.position.xz;
    float4 rn = _geometry.color;
    float ang = _geometry.texcoords[0].x; int ring = int(_geometry.texcoords[0].y + 0.5);
    float2 p = base + \(span) * round((eye.xz - base) / \(span));
    float d = distance(p, eye.xz);
    float2 uv = p / \(w.half * 2) + 0.5;
    float tall = treeT.sample(ts, uv, level(0.0)).r * 51.0;
    bool show = tall > 3.5 && d < \(to) - rn.r * \(to * 0.12) && d >= \(from) && max(abs(uv.x - 0.5), abs(uv.y - 0.5)) < 0.497;
    float h = fHeight(heightT, p);
    float leafy = step(rn.g, 1.0 - smoothstep(\(700 - w.seaLevel), \(1350 - w.seaLevel), h));
    // Outline from the skirt to the tip: four tiers of branches for a conifer, a lumpy round crown for a broadleaf
    float cv[8] = {0.08, 0.34, 0.29, 0.56, 0.50, 0.78, 0.71, 1.04}, crw[8] = {1.0, 0.46, 0.80, 0.33, 0.56, 0.18, 0.32, 0.0};
    float lv[8] = {0.14, 0.27, 0.42, 0.58, 0.73, 0.86, 0.95, 1.0}, lr[8] = {0.40, 0.95, 1.12, 1.14, 0.98, 0.70, 0.38, 0.0};
    float v = mix(cv[ring], lv[ring], leafy), rad = mix(crw[ring] * 0.155, lr[ring] * 0.27, leafy) * (0.8 + rn.b * 0.45);
    tall = min(tall, 38.0) * (0.85 + rn.b * 0.25);
    rad *= tall * (1.0 + mix(0.24, 0.15, leafy) * sin(ang * 5.0 + float(ring) * 2.1 + rn.r * 20.0));
    v += mix(-0.035 * sin(ang * 7.0 + float(ring) + rn.r * 9.0) * step(0.01, rad), 0.0, leafy);
    float2 o = float2(cos(ang + rn.r * 6.0), sin(ang + rn.r * 6.0));
    float sway = sin(scn_frame.time * (1.1 + rn.b) + rn.r * 30.0) * 0.012 * tall * v * v;
    _geometry.position = float4(p.x + o.x * rad + sway, h - 0.6 + v * tall, p.y + o.y * rad, 1.0);
    if (!show) _geometry.position = float4(p.x, h - 90.0, p.y, 1.0);
    _geometry.normal = normalize(float3(o.x, mix(0.55, (v - 0.45) * 2.2, leafy), o.y));
    float3 ph = photoT.sample(cs, uv, level(2.0)).rgb;
    float3 own = mix(\(lin(0x35502F)), \(lin(0x5F7F38)), leafy) * (0.75 + rn.b * 0.5);
    _geometry.color = float4(mix(ph * 1.5, own, 0.5) * (0.38 + 0.85 * v) * mix(float3(0.34, 0.40, 0.52), float3(1.0), mix(1.0, litT.sample(cs, uv, level(0.0)).r, smoothstep(300.0, 420.0, d))), 1.0);
    """ }
    static func forestNode(_ w: World, spacing: Float, count: Int, sides: Int, rings: [Int], from: Float, to: Float, shadow: Bool) -> (SCNNode, SCNMaterial) {
        var m = Mesh(), r = RNG(11)
        let span = spacing * Float(count)
        for j in 0..<count { for i in 0..<count {
            let q = V3((Float(i) + r.f(0.05, 0.95)) * spacing, 0, (Float(j) + r.f(0.05, 0.95)) * spacing), c = SIMD4<Float>(r.f(0, 1), r.f(0, 1), r.f(0, 1), 1)
            for b in 0..<(rings.count - 1) { for s in 0..<sides {
                func u(_ k: Int, _ l: Int) -> V2 { V2(Float(k) / Float(sides) * 2 * .pi, Float(rings[l])) }
                let t = rings[b + 1] == 7 ? [u(s, b), u(s, b + 1), u(s + 1, b)] : [u(s, b), u(s, b + 1), u(s + 1, b), u(s + 1, b), u(s, b + 1), u(s + 1, b + 1)]
                for x in t { m.p.append(q); m.n.append(V3(0, 1, 0)); m.c.append(c); m.uv.append(x) }
            } }
        } }
        let mt = material()
        mt.setValue(Look.prop(noise), forKey: "noiseT")
        mt.shaderModifiers = [.geometry: forest(w, span: span, from: from, to: to), .surface: """
        #pragma arguments
        texture2d<float, access::sample> noiseT;
        \(lightArgs)
        #pragma declaration
        \(tri)
        #pragma body
        constexpr sampler rs(filter::linear, mip_filter::linear, address::repeat);
        float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 wn = (scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz;
        float near = 1.0 - smoothstep(60.0, 320.0, length(_surface.position));
        float2 q = float2(wp.x + wp.z, wp.y * 0.7 + (wp.x - wp.z) * 0.4);
        float n1 = noiseT.sample(rs, q / 5.0).r, n2 = noiseT.sample(rs, q.yx / 1.7).b;
        _surface.diffuse.rgb *= mix(1.0, 0.35 + n1 * 0.7 + n2 * 0.6, near);
        // Sun through the needles
        float back = pow(max(dot(normalize((scn_frame.inverseViewTransform * float4(_surface.position, 0.0)).xyz), sunDir), 0.0), 3.0);
        _surface.emission.rgb += _surface.diffuse.rgb * sunCol * back * 0.35 * (0.3 + 0.7 * n1);
        _surface.normal = normalize((scn_frame.viewTransform * float4(normalize(wn + (float3(n1, n2, n1) - 0.45) * 0.9 * near), 0.0)).xyz);
        _surface.roughness = 0.95;
        """, .fragment: longHaze]
        Look.follow(mt)
        let n = m.node(mt, shadow: shadow)
        n.geometry!.boundingBox = (SCNVector3(-20000, -9999, -20000), SCNVector3(20000, 9999, 20000))
        return (n, mt)
    }

    // MARK: Towns
    /// Roofs take their colour from the photo above them; walls get plaster, wood and rows of windows.
    static func town(_ w: World) -> String { """
    #pragma arguments
    texture2d<float, access::sample> photoT;
    #pragma body
    constexpr sampler ps(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 wn = (scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz;
    if (abs(wn.y) > 0.25) {
        float3 r = photoT.sample(ps, wp.xz / \(w.half * 2) + 0.5, bias(1.0)).rgb;
        _surface.diffuse.rgb = r * 1.35;
        _surface.roughness = 0.75;
    } else {
        float2 q = _surface.diffuseTexcoord, cell = q / float2(3.1, 2.8), f = fract(cell);
        float fade = 1.0 - smoothstep(0.2, 0.7, max(fwidth(cell.x), fwidth(cell.y)));
        float win = step(0.30, f.x) * step(f.x, 0.70) * step(0.32, f.y) * step(f.y, 0.80), frame = step(0.25, f.x) * step(f.x, 0.75) * step(0.27, f.y) * step(f.y, 0.85);
        win *= step(0.0, q.y); frame *= step(0.0, q.y);
        float3 wall = _surface.diffuse.rgb * (q.y > 5.4 ? float3(0.52, 0.40, 0.31) : float3(1.0));
        float3 c = mix(wall, wall * 0.6, (frame - win) * fade);
        _surface.diffuse.rgb = mix(c, float3(0.05, 0.07, 0.10), win * mix(0.25, 1.0, fade));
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
    float3 c = mix(\(lin(0x4FB0A6)), \(lin(0x1C8A9A)), smoothstep(0.0, 6.0, deep));
    c = mix(c, \(lin(0x0B4A66)), smoothstep(5.0, 24.0, deep));
    c = mix(\(lin(0x8A9A88)), c, smoothstep(0.0, 1.6, deep));
    float foam = (1.0 - smoothstep(0.05, 0.25 + w2 * 0.35, deep)) * smoothstep(0.35, 0.8, w3 + w1 * 0.3);
    _surface.diffuse = float4(mix(c, float3(0.75), foam * 0.45), 1.0);
    _surface.roughness = mix(0.07, 0.8, foam);
    _surface.metalness = 0.0;
    float2 ws = slopeT.sample(rs, wp.xz / 23.0 + tt * float2(0.018, 0.011)).rg * 0.6 + slopeT.sample(rs, wp.xz / 9.0 - tt * float2(0.021, 0.027)).rg * 0.6 + slopeT.sample(rs, wp.xz / 3.1 + tt * float2(-0.05, 0.04)).rg * 0.35;
    _surface.normal = normalize((scn_frame.viewTransform * float4(normalize(float3(-ws.x, 1.0, -ws.y)), 0.0)).xyz);
    """ }

    // MARK: Clouds
    /// Ray-marched cumulus inside a unit sphere, scaled per cloud. Flat base, billowing top, lit through its own mass.
    static let cloud = """
    #pragma arguments
    texture2d<float, access::sample> rnd;
    \(lightArgs)
    #pragma declaration
    float cn(texture2d<float, access::sample> t, float3 x) {
        constexpr sampler s(filter::linear, address::repeat);
        float3 i = floor(x), f = fract(x);
        f = f * f * (3.0 - 2.0 * f);
        float2 rg = t.sample(s, (i.xy + float2(37.0, 17.0) * i.z + f.xy + 0.5) / 256.0, level(0.0)).rg;
        return mix(rg.x, rg.y, f.z);
    }
    float cd(texture2d<float, access::sample> t, float3 p, float3 off, bool fine) {
        float3 q = p; q.y += 0.42;
        float r = length(q * float3(1.0, q.y < 0.0 ? 5.0 : 0.78, 1.0));
        float3 w = p * float3(2.6, 1.7, 2.3) + off;
        float n = cn(t, w) * 0.55 + cn(t, w * 2.3) * 0.27;
        n += fine ? cn(t, w * 5.1) * 0.13 + cn(t, w * 11.0) * 0.06 : 0.095;
        return clamp((0.80 - r) * 1.5 + (n - 0.47) * 2.6, 0.0, 1.0);
    }
    #pragma transparent
    #pragma body
    float4x4 toObj = scn_node.inverseModelViewTransform;
    float3 ro = (toObj * float4(0.0, 0.0, 0.0, 1.0)).xyz, rd = normalize((toObj * float4(_surface.position, 1.0)).xyz - ro);
    float3 mid = scn_node.modelTransform[3].xyz;
    float3 off = fract(mid * 0.0137) * 90.0 + scn_frame.time * float3(0.012, 0.006, 0.0);
    float b = dot(ro, rd), disc = b * b - dot(ro, ro) + 1.0;
    float4 acc = float4(0.0);
    if (disc > 0.0) {
        float t0 = max(-b - sqrt(disc), 0.0), t1 = -b + sqrt(disc), st = max(t1 - t0, 0.0) / 26.0;
        float2 pix = floor(_surface.position.xy / _surface.position.z * 1400.0);
        float t = t0 + st * fract(52.9829 * fract(dot(pix, float2(0.06711, 0.00584))));
        float3 sl = normalize((scn_node.inverseModelTransform * float4(sunDir, 0.0)).xyz);
        float3 vd = normalize((scn_frame.inverseViewTransform * float4(_surface.position, 0.0)).xyz);
        float fwd = 0.75 + 0.9 * pow(max(dot(vd, sunDir), 0.0), 5.0);
        for (int i = 0; i < 26 && acc.a < 0.98; i++, t += st) {
            float3 p = ro + rd * t;
            float d = cd(rnd, p, off, true);
            if (d < 0.01) continue;
            float sh = cd(rnd, p + sl * 0.13, off, false) * 0.13 + cd(rnd, p + sl * 0.36, off, false) * 0.30;
            float lit = exp(-sh * 7.0) * 0.85 + exp(-sh * 1.6) * 0.22;
            float3 col = skyCol * (0.50 + 0.38 * smoothstep(-0.45, 0.5, p.y)) + sunCol * lit * fwd;
            float a = 1.0 - exp(-d * st * 15.0);
            acc.rgb += (1.0 - acc.a) * a * col;
            acc.a += (1.0 - acc.a) * a;
        }
    }
    float cf = pow(clamp((length(_surface.position) - 700.0) / 5200.0, 0.0, 1.0), 1.2);
    acc.rgb = mix(acc.rgb, skyCol * acc.a, cf);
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
    \(w.real == nil ? "" : "texture2d<float, access::sample> near0T;\n    texture2d<float, access::sample> near1T;\n    texture2d<float, access::sample> photoT;\n    texture2d<float, access::sample> treeT;")
    #pragma declaration
    \(turf)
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
    float2 n0 = (p - float2(\(w.spot(0).x), \(w.spot(0).y))) / 1200.0 + 0.5, n1 = (p - float2(\(w.spot(1).x), \(w.spot(1).y))) / 1200.0 + 0.5, uv = p / \(w.half * 2) + 0.5;
    float3 ph = all(abs(n0 - 0.5) < 0.49) ? near0T.sample(cs, n0, level(2.0)).rgb : all(abs(n1 - 0.5) < 0.49) ? near1T.sample(cs, n1, level(2.0)).rgb : photoT.sample(cs, uv, level(1.0)).rgb;
    float green = smoothstep(1.04, 1.30, ph.g / max(ph.b, 0.01)) * smoothstep(0.80, 0.94, ph.g / max(ph.r, 0.01)) * (1.0 - smoothstep(0.30, 0.45, ph.g));
    float grow = green * smoothstep(0.62, 0.78, up) * step(treeT.sample(cs, uv, level(0.0)).r, 0.05) * step(data.b, 0.3) * (0.55 + 0.6 * nC)
    """) * (1.0 - smoothstep(\(span(w)) * 0.36, \(span(w)) * 0.49, distance(p, eye.xz)));
    grow *= step(41.0, distance(p, target.xz));
    grow = grow < 0.35 + rn.b * 0.3 ? 0.0 : grow;
    float tall = (\(w.real == nil ? "0.28 + rn.r * 0.5" : "0.10 + rn.r * 0.22")) * mix(1.0, 0.75, \(w.real == nil ? "data.b" : "0.0")) * grow, ang = rn.g * 6.283;
    float2 dir = float2(cos(ang), sin(ang));
    float gust = noiseT.sample(rs, p / 60.0 - scn_frame.time * 0.05, level(1.0)).r;
    float2 bend = (dir.yx * 0.35 + float2(0.9, 0.5) * (gust - 0.3) * (0.7 + 0.3 * sin(scn_frame.time * 6.0 + rn.b * 20.0))) * tip * tall * 0.7;
    _geometry.position = float4(p.x + dir.x * side * \(w.real == nil ? 0.045 : 0.014) + bend.x, h - 0.04 + tip * tall, p.y + dir.y * side * \(w.real == nil ? 0.045 : 0.014) + bend.y, 1.0);
    if (grow <= 0.0) { _geometry.position.y = h - 50.0; }
    _geometry.normal = normalize(float3(dir.y * 0.25, 1.0, -dir.x * 0.25));
    float dry = smoothstep(20.0, 210.0, h);
    float3 gc = mix(mix(\(lin(0x7DA645)), \(lin(0xAFA45A)), dry), \(lin(0x86A84E)), data.b) * (0.7 + rn.b * 0.6);
    \(w.real == nil ? "" : "gc = ph * 1.5 * (0.7 + rn.b * 0.6);")
    _geometry.color = float4(gc * (0.45 + 0.75 * tip), 1.0);
    """ }
    static func grassNode(_ w: World) -> (SCNNode, SCNMaterial) {
        var m = Mesh(), r = RNG(5)
        for _ in 0..<90_000 {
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
    float3 zenith;
    float3 horizon;
    \(lightArgs)
    #pragma body
    constexpr sampler rs(filter::linear, address::repeat);
    float3 d = normalize((scn_frame.inverseViewTransform * float4(_surface.position, 0.0)).xyz);
    float h = clamp(d.y, 0.0, 1.0), s = max(dot(d, sunDir), 0.0);
    float3 c = mix(horizon, zenith, 1.0 - exp(-h * 3.6));
    c += sunCol * (pow(s, 6.0) * 0.10 * (1.0 - h) + pow(s, 60.0) * 0.18);
    // High cirrus, combed by the wind
    float2 uv = d.xz / (h + 0.12);
    float ci = noiseT.sample(rs, uv * float2(0.05, 0.16) + scn_frame.time * 0.0004, level(0.0)).r * 0.65 + noiseT.sample(rs, uv * float2(0.13, 0.42) + 0.3, level(0.0)).g * 0.45;
    ci = smoothstep(0.48, 0.95, ci) * smoothstep(0.03, 0.25, h) * 0.55;
    c = mix(c, skyCol * 0.55 + sunCol * (0.5 + pow(s, 8.0)), ci);
    c += sunCol * smoothstep(0.99945, 0.99975, s) * 14.0;
    _output.color = float4(c, 1.0);
    """
    /// The same sky as a small panorama: it lights the scene and shows up in reflections.
    static func panorama(_ zen: V3, _ hor: V3, _ sun: V3, _ dir: V3) -> CGImage {
        let w = 128, h = 64
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for j in 0..<h {
            for i in 0..<w {
                let el = (0.5 - (Float(j) + 0.5) / Float(h)) * .pi, az = ((Float(i) + 0.5) / Float(w) - 0.5) * 2 * .pi
                let d = V3(sin(az) * cos(el), sin(el), -cos(az) * cos(el))
                var c = hor + (zen - hor) * (1 - exp(-max(d.y, 0) * 3.6))
                c += sun * pow(max(dot(d, dir), 0), 10) * 0.25
                // Below the horizon: light bounced off snow, rock and meadows
                if d.y < 0 { let g = (hor * 0.32 + sun * 0.10) * V3(0.95, 1, 0.92); c = hor + (g - hor) * smooth(0, 0.25, -d.y) }
                for k in 0..<3 { px[(j * w + i) * 4 + k] = UInt8(clamp(pow(max(c[k], 0), 1 / 2.2) * 255, 0, 255)) }
            }
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}

/// The valley floor and its mountains: one shared grid layout, drawn in tiles with three levels of detail.
final class Ground {
    let root = SCNNode()
    let heightTex: MTLTexture
    private(set) var dataTex: MTLTexture!
    private var data: [UInt8]
    /// Works on any mesh in world coordinates, so the rock formations use it too.
    let mat = material()
    let n: Int
    private let w: World
    /// The same rock and earth for things that stand on the ground.
    private(set) var solid: SCNMaterial!
    private(set) var photo: MTLTexture?

    init(_ w: World) {
        self.w = w
        shade = Shade(w)
        n = w.cells + 1
        let n = w.cells + 1, cell = w.cell, near0: Float = w.real == nil ? 26 : 45, wide0: Float = w.real == nil ? 210 : 380
        // Sky openness: how far each point sits below its surroundings.
        func blur(_ src: [Float], _ r: Int) -> [Float] {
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
        let hs = w.hs, invented = w.real == nil, near = blur(hs, 9), wide = blur(hs, 38)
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
                    let open = 1 - max(near[k] - h, 0) / near0 - max(wide[k] - h, 0) / wide0
                    for (c, x) in [max(forest, 0.15), w.ice(p), hay, open].enumerated() { o[k * 4 + c] = UInt8(clamp(x, 0, 1) * 255) }
                }
            }
        } }
        data = d
        heightTex = Look.texture(n, n, .r32Float, bytes: hs, row: n * 4, mips: false)

        mat.isDoubleSided = false
        solid = mat
        dress(mat, standing: false)

        // Index lists are the same for every tile. The outer ring is a skirt that hides seams between levels.
        let c = 60, row = c + 3
        let elements = [1, 2, 4].map { step -> SCNGeometryElement in
            let ax = [-1] + stride(from: 0, through: c, by: step) + [c + 1]
            var idx = [UInt16]()
            for b in 0..<(ax.count - 1) { for a in 0..<(ax.count - 1) {
                func v(_ i: Int, _ j: Int) -> UInt16 { UInt16((ax[j] + 1) * row + ax[i] + 1) }
                idx += [v(a, b), v(a, b + 1), v(a + 1, b), v(a + 1, b), v(a, b + 1), v(a + 1, b + 1)]
            } }
            return SCNGeometryElement(indices: idx, primitiveType: .triangles)
        }
        for tj in 0..<(w.cells / c) {
            for ti in 0..<(w.cells / c) {
                var v = [Float]()
                v.reserveCapacity(row * row * 6)
                for b in -1...(c + 1) { for a in -1...(c + 1) {
                    let i = ti * c + min(max(a, 0), c), j = tj * c + min(max(b, 0), c), k = j * n + i
                    let skirt: Float = a < 0 || b < 0 || a > c || b > c ? 14 : 0
                    v += [Float(i) * cell - w.half, hs[k] - skirt, Float(j) * cell - w.half, nor[k * 3], nor[k * 3 + 1], nor[k * 3 + 2]]
                } }
                add(v, elements)
            }
        }

        // Ranges beyond the playable valley, coarser
        let oc: Float = w.real == nil ? 40 : 50, m = Int((w.real == nil ? w.half * 2 : RealMap.far - 50) / oc)
        var ov = [Float](repeating: 0, count: (2 * m + 1) * (2 * m + 1) * 6), oi = [UInt32]()
        ov.withUnsafeMutableBufferPointer { b in
            let o = b.baseAddress!
            DispatchQueue.concurrentPerform(iterations: 2 * m + 1) { j in
                for i in 0...(2 * m) {
                    let p = V2(Float(i - m), Float(j - m)) * oc, inner = max(abs(p.x), abs(p.y)) < w.half + 1
                    if max(abs(p.x), abs(p.y)) < w.half - 3 * oc { continue }
                    let h = w.raw(p), v = normalize(V3(w.raw(p - V2(oc, 0)) - w.raw(p + V2(oc, 0)), 2 * oc, w.raw(p - V2(0, oc)) - w.raw(p + V2(0, oc))))
                    let k = (j * (2 * m + 1) + i) * 6
                    for (c, x) in [p.x, h - (inner ? 16 : 0), p.y, v.x, v.y, v.z].enumerated() { o[k + c] = x }
                }
            }
        }
        for j in 0..<(2 * m) { for i in 0..<(2 * m) where max(abs(Float(i - m) + 0.5), abs(Float(j - m) + 0.5)) * oc > w.half - oc {
            let a = UInt32(j * (2 * m + 1) + i), r = UInt32(2 * m + 1)
            oi += [a, a + r, a + 1, a + 1, a + r, a + r + 1]
        } }
        add(ov, [SCNGeometryElement(indices: oi, primitiveType: .triangles)]).castsShadow = false
    }

    private func dress(_ mat: SCNMaterial, standing: Bool) {
        mat.isDoubleSided = false
        mat.setValue(Look.prop(Look.noise), forKey: "noiseT")
        mat.setValue(Look.prop(Look.slopes), forKey: "slopeT")
        guard let m = w.real else {
            mat.shaderModifiers = [.surface: Look.ground(w), .fragment: Look.sunHaze]
            mat.setValue(Look.prop(shade.near), forKey: "litT")
            Look.follow(mat)
            return
        }
        mat.shaderModifiers = [.surface: Look.photoGround(w), .fragment: Look.longHaze]
        if photo == nil {
            photo = m.texture("photo.jpg")
            near = [m.texture("near0.jpg"), m.texture("near1.jpg")]
            // Abroad there are no photos: colour by height and slope instead.
            farPhoto = m.texture("far.jpg") { i, j, n in
                let p = (V2(Float(i), Float(j)) + 0.5) / Float(n) * RealMap.far * 2 - RealMap.far, q = (p + RealMap.far) / RealMap.farStep
                guard m.foreign[min(Int(q.y + 0.5), RealMap.farN - 1) * RealMap.farN + min(Int(q.x + 0.5), RealMap.farN - 1)] > 0 else { return nil }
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
        for (t, key) in [(photo!, "photoT"), (farPhoto!, "farT"), (tilt!, "tiltT"), (near[0], "near0T"), (near[1], "near1T"), (shade.near, "litT"), (shade.far, "litFarT")] { mat.setValue(Look.prop(t), forKey: key) }
        mat.setValue(NSNumber(value: standing ? 1 : 0), forKey: "standing")
        Look.follow(mat)
        if !standing { let s = material(); dress(s, standing: true); solid = s }
    }
    private var farPhoto: MTLTexture?, tilt: MTLTexture?
    private(set) var near: [MTLTexture] = []
    let shade: Shade

    @discardableResult
    private func add(_ v: [Float], _ el: [SCNGeometryElement]) -> SCNNode {
        let raw = v.withUnsafeBytes { Data($0) }
        let src = [(SCNGeometrySource.Semantic.vertex, 0), (.normal, 12)].map {
            SCNGeometrySource(data: raw, semantic: $0.0, vectorCount: v.count / 6, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: $0.1, dataStride: 24)
        }
        // Custom textures need some coordinates, so positions double as those.
        let uv = SCNGeometrySource(data: raw, semantic: .texcoord, vectorCount: v.count / 6, usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 24)
        let gs = el.map { e -> SCNGeometry in let g = SCNGeometry(sources: src + [uv], elements: [e]); g.materials = [mat]; return g }
        if gs.count == 3 { gs[0].levelsOfDetail = [SCNLevelOfDetail(geometry: gs[1], worldSpaceDistance: w.real == nil ? 700 : 1300), SCNLevelOfDetail(geometry: gs[2], worldSpaceDistance: w.real == nil ? 1700 : 3200)] }
        let nd = SCNNode(geometry: gs[0])
        root.addChildNode(nd)
        if gs.count == 3 {
            // The 10 m version casts the shadows, sunk a little so it never shades the finer surface above it.
            let g = SCNGeometry(sources: src, elements: [el[1]])
            g.materials = [shadowOnly]
            let c = SCNNode(geometry: g)
            c.position.y = -2
            c.categoryBitMask = shadowCategory
            root.addChildNode(c)
            nd.castsShadow = false
        }
        return nd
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
        if let m = w.real { for j in 0..<n { for i in 0..<n { data[(j * n + i) * 4 + 2] = m.wet[min(j * 2, RealMap.n - 1) * RealMap.n + min(i * 2, RealMap.n - 1)] } } }
        dataTex = Look.texture(n, n, .rgba8Unorm, bytes: data, row: n * 4, mips: false)
        for m in [mat, solid!] { m.setValue(Look.prop(dataTex), forKey: "dataT") }
    }
}
