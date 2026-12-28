import Metal
import SceneKit
import simd

/// Light in the air. The view is cut into a grid of cells, fine near the eye and coarse at the horizon. For each cell the GPU works out how much
/// haze and mist it holds and whether a mountain or a cloud keeps the sun off it, then adds everything up from the eye outwards.
/// Whatever is drawn later looks up its own depth once and has its haze, shafts of light and mist.
final class Volume {
    /// How far the grid reaches, in metres.
    static let reach: Float = 36_000
    private static let library: MTLLibrary = {
        do { return try Look.device.makeLibrary(source: source, options: nil) } catch { fatalError("volume shaders: \(error)") }
    }()
    private static func pipe(_ n: String) -> MTLComputePipelineState { try! Look.device.makeComputePipelineState(function: library.makeFunction(name: n)!) }
    private static let fogPipe = pipe("fog"), coverPipe = pipe("cover")

    /// Tileable 3D noise. r: billows, g b a: rounded cells, each finer than the last.
    static let noise: MTLTexture = {
        let n = 96, d = MTLTextureDescriptor()
        d.textureType = .type3D; d.pixelFormat = .rgba8Unorm; d.width = n; d.height = n; d.depth = n; d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
        let t = Look.device.makeTexture(descriptor: d)!, cb = Look.queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!, p = pipe("billows")
        e.setComputePipelineState(p); e.setTexture(t, index: 0)
        e.dispatchThreads(MTLSize(width: n, height: n, depth: n), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        return t
    }()
    private static func grid(_ s: SIMD3<Int>) -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D; d.pixelFormat = .rgba16Float; d.width = s.x; d.height = s.y; d.depth = s.z; d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
        return Look.device.makeTexture(descriptor: d)!
    }

    private(set) var cells = Volume.grid(SIMD3(160, 96, 64))
    /// Clouds seen from straight above, for the shadows they cast.
    let cover: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 640, height: 640, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
        return Look.device.makeTexture(descriptor: d)!
    }()
    private var shafts = true

    /// 0 simple (no shafts), 1 medium, 2 high, 3 ultra.
    func resize(_ q: Int) {
        let s = [SIMD3(96, 60, 40), SIMD3(112, 68, 48), SIMD3(160, 96, 64), SIMD3(224, 136, 96)][q]
        shafts = q > 0
        if cells.width != s.x { cells = Volume.grid(s) }
    }

    struct Air {
        var eye = V3(), right = V3(1, 0, 0), up = V3(0, 1, 0), ahead = V3(0, 0, -1)
        /// Half the width and height of the view, as tangents.
        var open = V2(1, 1)
        var sun = V3(0, 1, 0), sunCol = V3(), skyCol = V3()
        /// Haze against a clear day, thickness of its layer, and mist in the valley with the height of the valley floor.
        var haze: Float = 1, layer: Float = 950, mist: Float = 0, floor: Float = 0
        var time: Float = 0, cloudY: Float = 0, cloudHalf: Float = 1, cloudShade: Float = 1, landHalf: Float = 1
        var clouds: [Cloud] = []
    }
    struct Cloud { var place: SIMD4<Float>, size: SIMD4<Float> }        // xyz and turn; half sizes
    private struct Fog { var eye, right, up, ahead, sun, sunCol, skyCol, a, b, c: SIMD4<Float> }
    private var due: Float = -100

    /// Fills the grid for this frame. Must run on the queue that draws the scene, before it.
    func fill(_ q: MTLCommandQueue, _ air: Air, land: MTLTexture) {
        guard let cb = q.makeCommandBuffer(), let e = cb.makeComputeCommandEncoder() else { return }
        cb.label = "volume"
        if air.time - due > 0.25 || air.time < due {                       // clouds drift slowly
            due = air.time
            var list = air.clouds.isEmpty ? [Cloud(place: SIMD4(1e7, 0, 1e7, 0), size: SIMD4(1, 1, 1, 0))] : air.clouds, k = SIMD4(air.cloudHalf, Float(list.count), air.time, 0)
            e.setComputePipelineState(Volume.coverPipe); e.setTexture(cover, index: 0); e.setTexture(Volume.noise, index: 1)
            e.setBytes(&k, length: 16, index: 0); e.setBytes(&list, length: min(list.count, 120) * MemoryLayout<Cloud>.stride, index: 1)
            e.dispatchThreads(MTLSize(width: cover.width, height: cover.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        var f = Fog(eye: SIMD4(air.eye, air.time), right: SIMD4(air.right * air.open.x, 0), up: SIMD4(air.up * air.open.y, 0), ahead: SIMD4(air.ahead, Volume.reach), sun: SIMD4(air.sun, 0), sunCol: SIMD4(air.sunCol, 0), skyCol: SIMD4(air.skyCol, 0),
                    a: SIMD4(air.haze, air.layer, air.mist, air.floor), b: SIMD4(air.cloudY, air.cloudHalf, air.cloudShade, air.landHalf), c: SIMD4(shafts ? 1 : 0, 0, 0, 0))
        e.setComputePipelineState(Volume.fogPipe)
        e.setTexture(cells, index: 0); e.setTexture(land, index: 1); e.setTexture(cover, index: 2); e.setTexture(Volume.noise, index: 3)
        e.setBytes(&f, length: MemoryLayout<Fog>.stride, index: 0)
        e.dispatchThreads(MTLSize(width: cells.width, height: cells.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        e.endEncoding()
        if let done { cb.addCompletedHandler { c in done((c.gpuEndTime - c.gpuStartTime) * 1000) } }
        cb.commit()
    }
    /// For timing.
    var done: ((Double) -> Void)?

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    static float3 hash3(int3 p, int per, int seed) {
        p = ((p % per) + per) % per;
        uint h = uint(p.x) * 374761393u + uint(p.y) * 668265263u + uint(p.z) * 2147483647u + uint(seed) * 1274126177u;
        h = (h ^ (h >> 13)) * 1274126177u; h ^= h >> 16;
        uint k = h * 747796405u + 2891336453u, j = k * 747796405u + 2891336453u;
        return float3(h & 0xFFFFu, (k >> 8) & 0xFFFFu, (j >> 8) & 0xFFFFu) / 65535.0;
    }
    static float cellsAt(float3 u, int per, int seed) {
        float3 x = u * per; int3 i = int3(floor(x)); float best = 4.0;
        for (int a = -1; a <= 1; a++) for (int b = -1; b <= 1; b++) for (int c = -1; c <= 1; c++) {
            int3 q = i + int3(a, b, c); float3 d = float3(q) + hash3(q, per, seed) - x; best = min(best, dot(d, d));
        }
        return clamp(1.0 - sqrt(best), 0.0, 1.0);
    }
    static float softAt(float3 u, int per, int seed) {
        float3 x = u * per; int3 i = int3(floor(x)); float3 f = fract(x); f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float v = 0.0;
        for (int k = 0; k < 8; k++) { int3 o = int3(k & 1, (k >> 1) & 1, k >> 2); float3 w = mix(1.0 - f, f, float3(o)); v += w.x * w.y * w.z * hash3(i + o, per, seed).x; }
        return v;
    }
    kernel void billows(texture3d<float, access::write> t [[texture(0)]], uint3 id [[thread_position_in_grid]]) {
        float3 u = (float3(id) + 0.5) / float(t.get_width());
        float soft = softAt(u, 4, 1) * 0.5 + softAt(u, 8, 2) * 0.27 + softAt(u, 16, 3) * 0.15 + softAt(u, 32, 4) * 0.08;
        float g = cellsAt(u, 4, 5) * 0.62 + cellsAt(u, 8, 6) * 0.26 + cellsAt(u, 16, 7) * 0.12;
        float b = cellsAt(u, 8, 8) * 0.62 + cellsAt(u, 16, 9) * 0.26 + cellsAt(u, 32, 10) * 0.12, a = cellsAt(u, 16, 11) * 0.7 + cellsAt(u, 32, 12) * 0.3;
        float r = clamp((soft - (1.0 - g) * 0.45) / (1.0 - (1.0 - g) * 0.45) * 1.25, 0.0, 1.0);
        t.write(float4(r, g, b, a), id);
    }

    struct Cloud { float4 place, size; };
    kernel void cover(texture2d<float, access::write> t [[texture(0)]], texture3d<float> noise [[texture(1)]], constant float4 &k [[buffer(0)]], constant Cloud *list [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
        constexpr sampler s(filter::linear, address::repeat);
        float2 p = ((float2(id) + 0.5) / float(t.get_width()) * 2.0 - 1.0) * k.x;
        float ragged = noise.sample(s, float3(p.x / 1300.0, 0.3, p.y / 1300.0)).g, clear = 1.0;
        for (int i = 0; i < int(k.y); i++) {
            float2 d = p - list[i].place.xz; float2 h = list[i].size.xz;
            if (max(abs(d.x), abs(d.y)) > max(h.x, h.y) * 1.2) continue;
            float c = cos(list[i].place.w), sn = sin(list[i].place.w);
            float r = length(float2(d.x * c - d.y * sn, d.x * sn + d.y * c) / h);
            clear *= 1.0 - 0.96 * (1.0 - smoothstep(0.30, 0.92, r + (0.5 - ragged) * 0.7));
        }
        t.write(float4(1.0 - clear), id);
    }

    struct Fog { float4 eye, right, up, ahead, sun, sunCol, skyCol, a, b, c; };
    kernel void fog(texture3d<float, access::write> grid [[texture(0)]], texture2d<float> land [[texture(1)]], texture2d<float> clouds [[texture(2)]], texture3d<float> noise [[texture(3)]],
                    constant Fog &f [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        constexpr sampler cs(filter::linear, address::clamp_to_edge), rs(filter::linear, address::repeat), zs(filter::linear, address::clamp_to_zero);
        int depth = int(grid.get_depth());
        float2 uv = (float2(id) + 0.5) / float2(grid.get_width(), grid.get_height()) * 2.0 - 1.0;
        float3 dir = normalize(f.ahead.xyz + f.right.xyz * uv.x + f.up.xyz * uv.y), sun = f.sun.xyz;
        float mu = max(dot(dir, sun), 0.0);
        // Haze throws most light forwards: it glows towards the sun, and that is where shafts show
        float glow = 0.12 + 0.75 * pow(mu, 4.0) + 1.30 * pow(mu, 24.0);
        float3 beam = f.sunCol.xyz * glow, air = f.skyCol.xyz * float3(0.58, 0.76, 0.98);
        float2 slant = sun.xz / max(sun.y, 0.10);
        float3 sum = float3(0.0); float through = 1.0, r0 = 0.0;
        for (int k = 0; k < depth; k++) {
            // Below all ground, or nothing left to see: the rest of the ray stays as it is
            if (through < 0.004 || f.eye.y + dir.y * r0 < -260.0) { grid.write(float4(sum, through), uint3(id, uint(k))); continue; }
            float w = float(k + 1) / float(depth), r1 = f.ahead.w * w * w * w, len = r1 - r0;
            int parts = f.c.x < 0.5 ? 1 : len > 260.0 ? 2 : 1;
            float thick = 0.0, lit = 0.0;
            for (int j = 0; j < parts; j++) {
                float3 p = f.eye.xyz + dir * (r0 + len * (float(j) + 0.5) / float(parts));
                float d = f.a.x * exp(-max(p.y, 0.0) / f.a.y) / 15000.0;
                float up = p.y - f.a.w;
                if (f.a.z > 0.0 && up < 420.0) {
                    // Mist lies on the valley floor in slow banks
                    float n = noise.sample(rs, (p + float3(f.eye.w * 1.6, 0.0, f.eye.w)) / float3(5200.0, 900.0, 5200.0)).r * 0.65;
                    n += n > 0.02 && len < 900.0 ? noise.sample(rs, (p + float3(f.eye.w * 2.4, 0.0, 0.0)) / float3(1500.0, 420.0, 1500.0)).g * 0.35 : 0.14;
                    d += f.a.z * smoothstep(0.24, 0.62, n) * exp(-max(up, 0.0) / 80.0) / 420.0;
                }
                float l = 1.0;
                if (f.c.x > 0.5) {
                    float2 q = p.xz / (2.0 * f.b.w) + 0.5;
                    if (all(q > 0.0) && all(q < 1.0)) { float top = land.sample(cs, q).r * 6000.0 - 400.0, soft = 14.0 + len * 0.06; l = smoothstep(-soft, soft, p.y - top); }
                    if (p.y < f.b.x) { l *= 1.0 - f.b.z * clouds.sample(zs, (p.xz + slant * (f.b.x - p.y)) / (2.0 * f.b.y) + 0.5).r; }
                }
                thick += d; lit += l * d;
            }
            lit = thick > 0.0 ? lit / thick : 1.0; thick /= float(parts);
            float pass = exp(-thick * len);
            sum += through * (1.0 - pass) * (beam * lit + air * (0.72 + 0.28 * lit));
            through *= pass; r0 = r1;
            grid.write(float4(sum, through), uint3(id, uint(k)));
        }
    }
    """
}
