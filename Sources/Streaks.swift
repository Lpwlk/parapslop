import Metal
import SceneKit
import simd

/// Air made visible around the pilot: soft threads carried by the very wind the wing feels.
/// Orange where it rises, faint blue where it sinks. Fine and dense near the wing, thinner out to 1.7 km.
final class Streaks {
    let node = SCNNode()
    private static let count = 1500, joints = 16, every: Float = 0.36
    private struct Thread { var pts: [V3], age: Float, life: Float, lift: Float, go = V3() }
    private var threads: [Thread] = []
    private let buffer: MTLBuffer, mat = material(unlit: true)
    private var rng = RNG(99), tick: Float = 0, seen: Float = 0, turn = 0
    /// position, direction along the thread, side and brightness
    private static let size = 36

    init() {
        let n = Streaks.count * Streaks.joints * 2
        buffer = Look.device.makeBuffer(length: n * Streaks.size, options: .storageModeShared)!
        memset(buffer.contents(), 0, buffer.length)
        func src(_ f: MTLVertexFormat, _ s: SCNGeometrySource.Semantic, _ o: Int) -> SCNGeometrySource { SCNGeometrySource(buffer: buffer, vertexFormat: f, semantic: s, vertexCount: n, dataOffset: o, dataStride: Streaks.size) }
        var idx: [UInt32] = []
        for k in 0..<Streaks.count { for j in 0..<(Streaks.joints - 1) { let a = UInt32((k * Streaks.joints + j) * 2); idx += [a, a + 1, a + 2, a + 2, a + 1, a + 3] } }
        let g = SCNGeometry(sources: [src(.float3, .vertex, 0), src(.float3, .normal, 12), src(.float3, .texcoord, 24)], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.boundingBox = (SCNVector3(-20000, -9999, -20000), SCNVector3(20000, 9999, 20000))
        mat.shaderModifiers = [.geometry: """
        #pragma varyings
        float3 strand;
        #pragma body
        float3 q = _geometry.position.xyz, along = _geometry.normal;
        float2 uv = _geometry.texcoords[0];                               // side, and brightness with the sign of the lift
        float3 vp = (scn_node.modelViewTransform * float4(q, 1.0)).xyz, vd = (scn_node.modelViewTransform * float4(along, 0.0)).xyz;
        float3 vs = normalize(cross(vd, vp) + float3(1e-5, 0.0, 0.0));
        float far = length(vp), wide = max(0.085, far * 0.00105);
        q += (scn_node.inverseModelViewTransform * float4(vs * uv.x * wide, 0.0)).xyz;
        _geometry.position.xyz = q;
        out.strand = float3(uv.x, uv.y, smoothstep(12.0, 40.0, far) * (1.0 - smoothstep(1250.0, 1700.0, far)));
        """, .fragment: """
        #pragma transparent
        #pragma varyings
        float3 strand;
        #pragma body
        float a = pow(clamp(abs(in.strand.y), 0.0, 1.0), 0.55) * (1.0 - in.strand.x * in.strand.x) * in.strand.z;
        float3 c = in.strand.y > 0.0 ? mix(float3(1.0, 0.36, 0.06), float3(1.0, 0.72, 0.30), a) : float3(0.45, 0.62, 0.85);
        _output.color = float4(c * a, a);
        """]
        mat.writesToDepthBuffer = false; mat.blendMode = .alpha; mat.transparencyMode = .aOne
        g.materials = [mat]
        node.geometry = g; node.castsShadow = false; node.renderingOrder = 12
    }
    private func spawn(_ f: Flight, _ first: Bool) -> Thread {
        // A third close around the pilot, the rest out to where the next climb may be
        let close = rng.f(0, 1) < 0.34, air = f.world.air!, y = f.pos.y + (close ? rng.f(-130, 110) : rng.f(-380, 320))
        var p = V2(f.pos.x, f.pos.z) + V2(f.forward.x, f.forward.z) * 90
        // Half of them start in a thermal within reach, if there is one
        let near = f.world.thermals.indices.map { ($0, air.core($0, at: y, f.time, f.share)) }.filter { $0.1.power > 0.15 && distance($0.1.c, p) < (close ? 420 : 1500) }
        if !near.isEmpty, rng.f(0, 1) < 0.72 { let k = close ? near.min { distance($0.1.c, p) < distance($1.1.c, p) }! : near[min(Int(rng.f(0, 1) * Float(near.count)), near.count - 1)]; let a = rng.f(0, 6.283), r = sqrt(rng.f(0, 1)) * k.1.radius * 1.25; p = k.1.c + V2(cos(a), sin(a)) * r }
        else { let a = rng.f(0, 6.283), r = sqrt(rng.f(0, 1)) * (close ? 270 : 1300); p += V2(cos(a), sin(a)) * r }
        let q = V3(p.x, max(y, f.world.ground(V3(p.x, 0, p.y)) + 4), p.y)
        return Thread(pts: [V3](repeating: q, count: Streaks.joints), age: first ? rng.f(0, 5) : 0, life: rng.f(5, 9), lift: 0)
    }
    func update(_ f: Flight, _ dt: Float, shown: Bool) {
        seen += ((shown ? 1 : 0) - seen) * min(1, dt * 3)
        node.isHidden = seen < 0.02
        if node.isHidden { threads = []; return }
        if threads.isEmpty { threads = (0..<Streaks.count).map { _ in spawn(f, true) } }
        tick += dt; turn += 1
        let push = tick > Streaks.every; if push { tick = 0 }
        let air = f.world.air!, raw = buffer.contents()
        for k in threads.indices {
            threads[k].age += dt
            if threads[k].age > threads[k].life || distance_squared(threads[k].pts[0], f.pos) > 2_900_000 { threads[k] = spawn(f, false) }
            // Asking the air costs time: a twelfth of the threads each frame, the others keep going
            if (k + turn) % 12 == 0 || threads[k].age <= dt * 1.5 { let s = air.sample(threads[k].pts[0], f.time, f.share); threads[k].go = s.total; threads[k].lift += (s.steady.y - threads[k].lift) * 0.4 }
            if push { for j in stride(from: Streaks.joints - 1, to: 0, by: -1) { threads[k].pts[j] = threads[k].pts[j - 1] } }
            threads[k].pts[0] += threads[k].go * dt * 1.6
            let th = threads[k], fade = smooth(0, 0.9, th.age) * (1 - smooth(th.life - 1.2, th.life, th.age)), up = th.lift
            let glow = (up > 0 ? smooth(0.3, 2.6, up) * 0.95 + 0.04 : -(smooth(0.5, 2.5, -up) * 0.35 + 0.03)) * fade * seen
            for j in 0..<Streaks.joints {
                let a = th.pts[max(j - 1, 0)], b = th.pts[min(j + 1, Streaks.joints - 1)], d = a - b, tail = 1 - Float(j) / Float(Streaks.joints - 1), o = (k * Streaks.joints + j) * 2 * Streaks.size
                for side in 0..<2 {
                    let m = raw + o + side * Streaks.size
                    for c in 0..<3 { m.storeBytes(of: th.pts[j][c], toByteOffset: c * 4, as: Float.self); m.storeBytes(of: d[c] + (c == 1 ? 1e-3 : 0), toByteOffset: 12 + c * 4, as: Float.self) }
                    m.storeBytes(of: side == 0 ? -1 : 1, toByteOffset: 24, as: Float.self)
                    m.storeBytes(of: glow * tail, toByteOffset: 28, as: Float.self)
                }
            }
        }
    }
}
