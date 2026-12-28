import SceneKit
import Metal
import simd

/// Wing, lines and pilot. Origin is the pilot's seat; the wing hangs above and -z is forward.
final class GliderNode {
    struct Style {
        /// Main cloth, front band and winglets, band ends. The default is the ADVANCE PI ULS in "white".
        var colors = [0xE6E7EA, 0xDB1F66, 0x27445F]
        var wing = Wing.white
        var spectra: Bool { wing == .spectra }
        var suit = 0x1F5FCB, helmet = 0x1C1E24
        var comp = false, mini = false, pod = false, bottles = 0, reserve = false
        init() {}
        init(_ p: Perks) {
            comp = p.has("w4"); pod = p.has("g1"); bottles = p.maxBoosts; reserve = p.has("p4")
            mini = p.mini; wing = p.wing; colors = wing.colors; suit = wing.suit
            if wing.pattern != 0 { comp = false }                              // the race wing is a longer PI, in the colours you chose
        }
    }

    /// `head` is hidden in first person, where the camera sits at `eye` (in the pilot's own space).
    let root = SCNNode(), wing = SCNNode(), pilot = SCNNode(), head = SCNNode()
    static let eye = V3(0, 0.98, 0.34)
    /// `fabric` is painted by the panel shader, `trim` (winglets, lettering) by its vertex colours.
    private let fabric = material(gloss: 0.3), trim = material(gloss: 0.3), lineMat = material(unlit: true)
    private var cloth: [SCNMaterial] { [fabric, trim, lineMat] }

    // Real dimensions of a PI ULS 22 (flat span 10.06 m, projected 8.26 m, chord 2.77 m), in the pilot's 1.25x scale.
    private static let scale: Float = 1.25
    private struct Plan {
        var span: Float = 10.06, chord: Float = 2.77, arc: Float = 1.07, cells = 38, taper: Float = 0.6, crown: Float = 7.7
        var radius: Float { span / 2 / arc * GliderNode.scale }
        var hub: Float { crown - radius }             // height of the arc's centre above the pilot
    }
    private var arms: [(upper: SCNNode, fore: SCNNode, hand: SCNNode)] = []
    /// The risers of one side, sewn like the real ones: one short trunk splits into a front branch (A and the outer A)
    /// and a rear branch (B and C). Every piece is a straight, loaded strap between two seams.
    private final class RiserSet {
        let side: Float, hook: V3
        var trunk = SCNNode(), front = SCNNode(), rear = SCNNode(), ends: [SCNNode] = [], link = SCNNode(), guide = SCNNode(), mats: [SCNMaterial] = []
        init(_ s: Float) { side = s; hook = V3(0.25 * s, 0.57, -0.05) }
    }
    private var risers: [RiserSet] = []
    /// How much shorter and narrower the line set is than the big wing's.
    private var small: Float = 1
    private var legs: [(thigh: SCNNode, shin: SCNNode, ankle: SCNNode)] = [], speedBar = SCNNode(), stand: Float = 0
    private let podNode = SCNNode()
    /// Middle of the attachment points that A, outer A, B and C pull on, for the right side.
    private var loads = [V3](repeating: V3(0, 7, 0), count: 4)

    private static let webbing = """
    #pragma arguments
    float loose;
    float phase;
    #pragma varyings
    float2 strapUV;
    #pragma body
    out.strapUV = _geometry.texcoords[0];
    float y = _geometry.position.y, belly = sin(y * 3.14159), tm = scn_frame.time;
    // Loaded webbing is as straight as a rod. Only a wing that has stopped pulling lets it sag and wander.
    _geometry.position.x += loose * belly * 0.014 * sin(tm * 6.0 + phase);
    _geometry.position.z += loose * belly * (0.012 + 0.010 * sin(tm * 8.3 + phase * 2.0));
    """
    /// Woven ribbon: a fine herringbone and a stitched line along each edge.
    private static let weave = """
    #pragma varyings
    float2 strapUV;
    #pragma body
    float2 su = in.strapUV;
    float2 cells = float2(su.x * 9.0, su.y * 150.0);
    float fade = 1.0 - smoothstep(0.25, 0.9, max(fwidth(cells.x), fwidth(cells.y)));
    float rib = sin((cells.y + abs(fract(su.x * 2.0) - 0.5) * 5.0) * 3.14159) * 0.5 + 0.5;
    _surface.diffuse.rgb *= 1.0 - 0.40 * rib * fade;
    float edge = min(su.x, 1.0 - su.x), stitch = smoothstep(0.10, 0.13, edge) * (1.0 - smoothstep(0.17, 0.20, edge));
    float dash = step(0.35, fract(su.y * 40.0)), fs = 1.0 - smoothstep(0.2, 0.8, fwidth(su.y * 40.0));
    _surface.diffuse.rgb += stitch * dash * fs * 0.10;
    """
    private var jet: SCNParticleSystem?, tips: [SCNParticleSystem] = []

    private static let flexArgs = """
    #pragma arguments
    float brakeL;
    float brakeR;
    float flap;
    float bar;
    float lean;
    float load;
    float slack;
    float wind;
    float fold;
    float stall;
    float tuckL;
    float tuckR;
    float nerveL;
    float nerveR;
    """
    /// Moves a point P of the wing, at w = (span -1...1, chord 0...1), for brakes, bar, weight shift, load, collapse and stall.
    private static let flex = """
    float b = mix(brakeL, brakeR, smoothstep(-0.22, 0.22, w.x)), au = abs(w.x);   // no step at the centre
    float2 rad = normalize(P.xy - float2(0.0, HUB));   // straight out of the arc
    float v = w.y, in_ = lean * clamp(w.x * 4.0, -1.0, 1.0);                         // in_ > 0 on the inside of the turn
    // Sized from the maker's 71 cm of brake travel: the trailing edge comes down about 60 cm at full brake.
    // The rear 45% hinges down like a flap. The brake fan pulls all of it, a little less at centre and tip.
    float span = mix(0.35, 1.0, smoothstep(0.0, 0.22, au)) * mix(1.0, 0.7, smoothstep(0.85, 1.0, au));
    float t = max(0.0, (v - 0.55) / 0.45), k = b * span * CHORD * (1.0 - 0.45 * au * au);
    float drop = k * 0.22 * pow(t, 1.5), slope = k * 0.22 * 1.5 * sqrt(t) / (0.45 * CHORD);
    P.z -= k * 0.05 * t * t;                 // it folds forward as it comes down
    // Speed bar pulls the nose down and flattens the profile.
    float nose = bar * 0.17 * (1.0 - smoothstep(0.0, 0.75, v));
    // Weight shift: the inner half sinks and sweeps back, the outer half rides up.
    float tilt = in_ * au * au * 0.18;
    P.xy -= rad * (drop + nose + tilt);
    P.z += (max(in_, 0.0) * 0.15 + b * 0.10) * au * au;
    // G-load straightens nothing: it pulls the tips in and arches the wing.
    P.x *= 1.0 - load * 0.015 * au * au;
    P.y -= load * 0.04 * au * au;
    // Front collapse: the leading edge tucks under and back, deepest in the middle, and the tips run ahead.
    float tm = scn_frame.time, mid = 1.0 - 0.55 * au * au, roll_ = fold * mid * (1.0 - smoothstep(0.0, 0.55, v));
    P.xy -= rad * CHORD * (0.34 * roll_ + 0.10 * fold * mid * sin(min(v, 1.0) * 3.14159));
    P.z += CHORD * (0.62 * roll_ * roll_ + fold * (0.30 * (1.0 - au * au) - 0.25 * au * au));
    // Full stall: no pressure, the profile sags, the tips swing forward and inward, the cloth thrashes.
    P.xy -= rad * stall * CHORD * (0.16 * sin(v * 3.14159) + 0.10 * v);
    P.z += stall * CHORD * (0.32 - 0.95 * au * au);
    P.x *= 1.0 - (0.30 * stall + 0.16 * fold) * au;
    // One side folded: from half way out, the tip hangs down and back, and flutters.
    float tk = w.x < 0.0 ? tuckL : tuckR, tq = tk * smoothstep(1.0 - 0.62 * tk, 1.0, au);
    P.xy -= rad * CHORD * tq * (0.62 + 0.25 * v); P.x *= 1.0 - 0.30 * tq; P.z += CHORD * tq * (0.55 - 0.35 * v);
    // Before a side folds its leading edge goes soft: the tip dents and shivers.
    float nerve = w.x < 0.0 ? nerveL : nerveR, dent = nerve * smoothstep(0.35, 1.0, au) * (1.0 - smoothstep(0.0, 0.42, v));
    P.xy -= rad * CHORD * dent * (0.055 + 0.030 * sin(tm * 21.0 + w.x * 40.0));
    float limp = max(max(stall, fold * 0.7), tq * 0.8);
    float crease = sin(w.x * 31.0 + tm * 11.0) * 0.5 + sin(w.x * 13.0 - tm * 17.0 + v * 5.0) + sin(w.x * 57.0 + v * 9.0 - tm * 8.0) * 0.4;
    P.xy += rad * limp * crease * 0.13 * (0.35 + 0.65 * v);
    // Loaded cloth never sits still.
    float fl = sin(scn_frame.time * 15.0 + w.x * 24.0) * 0.012 * smoothstep(0.7, 1.0, v);
    fl += flap * sin(scn_frame.time * 17.0 + w.x * 9.0) * 0.6 * au;
    P.xy += rad * fl;
    """
    private static let deform = """
    \(flexArgs)
    #pragma varyings
    float2 wingUV;
    #pragma body
    out.wingUV = _geometry.texcoords[0];
    float2 w = _geometry.texcoords[0];
    float3 P = _geometry.position.xyz;
    \(flex)
    _geometry.position.xyz = P;
    _geometry.normal = normalize(_geometry.normal + limp * float3(cos(w.x * 31.0 + tm * 11.0) * 0.8 + cos(w.x * 13.0 - tm * 17.0 + v * 5.0) * 0.7, 0.0, roll_ * 0.8 + cos(w.x * 57.0 + v * 9.0) * 0.3));
    // Re-light the folded part, or the fold stays invisible.
    _geometry.normal = normalize(_geometry.normal + float3(0.0, 0.0, slope * dot(_geometry.normal.xy, rad)));
    """
    private static let ropeColor = """
    #pragma transparent
    #pragma varyings
    float4 rope;
    #pragma body
    _surface.diffuse = in.rope;
    _surface.transparent = float4(1.0);
    """
    private static func rgb(_ hex: Int) -> String { let c = Mesh.rgb(hex); return "float3(\(c.x), \(c.y), \(c.z))" }
    /// Lines. Each vertex knows the point of the wing it hangs from and how far up it is (f), so every fork moves with the
    /// cloth above it. Drawn as ribbons that face the camera: never thinner than a pixel, fading out instead of flickering.
    /// Colour code: A muted red, B blue, C magenta, greyer upper cascades, pale brakes.
    private static let rigging = """
    #pragma arguments
    texture2d<float, access::sample> rigT;
    \(Look.lightArgs)
    #pragma varyings
    float4 rope;
    #pragma body
    // Everything that moves comes in one small texture: texels 0-13 are the ends, 14-16 the hands and the state of the cloth
    float4 knob0 = rigT.read(uint2(14, 0)), knob1 = rigT.read(uint2(15, 0)), knob2 = rigT.read(uint2(16, 0));
    float brakeL = knob0.x, brakeR = knob0.y, flap = knob0.z, bar = knob0.w, lean = knob1.x, load = knob1.y, slack = knob1.z, wind = knob1.w, fold = knob2.x, stall = knob2.y, tuckL = knob2.z, tuckR = knob2.w;
    float nerveL = rigT.read(uint2(17, 0)).z, nerveR = rigT.read(uint2(17, 0)).w;
    float4 info = _geometry.color;                                       // span, chord, f, row
    float2 w = info.xy * float2(2.0, 1.0) - float2(1.0, 0.0);
    float f = info.z; int row = int(info.w * 10.0 + 0.5);
    float3 P = _geometry.position.xyz / max(f, 0.001);
    \(flex)
    // Per side: ends of the A, outer A, B and C risers, then brake fork, ring and hand
    int side = w.x < 0.0 ? 0 : 7;
    float3 top = rigT.read(uint2(side + min(row, 4), 0)).xyz;
    float3 Q = f < 0.002 ? top : mix(top, P, f), along = _geometry.normal;
    if (row > 4) {                                                       // 5: ring to fork, 6: hand to ring
        float3 a = rigT.read(uint2(side + row, 0)).xyz, z = rigT.read(uint2(side + row - 1, 0)).xyz;
        Q = mix(a, z, f); along = z - a;
    }
    float2 rib = _geometry.texcoords[0];                                 // edge of the ribbon, height within its own piece
    float belly = sin(fract(rib.y) * 3.14159);
    slack = max(slack, w.x < 0.0 ? rigT.read(uint2(17, 0)).x : rigT.read(uint2(17, 0)).y);
    Q.z += belly * (wind * 0.004 + slack * 0.20);
    Q.x += belly * sign(w.x) * slack * 0.10 * sin(scn_frame.time * 5.0 + w.x * 9.0);
    // Turn the ribbon to the camera
    float3 vp = (scn_node.modelViewTransform * float4(Q, 1.0)).xyz, vd = (scn_node.modelViewTransform * float4(along, 0.0)).xyz;
    float3 vs = normalize(cross(vd, vp) + float3(1e-5, 0.0, 0.0));
    bool upper = rib.y >= 1.0, brakes = row > 3;
    float real = brakes || upper ? 0.0008 : 0.0011, least = length(vp) * 0.00055, wide = max(real, least);
    Q += (scn_node.inverseModelViewTransform * float4(vs * rib.x * wide, 0.0)).xyz;
    float3 c = brakes ? RGB_BRAKE : row < 2 ? RGB_A : row == 2 ? RGB_B : RGB_C;
    if (upper && !brakes) { c = mix(c, RGB_UP, 0.55); }
    if (!upper && !brakes && f < 0.012) { c = RGB_SLEEVE; }                // soft links
    c *= clamp(skyCol * 0.45 + sunCol * 0.65, 0.0, 1.2);
    _geometry.position.xyz = Q;
    out.rope = float4(c, clamp(real / least, upper || brakes ? 0.62 : 0.68, 1.0));
    """.replacingOccurrences(of: "RGB_BRAKE", with: rgb(0xA9ADB2)).replacingOccurrences(of: "RGB_A", with: rgb(0x9C2F3C)).replacingOccurrences(of: "RGB_B", with: rgb(0x2F5C9E))
        .replacingOccurrences(of: "RGB_C", with: rgb(0x8E3A7C)).replacingOccurrences(of: "RGB_UP", with: rgb(0x9FA3AC)).replacingOccurrences(of: "RGB_SLEEVE", with: rgb(0xEFE3B8))

    init(_ st: Style = Style(), detailed: Bool = true) {
        buildWing(st, detailed)
        buildPilot(st)
        root.addChildNode(wing)
        root.addChildNode(pilot)
        if detailed { buildEffects(st) }
    }

    // MARK: Wing
    /// Panel layout of the PI ULS, drawn per pixel: v = 0 centre to 1 tip, x = 0 leading to 1 trailing edge.
    private static let panels = """
    #pragma arguments
    float3 cMain;
    float3 cBand;
    float3 cEnd;
    \(Look.lightArgs)
    #pragma varyings
    float2 wingUV;
    #pragma body
    float2 w = in.wingUV;
    bool top = _surface.diffuse.r > 0.5;
    float x = w.y, s = (w.x + 1.0) * 0.5 * CELLS, f = fract(s), arch = sin(f * 3.14159);
    float vv = abs(w.x), ax = fwidth(x) + 0.001, av = fwidth(vv) + 0.001;
    float3 c = cMain;
    // Every edge follows the span without a step; within a cell it bows out a little, as sewn panels do, and meets the next one on the seam.
    // Front band: one colour across the centre, wedges of the other at its ends
    float k = clamp(vv / 0.64, 0.0, 1.0), bow = 0.022 * arch;
    float front = 0.37 * sqrt(max(0.0, 1.0 - pow(k, 5.0))) + bow * smoothstep(1.0, 0.85, k) - step(1.0, k);
    float3 band = mix(cBand, cEnd, smoothstep(-av, av, vv - (0.33 + 0.42 * pow(max(x, 0.0), 0.8))));
    if (top && PATTERN == 0) { c = mix(c, band, 1.0 - smoothstep(-ax, ax, x - front)); }
    // Rear band on both surfaces: a wedge that changes colour towards the tip
    float rear = mix(1.03, 0.70, smoothstep(0.25, 0.50, vv)) + 0.20 * smoothstep(0.72, 1.0, vv) + bow;
    float3 tail = mix(cBand, cEnd, smoothstep(-av, av, vv - (0.545 + 0.35 * (x - 0.7))));
    if (PATTERN == 0) { c = mix(c, tail, smoothstep(-ax, ax, x - rear)); }
    if (PATTERN == 2) {
        // Eiko: a solid block in the middle of the nose that runs out along the span as a sash and ends at the back of the tip
        float mid = 0.13 + 0.50 * pow(vv, 1.5), wide = 0.105 * (1.0 - 0.45 * vv) * smoothstep(0.97, 0.90, vv);
        float sash = 1.0 - smoothstep(-ax, ax, abs(x - mid) - wide - bow * 0.5);
        c = mix(c, cEnd, sash * (top ? 1.0 : 0.85) * smoothstep(0.20, 0.20 + av, vv));
        float thin = 1.0 - smoothstep(-ax, ax, abs(x - mid - wide - 0.075) - 0.018);
        c = mix(c, cBand, thin * (top ? 1.0 : 0.85) * smoothstep(0.24, 0.24 + av, vv) * smoothstep(0.90, 0.90 - av, vv));
        float block = (1.0 - smoothstep(-ax, ax, x - 0.30 - bow)) * (1.0 - smoothstep(-av, av, vv - 0.27 + 0.22 * x));
        if (top) { c = mix(c, cBand, block); }
        c = mix(c, cEnd, smoothstep(-ax, ax, x - 0.975));
    }
    if (PATTERN == 3) {
        // Niviuk: a stripe that comes in from the tip along the span, opens into a wedge and thins out again; a diamond behind it
        if (!top) { c = mix(c, float3(0.80, 0.81, 0.83), smoothstep(-ax, ax, x - 0.09)); }
        float in_ = smoothstep(0.62, 0.36, vv), mid = 0.44 - 0.22 * in_, wide = mix(0.030, 0.085, smoothstep(0.64, 0.46, vv)) * smoothstep(0.16, 0.40, vv);
        if (top) {
            c = mix(c, cBand, (1.0 - smoothstep(-ax, ax, abs(x - mid) - wide)) * step(0.16, vv));
            float d = vv + 0.32 * (x - 0.68);
            float dia = smoothstep(-ax, ax, x - 0.56) * (1.0 - smoothstep(-ax, ax, x - 0.84)) * smoothstep(-av, av, d - 0.46) * (1.0 - smoothstep(-av, av, d - 0.66));
            c = mix(c, cEnd, dia);
        }
    }
    if (PATTERN == 1) {
        // White heart, a broad sash of pastel blue, pastel orange tips; white pinstripes between them, all swept the same way
        float d = vv + 0.20 * (x - 0.5);
        c = mix(c, cEnd, smoothstep(-av, av, d - 0.36));
        c = mix(c, cMain, 1.0 - smoothstep(0.011, 0.011 + av, abs(d - 0.40)));
        c = mix(c, cMain, smoothstep(-av, av, d - 0.61));
        c = mix(c, cBand, smoothstep(-av, av, d - 0.635));
        c = mix(c, cMain, 1.0 - smoothstep(0.008, 0.008 + av, abs(d - 0.90)));
        // Orange nose over the heart, running out into the sash
        float nose = 0.135 * sqrt(max(0.0, 1.0 - pow(vv / 0.42, 4.0)));
        if (top && vv < 0.42) { c = mix(c, cBand, 1.0 - smoothstep(-ax, ax, x - nose)); }
        c = mix(c, mix(cEnd, cBand, step(0.62, d)), smoothstep(-ax, ax, x - 0.972));
    }
    if (!top) {
        c *= 0.93;
        // Air intakes: dark mouths under the nose of each cell
        float mouth = 0.052 * sqrt(max(arch, 0.0));
        if (vv < 0.9) { c = mix(c, cBand * 0.10 + 0.015, smoothstep(0.003, 0.006, x) * (1.0 - smoothstep(-ax, ax, x - mouth))); }
    }
    // Rib seams, and the diagonal ribs showing through against the light
    float edge = min(f, 1.0 - f), fs = fwidth(s);
    float seam = (1.0 - smoothstep(0.02, 0.05 + fs, edge)) * clamp(0.6 / (1.0 + fs * 3.0), 0.0, 1.0);
    c *= 1.0 - seam * 0.26;
    // Small extra ribs halve each cell at the trailing edge
    float mini_ = smoothstep(0.80, 0.84, x) * (1.0 - smoothstep(0.015, 0.035 + fs, abs(f - 0.5))) * clamp(0.6 / (1.0 + fs * 3.0), 0.0, 1.0);
    c *= 1.0 - mini_ * 0.16;
    // Ripstop: a fine square weave, only from very close
    float2 rip = abs(fract(float2(s * 9.0, x * 120.0)) - 0.5), rf = fwidth(float2(s * 9.0, x * 120.0));
    float2 thread_ = smoothstep(0.5 - rf * 1.2 - 0.04, float2(0.5), rip) * (1.0 - smoothstep(0.15, 0.45, rf));
    c *= 1.0 - max(thread_.x, thread_.y) * 0.05;
    // The cloth is stretched between the ribs: shallow folds fan out from the seams towards the back
    float tension = sin(x * 46.0 + sin(s * 1.7) * 2.0) * sin(x * 19.0 + s * 0.9) * smoothstep(0.30, 0.0, edge) * smoothstep(0.12, 0.35, x) * (1.0 - smoothstep(0.02, 0.10, fwidth(x) * 7.0));
    _surface.normal = normalize(_surface.normal + normalize(cross(_surface.normal, float3(1.0, 0.0, 0.0)) + 1e-4) * tension * 0.10);
    c *= 1.0 - 0.10 * (1.0 - smoothstep(0.0, 0.004 + ax, abs(x - 0.06))) * (top ? 1.0 : 0.0);
    float3 sv = normalize((scn_frame.viewTransform * float4(sunDir, 0.0)).xyz);
    float through = max(dot(-_surface.normal, sv), 0.0);
    float ribs = (1.0 - 0.35 * (1.0 - smoothstep(0.03, 0.14, edge))) * (0.86 + 0.14 * smoothstep(0.1, 0.3, abs(fract(x * 3.5) - 0.5)));
    _surface.diffuse = float4(c, 1.0);
    _surface.emission.rgb += c * sunCol * through * 0.45 * ribs;
    """
    /// Lettering strokes on a 1 x 1.4 grid.
    private static let glyphs: [Character: [[V2]]] = [
        " ": [], "K": [[V2(0, 0), V2(0, 1.4)], [V2(0.95, 1.4), V2(0, 0.6)], [V2(0.3, 0.85), V2(1, 0)]], "O": [[V2(0.3, 0), V2(0, 0.35), V2(0, 1.05), V2(0.3, 1.4), V2(0.7, 1.4), V2(1, 1.05), V2(1, 0.35), V2(0.7, 0), V2(0.3, 0)]],
        "Y": [[V2(0, 1.4), V2(0.5, 0.7), V2(1, 1.4)], [V2(0.5, 0.7), V2(0.5, 0)]], "T": [[V2(0, 1.4), V2(1, 1.4)], [V2(0.5, 1.4), V2(0.5, 0)]], "H": [[V2(0, 0), V2(0, 1.4)], [V2(1, 0), V2(1, 1.4)], [V2(0, 0.7), V2(1, 0.7)]],
        "R": [[V2(0, 0), V2(0, 1.4), V2(0.75, 1.4), V2(1, 1.2), V2(1, 0.8), V2(0.75, 0.6), V2(0, 0.6)], [V2(0.55, 0.6), V2(1, 0)]],
        "2": [[V2(0, 1.1), V2(0.3, 1.4), V2(0.7, 1.4), V2(1, 1.1), V2(0.95, 0.8), V2(0, 0), V2(1, 0)]], "5": [[V2(1, 1.4), V2(0.1, 1.4), V2(0.05, 0.8), V2(0.7, 0.85), V2(1, 0.55), V2(0.95, 0.2), V2(0.65, 0), V2(0, 0.05)]],
        "Λ": [[V2(0, 0), V2(0.5, 1.4), V2(1, 0)]], "D": [[V2(0, 0), V2(0, 1.4), V2(0.6, 1.4), V2(1, 1), V2(1, 0.4), V2(0.6, 0), V2(0, 0)]],
        "M": [[V2(0, 0), V2(0, 1.4), V2(0.5, 0.6), V2(1, 1.4), V2(1, 0)]], "V": [[V2(0, 1.4), V2(0.5, 0), V2(1, 1.4)]], "N": [[V2(0, 0), V2(0, 1.4), V2(1, 0), V2(1, 1.4)]],
        "C": [[V2(1, 1.15), V2(0.7, 1.4), V2(0.3, 1.4), V2(0, 1.05), V2(0, 0.35), V2(0.3, 0), V2(0.7, 0), V2(1, 0.25)]],
        "E": [[V2(0.95, 0), V2(0, 0), V2(0, 1.4), V2(0.95, 1.4)], [V2(0, 0.7), V2(0.85, 0.7)]], "P": [[V2(0, 0), V2(0, 1.4), V2(0.75, 1.4), V2(1, 1.2), V2(1, 0.8), V2(0.75, 0.6), V2(0, 0.6)]],
        "I": [[V2(0.3, 0), V2(0.3, 1.4)]], "U": [[V2(0, 1.4), V2(0, 0.3), V2(0.3, 0), V2(0.7, 0), V2(1, 0.3), V2(1, 1.4)]], "L": [[V2(0, 1.4), V2(0, 0), V2(0.9, 0)]],
        "S": [[V2(1, 1.2), V2(0.7, 1.4), V2(0.3, 1.4), V2(0, 1.15), V2(0.1, 0.8), V2(0.9, 0.6), V2(1, 0.25), V2(0.7, 0), V2(0.3, 0), V2(0, 0.2)]],
    ]

    private func buildWing(_ st: Style, _ detailed: Bool) {
        small = st.mini ? 0.82 : 1
        // Flat span, chord and cells as published by the makers
        let plan = st.mini ? Plan(span: 7.7, chord: 2.35, arc: 1.0, cells: 30, taper: 0.5, crown: 6.5) : st.wing == .eiko ? Plan(span: 10.04, chord: 2.60, arc: 1.05, cells: 38, taper: 0.54, crown: 7.5)
            : st.wing == .koyot ? Plan(span: 10.72, chord: 2.77, arc: 1.06, cells: 39, taper: 0.56, crown: 7.9) : st.wing == .hiko ? Plan(span: 10.62, chord: 2.38, arc: 1.08, cells: 55, taper: 0.64, crown: 7.6) : st.comp ? Plan(span: 12.2, chord: 2.45, arc: 1.05, cells: 56, taper: 0.72) : Plan()
        let K = GliderNode.scale, R = plan.radius, arc = plan.arc, hub = plan.hub, root0 = plan.chord * K, cells = plan.cells, sub = detailed ? 8 : 2
        let xs: [Float] = [0, 0.004, 0.012, 0.028, 0.055, 0.1, 0.17, 0.25, 0.34, 0.43, 0.53, 0.62, 0.71, 0.80, 0.86, 0.93, 1]

        // The leading edge sweeps back like an ellipse, the trailing edge comes gently forward.
        func sweep(_ u: Float) -> Float { plan.taper * (1 - sqrt(max(0, 1 - 0.985 * u * u))) }
        func chord(_ u: Float) -> Float { root0 * (1 - 0.2 * u * u - sweep(u)) }
        /// How a cell rounds out between its ribs: a true arc, not a crease. Behind 80 % of the chord a small rib splits it in two.
        func bulge(_ f: Float, _ x: Float) -> Float {
            let one = 4 * f * (1 - f), h = (f * 2).truncatingRemainder(dividingBy: 1), two = 4 * h * (1 - h) * 0.55
            return one + (two - one) * smooth(0.78, 0.86, x)
        }
        func pt(_ u: Float, _ x: Float, _ up: Bool) -> V3 {
            let a = u * arc, c = chord(u)
            let yt = 5 * 0.175 * (0.2969 * sqrt(x) - 0.126 * x - 0.3516 * x * x + 0.2843 * x * x * x - 0.1036 * x * x * x * x)
            let camber = 0.11 * x * (1 - x)
            // Air pressure rounds each cell out between its ribs.
            let q = (u + 1) / 2 * Float(cells), f = q - floor(q)
            let puff = bulge(f, x) * 0.20 * (2 * R * arc / Float(cells)) * (1 - 0.55 * x) * min(1, x * 14 + 0.12)
            let th = c * (up ? yt + camber : -0.5 * yt + camber) + (up ? puff : -puff * 0.6)
            let rr = R + th - 0.3 * pow(abs(u), 9)
            return V3(sin(a) * rr, hub + cos(a) * rr, root0 * (sweep(u) - 0.4) + x * c)
        }
        func normal(_ u: Float, _ x: Float, _ up: Bool) -> V3 {
            let e: Float = 0.003, x0 = max(0.0008, x - e), x1 = min(1, x + e), u0 = max(-1, u - e), u1 = min(1, u + e)
            let n = normalize(cross(pt(u, x1, up) - pt(u, x0, up), pt(u1, x, up) - pt(u0, x, up)))
            let out = V3(sin(u * arc), cos(u * arc), 0) * (up ? 1 : -1) + V3(0, 0, x < 0.02 ? -1.5 : 0)
            return dot(n, out) < 0 ? -n : n
        }

        var m = Mesh()
        func put(_ q: [V3], _ n: [V3], _ t: [V2], _ col: V3, _ m: inout Mesh) {
            for k in [(0, 1, 2), (0, 2, 3)] {
                let before = m.p.count
                m.soft(q[k.0], q[k.1], q[k.2], n[k.0], n[k.1], n[k.2], col, col, col)
                if m.p.count > before { m.uv += m.p[before + 1] == q[k.1] ? [t[k.0], t[k.1], t[k.2]] : [t[k.0], t[k.2], t[k.1]] }
            }
        }
        let steps = cells * sub
        for side in [true, false] {
            let grid = (0...steps).map { i -> [(V3, V3, V2)] in
                let u = Float(i) / Float(steps) * 2 - 1
                return xs.map { (pt(u, $0, side), normal(u, $0, side), V2(u, $0)) }
            }
            for i in 0..<steps { for j in 0..<(xs.count - 1) {
                let q = [grid[i][j], grid[i + 1][j], grid[i + 1][j + 1], grid[i][j + 1]]
                put(q.map(\.0), q.map(\.1), q.map(\.2), side ? V3(1, 0, 0) : V3(), &m)
            } }
        }
        for u: Float in [-1, 1] {                               // close the tips
            for j in 0..<(xs.count - 1) {
                put([pt(u, xs[j], true), pt(u, xs[j + 1], true), pt(u, xs[j + 1], false), pt(u, xs[j], false)], [V3](repeating: V3(u, 0, 0), count: 4),
                    [V2(u, xs[j]), V2(u, xs[j + 1]), V2(u, xs[j + 1]), V2(u, xs[j])], V3(1, 0, 0), &m)
            }
        }
        fabric.emission.contents = NSColor(white: 0.03, alpha: 1)
        wing.addChildNode(m.node(fabric))

        // Winglets: slim inflated fins near the tips, pointing past the trailing edge
        var d = Mesh()
        let fin = Mesh.rgb(st.colors[1])
        for s: Float in st.wing.pattern < 2 ? [-1, 1] : [] {
            let u = 0.74 * s, out = V3(sin(u * arc), cos(u * arc), 0), along = V3(cos(u * arc), -sin(u * arc), 0) * s, n = 14
            func rib(_ k: Int) -> (V3, V3, V3, Float) {
                let f = Float(k) / Float(n), x = 0.34 + 0.6 * f, b = pt(u, x, true) - out * 0.03, w = 0.075 * K * sin(.pi * min(1, pow(f, 0.7) * 0.97 + 0.02))
                return (b - along * w, b + along * w, b + (out * 0.94 + along * 0.34) * (0.36 * K * pow(f, 0.8)) + V3(0, 0, 0.30 * K * f * f), x)
            }
            for k in 0..<n {
                let a = rib(k), b = rib(k + 1)
                put([a.0, b.0, b.2, a.2], [-along, -along, normalize(out - along), normalize(out - along)], [V2(u, a.3), V2(u, b.3), V2(u, b.3), V2(u, a.3)], fin, &d)
                put([a.1, b.1, b.2, a.2], [along, along, normalize(out + along), normalize(out + along)], [V2(u, a.3), V2(u, b.3), V2(u, b.3), V2(u, a.3)], fin, &d)
            }
            let e = rib(n)
            put([e.0, e.1, e.2, e.2], [V3](repeating: V3(0, 0, 1), count: 4), [V2](repeating: V2(u, e.3), count: 4), fin, &d)
        }
        // Lettering runs along the chord, upright when seen from outside (top) or from the far side (underneath)
        func write(_ text: String, _ v: Float, _ x0: Float, _ size: Float, top: Bool, side s: Float, _ col: V3) {
            let u0 = v * s, c = chord(u0), step = size * 1.36, len = Float(text.count) * step, forwards = (s < 0) == top
            for (i, ch) in text.enumerated() {
                for line in GliderNode.glyphs[ch] ?? [] {
                    func at(_ p: V2, _ o: V2) -> (V3, V2) {
                        let q = p * size + o, along = Float(i) * step + q.x
                        let x = x0 + (forwards ? along : len - along) / c, u = u0 - s * q.y / (R * arc)
                        let out = V3(sin(u * arc), cos(u * arc), 0) * (top ? 1 : -1)
                        return (pt(u, x, top) + out * 0.012, V2(u, x))
                    }
                    for (a, b) in zip(line, line.dropFirst()) {
                        let dir = normalize(b - a), w = V2(-dir.y, dir.x) * size * 0.09, e = dir * size * 0.05, cuts = 4
                        for k in 0..<cuts {
                            let p = a + (b - a) * Float(k) / Float(cuts), q = a + (b - a) * Float(k + 1) / Float(cuts)
                            let v = [at(p, w - e), at(q, w + e), at(q, -w + e), at(p, -w - e)], nn = normal(u0, x0 + 0.1, top)
                            put(v.map(\.0), [V3](repeating: nn, count: 4), v.map(\.1), col, &d)
                        }
                    }
                }
            }
        }
        if detailed {
            let ink = st.mini ? Mesh.rgb(0x33465A) : st.comp ? Mesh.rgb(0xEDEEF1) : Mesh.rgb(0x1A1C22)
            for s: Float in [-1, 1] {
                if st.mini { write("MINI", 0.84, 0.26, 0.10 * K, top: true, side: s, ink); write("MINI", 0.70, 0.22, 0.17 * K, top: false, side: s, ink); continue }
                switch st.wing {
                case .eiko: write("EIKO 2", 0.80, 0.30, 0.13 * K, top: false, side: s, ink); write("SUPΛIR", 0.90, 0.30, 0.075 * K, top: true, side: s, ink); continue
                case .koyot: write("KOYOT 5", 0.84, 0.56, 0.085 * K, top: true, side: s, Mesh.rgb(0xE9EAEC)); write("NIVIUK", 0.66, 0.30, 0.15 * K, top: false, side: s, Mesh.rgb(0xD8262B)); continue
                case .hiko: write("HIKO P", 0.84, 0.56, 0.085 * K, top: true, side: s, Mesh.rgb(0xE9EAEC)); write("NIVIUK", 0.66, 0.30, 0.15 * K, top: false, side: s, Mesh.rgb(0xC2185F)); continue
                default: break
                }
                write("ΛDVΛNCE", 0.865, 0.24, 0.078 * K, top: true, side: s, st.spectra ? Mesh.rgb(0xE4E8E8) : ink)
                if !st.comp { write("PI ULS", 0.80, 0.2, 0.095 * K, top: false, side: s, st.spectra ? Mesh.rgb(0xE4E8E8) : ink) }
            }
        }
        wing.addChildNode(d.node(trim))

        // Lines: a main line per group, two forks above it, then the attachment points on the ribs. Four risers a side, plus the brakes.
        var rig = Mesh()
        let tabs: Float = detailed ? 0.06 : 0
        let foot = V3(0.27, 1.25, 0)
        struct End { var target: V3, w: V2, f: Float }
        func line(_ a: End, _ b: End, row: Int, upper: Bool, from t0: Float = 0, to t1: Float = 1) {
            let base = V3(foot.x * (a.w.x < 0 ? -1 : 1), foot.y, 0)
            let p0: V3 = base * (1 - a.f) + a.target * a.f, p1: V3 = base * (1 - b.f) + b.target * b.f
            let dir = normalize(p1 - p0)
            func v(_ e: End, _ side: Float, _ t: Float) {
                rig.p.append(e.target * max(e.f, 0.001)); rig.n.append(dir)
                rig.c.append(SIMD4((e.w.x + 1) / 2, e.w.y, max(e.f, 0.001), Float(row) / 10))
                rig.uv.append(V2(side, min(t, 0.999) + (upper ? 1 : 0)))
            }
            v(a, -1, t0); v(a, 1, t0); v(b, 1, t1)
            v(a, -1, t0); v(b, 1, t1); v(b, -1, t1)
        }
        func attach(_ u: Float, _ x: Float) -> End {
            // Always on a rib, never in the middle of a cell; the line ends in the loop of a small tab sewn into the seam
            let ribs = Float(cells), q = min(((u + 1) / 2 * ribs).rounded(), ribs - 1) / ribs * 2 - 1
            let out = V3(sin(q * arc), cos(q * arc), 0), skin = pt(q, x, false)
            return End(target: x < 0.99 ? skin - out * tabs : skin, w: V2(q, x), f: 1)
        }
        var loops = Mesh()
        func tab(_ e: End) {
            let q = e.w.x, out = V3(sin(q * arc), cos(q * arc), 0), across = V3(cos(q * arc), -sin(q * arc), 0), top = e.target + out * (tabs + 0.02)
            for (side, wide) in [(across, Float(0.004)), (V3(0, 0, 1), Float(0.028))] {
                let a = side * wide, n = cross(side, out)
                put([top - a * 1.5, top + a * 1.5, e.target + a, e.target - a], [n, n, n, n], [V2](repeating: e.w, count: 4), Mesh.rgb(st.mini ? 0x4A5B6E : 0x2A303A), &loops)
            }
        }
        func mirrored(_ e: End, _ s: Float) -> End { End(target: V3(e.target.x * s, e.target.y, e.target.z), w: V2(e.w.x * s, e.w.y), f: e.f) }
        func middle(_ e: [End], _ f: Float) -> End {
            let n = Float(e.count)
            return End(target: e.map(\.target).reduce(V3(), +) / n, w: e.map(\.w).reduce(V2(), +) / n, f: f)
        }
        let groups = detailed ? 4 : 3
        var pullers = [[V3]](repeating: [], count: 4)
        for (r, x) in ([0.1, 0.34, 0.62] as [Float]).enumerated() {
            for g in 0..<groups {
                let row = r == 0 ? (g == groups - 1 ? 1 : 0) : r + 1
                // Attachment points spread evenly from the centre to the tip
                let points = (0..<4).map { attach((Float(g * 4 + $0) + 0.75) / Float(groups * 4) * 0.985, x) }
                let pairs = [middle(Array(points[0...1]), 0.84), middle(Array(points[2...3]), 0.84)], fork = middle(points, 0.58)
                pullers[row].append(fork.target)
                if detailed { for p in points { tab(p); tab(mirrored(p, -1)) } }
                for s: Float in [-1, 1] {
                    let cuts = detailed ? 6 : 1, m = mirrored(fork, s)
                    for c in 0..<cuts {
                        let a = Float(c) / Float(cuts), b = Float(c + 1) / Float(cuts)
                        // The first piece is short: it is the soft link on the riser.
                        func rise(_ t: Float) -> Float { t == 0 ? 0 : cuts > 1 && t < 0.2 ? 0.017 : t * 0.58 }
                        line(End(target: m.target, w: m.w, f: rise(a)), End(target: m.target, w: m.w, f: rise(b)), row: row, upper: false, from: a, to: b)
                    }
                    for (k, p) in pairs.enumerated() {
                        let q = mirrored(p, s)
                        line(m, q, row: row, upper: false)
                        for e in points[(k * 2)...(k * 2 + 1)] { line(q, mirrored(e, s), row: row, upper: true) }
                    }
                }
            }
        }
        for r in 0..<4 { loads[r] = pullers[r].isEmpty ? loads[0] : pullers[r].reduce(V3(), +) / Float(pullers[r].count) }
        for s: Float in [-1, 1] {
            for g in 0..<(detailed ? 4 : 2) {
                let step: Float = detailed ? 0.19 : 0.38, u0 = 0.17 + Float(g) * step
                let points = (0..<3).map { attach(u0 + Float($0) * step / 3, 1) }, fork = middle(points, 0.6), q = mirrored(fork, s)
                line(End(target: q.target, w: q.w, f: 0), q, row: 4, upper: false)
                for e in points { line(q, mirrored(e, s), row: 4, upper: true) }
            }
        }
        for s: Float in [-1, 1] {
            for row in 5...6 { line(End(target: V3(s, 0, 0), w: V2(s * 0.5, 1), f: 0), End(target: V3(s, 1, 0), w: V2(s * 0.5, 1), f: 1), row: row, upper: false) }
        }
        lineMat.blendMode = .alpha
        lineMat.transparencyMode = .aOne
        lineMat.isDoubleSided = true
        lineMat.writesToDepthBuffer = false
        let ln = rig.node(lineMat, shadow: false)
        ln.geometry!.boundingBox = (SCNVector3(-9, -2, -6), SCNVector3(9, 12, 6))
        wing.addChildNode(ln)
        if detailed { wing.addChildNode(loops.node(trim, shadow: false)) }
        for (k, c) in zip(["cMain", "cBand", "cEnd"], st.colors) { fabric.setValue(NSValue(scnVector3: SCNVector3(Mesh.rgb(c))), forKey: k) }
        let bend = GliderNode.deform.replacingOccurrences(of: "CHORD", with: "\(root0)").replacingOccurrences(of: "HUB", with: "\(hub)")
        let ropes = GliderNode.rigging.replacingOccurrences(of: "CHORD", with: "\(root0)").replacingOccurrences(of: "HUB", with: "\(hub)")
        for mt in cloth {
            var mods: [SCNShaderModifierEntryPoint: String] = [.geometry: mt === lineMat ? ropes : bend]
            if mt === fabric { mods[.surface] = GliderNode.panels.replacingOccurrences(of: "CELLS", with: "\(cells).0").replacingOccurrences(of: "PATTERN", with: "\(st.wing.pattern)") } else if mt === trim { mods[.surface] = Look.cloth } else { mods[.surface] = GliderNode.ropeColor }
            mt.shaderModifiers = mods
            set(mt)
            Look.follow(mt)
        }
    }
    /// Where the brake line splits: follows the hand, and the wing when it folds back or stalls.
    private static func brakeFork(_ s: Float, _ b: Float = 0, fold: Float = 0, stall: Float = 0) -> V3 { V3(1.25 * s, 4.7 - b * 0.62, 1.15 + fold * 0.35 - stall * 0.2) }
    private func set(_ m: SCNMaterial, _ l: Float = 0, _ r: Float = 0, flap: Float = 0, bar: Float = 0, lean: Float = 0, load: Float = 0, slack: Float = 0, wind: Float = 0.5, fold: Float = 0, stall: Float = 0) {
        if m === lineMat {
            rig[14] = SIMD4(l, r, flap, bar); rig[15] = SIMD4(lean, load, slack, wind); rig[16] = SIMD4(fold, stall, tuck.x, tuck.y); rig[17] = SIMD4(loose.x, loose.y, nerve.x, nerve.y)
            sendRig()
            return
        }
        for (k, v) in [("brakeL", l), ("brakeR", r), ("flap", flap), ("bar", bar), ("lean", lean), ("load", load), ("slack", slack), ("fold", fold), ("stall", stall), ("wind", wind), ("tuckL", tuck.x), ("tuckR", tuck.y), ("nerveL", nerve.x), ("nerveR", nerve.y)] { m.setValue(NSNumber(value: v), forKey: k) }
    }

    // MARK: Pilot
    private func buildPilot(_ st: Style) {
        typealias R = Mesh.Ring
        let suit = Mesh.rgb(st.suit), dark = Mesh.rgb(0x20242F), mid = Mesh.rgb(0x24272F), ink = Mesh.rgb(0x15171C), accent = Mesh.rgb(0x2F7BF0)
        let skin = Mesh.rgb(0xE3AC86), sole = Mesh.rgb(0x0D0E12), white = Mesh.rgb(0xF4F4F4)
        var m = Mesh(), shell = Mesh(), glass = Mesh(), metal = Mesh()      // cloth, painted plastic, visor, hardware
        var neck = Mesh(), helmet = Mesh()

        // Big down jacket: blue body, black yoke and cuffs
        var down = Mesh()
        func body(_ y: Float) -> (c: V3, rx: Float, rz: Float) {
            let k: [(Float, Float, Float, Float)] = [(-0.03, 0.045, 0.245, 0.19), (0.05, 0.06, 0.265, 0.205), (0.2, 0.1, 0.272, 0.205), (0.42, 0.16, 0.282, 0.205), (0.55, 0.19, 0.275, 0.19), (0.65, 0.21, 0.225, 0.16), (0.74, 0.225, 0.13, 0.115)]
            var i = 0
            while i < k.count - 2, y > k[i + 1].0 { i += 1 }
            let a = k[i], b = k[i + 1], f = smooth(a.0, b.0, y)
            return (V3(0, y, lerp(a.1, b.1, f)), lerp(a.2, b.2, f), lerp(a.3, b.3, f))
        }
        down.quilt(rows: 84, cols: 60, baffles: 9.5, puff: 0.021, seed: 3) { v, a in
            let q = body(-0.03 + 0.77 * v), d = V3(cos(a), 0, sin(a))
            // Shoulder straps press the down flat; the zip pulls the front in.
            let front = smooth(0.2, 0.7, -d.z), press = front * exp(-pow((abs(d.x * q.rx) - 0.17) / 0.032, 2)) * 0.022 + front * exp(-pow(d.x * q.rx / 0.012, 2)) * 0.012
            let hem = v < 0.03 ? 0.03 : 0 as Float, w = 1 - press / q.rx - hem
            let yoke = q.c.y > 0.545 + 0.03 * abs(d.x), side = abs(d.x) > 0.93 && q.c.y < 0.5
            return (q.c + V3(d.x * q.rx * w, 0, d.z * q.rz * w), d, abs(d.x * q.rx) < 0.007 && d.z < 0 ? Mesh.rgb(0x5A616E) : yoke || side || v < 0.035 ? ink : suit)
        }
        // Pocket zips and a small badge
        for s: Float in [-1, 1] { m.tube(V3(0.115 * s, 0.10, -0.118), V3(0.155 * s, 0.24, -0.095), 0.0045, ink, sides: 6) }
        m.box(V3(-0.085, 0.50, -0.028), V3(0.05, 0.016, 0.012), white)
        neck.loft([R(c: V3(0, 0.7, 0.23), rx: 0.075, ry: 0.075), R(c: V3(0, 0.8, 0.23), rx: 0.075, ry: 0.075)], sides: 16) { _, _ in skin }
        // Tall collar, and the hood rolled up behind the neck
        var hood = Mesh()
        hood.quilt(rows: 22, cols: 40, baffles: 2, puff: 0.014, seed: 8) { v, a in
            let d = V3(cos(a), 0, sin(a)), r = lerp(0.128, 0.112, v)
            return (V3(d.x * r, 0.69 + 0.115 * v + 0.02 * v * d.z, 0.222 + d.z * r * 0.95), d, v > 0.93 ? suit : ink)
        }
        hood.quilt(rows: 60, cols: 24, baffles: 7, puff: 0.012, seed: 12) { v, a in
            let g = (v - 0.5) * 4.1, fat = 0.058 * sqrt(max(0.02, 1 - pow(abs(v - 0.5) * 2, 3))), out = V3(sin(g), 0, cos(g))
            let d = out * cos(a) + V3(0, sin(a), 0)
            return (V3(0, 0.725, 0.225) + out * V3(0.152, 0, 0.158) + d * fat, d, a > 0.6 && a < 2.2 ? suit : ink)
        }

        // Full-face helmet: shell with a chin bar and vents, mirrored visor, camera
        let hel = Mesh.rgb(st.helmet), hc = V3(0, 0.96, 0.19), hr = V3(0.165, 0.185, 0.2)
        helmet.blob(hc, hr, detail: 4, bump: { d in
            1 + 0.13 * smooth(0.45, 0.85, -d.z) * smooth(0.1, 0.45, -d.y) - 0.05 * smooth(0.5, 0.9, -d.z) * (1 - smooth(0, 0.3, abs(d.y - 0.08)))
        }) { d in d.y < -0.72 ? dark : hel }
        for x: Float in [-0.045, 0.045] { helmet.patch(hc + V3(x, 0, 0), hr * V3(0.97, 1.012, 1.012), az: -0.09...0.09, el: 0.5...2.9, accent) }
        for x: Float in [-0.05, 0, 0.05] { helmet.box(hc + V3(x, -0.115, -0.198), V3(0.03, 0.012, 0.02), dark) }
        for t: Float in [-1, 1] {
            helmet.blob(hc + V3(0.163 * t, 0.015, -0.02), V3(0.016, 0.036, 0.036), detail: 2) { _ in dark }        // visor hinge
            helmet.box(hc + V3(0.09 * t, 0.158, -0.03), V3(0.03, 0.014, 0.07), dark)
        }
        helmet.patch(hc, hr * 1.02, az: -1.25...1.25, el: -0.27...0.45, dark)
        glass.patch(hc, hr * 1.05, az: -1.18...1.18, el: -0.21...0.39, Mesh.rgb(0x6FA6D8))
        helmet.box(V3(0, 1.165, 0.12), V3(0.05, 0.05, 0.08), dark)
        glass.blob(V3(0, 1.165, 0.075), V3(0.018, 0.018, 0.012), detail: 2) { _ in Mesh.rgb(0x8899AA) }

        // Harness: back protector, seat and straps
        m.loft([R(c: V3(0, -0.13, -0.34), rx: 0.2, ry: 0.06), R(c: V3(0, -0.17, -0.15), rx: 0.25, ry: 0.1), R(c: V3(0, -0.15, 0.12), rx: 0.28, ry: 0.16),
                R(c: V3(0, -0.02, 0.33), rx: 0.28, ry: 0.19), R(c: V3(0, 0.24, 0.41), rx: 0.265, ry: 0.18), R(c: V3(0, 0.5, 0.43), rx: 0.22, ry: 0.14),
                R(c: V3(0, 0.68, 0.41), rx: 0.13, ry: 0.07)], sides: 72) { i, f in i > 1 && abs(abs(f - 0.25) - 0.085) < 0.011 ? accent * 0.8 : i % 2 == 0 ? ink : mid * 0.75 }
        for s: Float in [-1, 1] {
            m.loft([R(c: V3(0.15 * s, 0.725, 0.31), rx: 0.032, ry: 0.012), R(c: V3(0.16 * s, 0.735, 0.19), rx: 0.032, ry: 0.012), R(c: V3(0.17 * s, 0.655, 0.05), rx: 0.032, ry: 0.012), R(c: V3(0.18 * s, 0.55, -0.005), rx: 0.032, ry: 0.012),
                    R(c: V3(0.19 * s, 0.42, -0.03), rx: 0.032, ry: 0.012), R(c: V3(0.215 * s, 0.12, -0.085), rx: 0.032, ry: 0.012)], sides: 8) { _, _ in dark }
            m.tube(V3(0.262 * s, 0.02, 0.0), V3(0.25 * s, 0.5, -0.05), 0.016, dark)
            // Carabiner: an oval ring, plus the buckles of the shoulder and leg straps
            for k in 0..<12 {
                let a0 = Float(k) / 12 * 2 * .pi, a1 = Float(k + 1) / 12 * 2 * .pi
                metal.tube(V3(0.25 * s, 0.53 + sin(a0) * 0.052, -0.05 + cos(a0) * 0.03), V3(0.25 * s, 0.53 + sin(a1) * 0.052, -0.05 + cos(a1) * 0.03), 0.0085, Mesh.rgb(0xD5DAE2), sides: 6)
            }
            metal.box(V3(0.195 * s, 0.34, -0.058), V3(0.055, 0.04, 0.012), Mesh.rgb(0xB9C0CA))
            metal.box(V3(0.05 * s, 0.4, -0.062), V3(0.03, 0.045, 0.02), Mesh.rgb(0xB9C0CA))
            buildRisers(s)
        }
        m.tube(V3(-0.19, 0.4, -0.046), V3(0.19, 0.4, -0.046), 0.013, dark)

        // Cockpit with a glowing vario
        shell.box(V3(0, 0.2, -0.2), V3(0.3, 0.04, 0.2), dark)
        shell.box(V3(-0.05, 0.24, -0.22), V3(0.12, 0.03, 0.1), Mesh.rgb(0x2B2F38))
        m.box(V3(-0.05, 0.257, -0.22), V3(0.1, 0.006, 0.08), Mesh.rgb(0x9BE8B0))
        shell.blob(V3(0.09, 0.25, -0.22), V3(0.035, 0.035, 0.035), detail: 3) { $0.y > 0.5 ? white : accent }

        let legMat = material(gloss: 0.2, grain: 0.42, relief: 2.6), kneeMat = material(gloss: 0.6)
        var cocoon = Mesh()
        if st.pod {
            // Cocoon: matt black stretch fabric over a stiff footplate. Seams run along it, the cloth creases at the knees.
            let black = Mesh.rgb(0x17181A), panel = Mesh.rgb(0x1F2124), piping = Mesh.rgb(0x35383D)
            func along(_ k: [(z: Float, y: Float, x: Float, h: Float)], _ v: Float) -> (c: V3, rx: Float, ry: Float) {
                let s = v * Float(k.count - 1), i = min(Int(s), k.count - 2), f = s - Float(i), p = k[max(i - 1, 0)], a = k[i], b = k[i + 1], q = k[min(i + 2, k.count - 1)]
                func soft(_ p: Float, _ a: Float, _ b: Float, _ q: Float) -> Float { 0.5 * (2 * a + (b - p) * f + (2 * p - 5 * a + 4 * b - q) * f * f + (3 * a - p - 3 * b + q) * f * f * f) }
                return (V3(0, soft(p.y, a.y, b.y, q.y), soft(p.z, a.z, b.z, q.z)), max(soft(p.x, a.x, b.x, q.x), 0.002), max(soft(p.h, a.h, b.h, q.h), 0.002))
            }
            let body: [(z: Float, y: Float, x: Float, h: Float)] = [(0.06, -0.03, 0.275, 0.20), (-0.18, -0.01, 0.262, 0.205), (-0.45, 0.02, 0.232, 0.185), (-0.72, 0.045, 0.192, 0.16), (-0.98, 0.065, 0.152, 0.138), (-1.20, 0.08, 0.124, 0.124), (-1.31, 0.085, 0.108, 0.116), (-1.345, 0.085, 0.07, 0.08), (-1.352, 0.085, 0.002, 0.002)]
            cocoon.sheet(rows: 110, cols: 64) { v, a in
                let q = along(body, v), d = V3(cos(a), sin(a), 0), z = -q.c.z
                let seam = min(abs(sin(a * 2 + 0.5)), 1), knee = exp(-pow((z - 0.48) / 0.2, 2)), plate = smooth(1.17, 1.22, z)
                let crease = (sin(z * 62 + sin(a * 3) * 1.6 + 3 * wobble(V2(a, z * 4), 61)) * 0.004 * (0.3 + knee) + (wobble(V2(cos(a) * 2 + 5, z * 5 + sin(a) * 2), 63) - 0.5) * 0.014) * (1 - plate)
                let dent = -0.006 * exp(-pow(seam / 0.05, 2)), r = 1 + (crease + dent) / 0.18
                let col = seam < 0.035 ? piping : plate > 0.5 ? panel * 1.15 : abs(sin(a)) > 0.72 ? panel : black
                return (q.c + V3(d.x * q.rx * r, d.y * q.ry * r, 0), col)
            }
            // Zip of the leg cover, down the middle on top
            for k in 0..<26 {
                let v0 = 0.10 + Float(k) * 0.022, a = along(body, v0), b = along(body, v0 + 0.022)
                cocoon.tube(a.c + V3(0, a.ry * 1.01, 0), b.c + V3(0, b.ry * 1.01, 0), 0.0045, piping, sides: 5)
            }
            // Behind the back: an inflated fairing, filled by the airflow. Rounded at the shoulders, it narrows to an upright trailing edge.
            let tail: [(z: Float, y: Float, x: Float, h: Float)] = [(0.30, 0.30, 0.225, 0.30), (0.44, 0.315, 0.232, 0.335), (0.60, 0.325, 0.205, 0.335), (0.78, 0.335, 0.158, 0.305), (0.96, 0.345, 0.106, 0.262), (1.12, 0.355, 0.058, 0.215), (1.24, 0.362, 0.022, 0.172), (1.29, 0.365, 0.004, 0.150)]
            cocoon.sheet(rows: 90, cols: 72) { v, a in
                let q = along(tail, v), d = V3(cos(a), sin(a), 0)
                // Fuller at the sides than an ellipse; four chambers bulge gently between their seams
                let e: Float = 0.82, x = (d.x < 0 ? -1 : 1) * pow(abs(d.x), e), y = (d.y < 0 ? -1 : 1) * pow(abs(d.y), e)
                let cell = abs(sin((y * 0.5 + 0.5) * 4 * .pi)), puff = pow(cell, 0.4), fade = 1 - smooth(0.8, 1, v)
                let wr = (wobble(V2(v * 9, y * 4 + x), 67) - 0.5) * 0.010 * fade
                let col = cell < 0.10 && abs(d.x) > 0.25 ? piping : v < 0.05 ? piping : black * (0.94 + 0.12 * puff)
                return (q.c + V3(x * (q.rx * (0.95 + 0.05 * puff) + wr), y * (q.ry + wr), 0), col)
            }
            // Air intake on each side, and the edge that keeps the tail stiff
            for s: Float in [-1, 1] { cocoon.blob(V3(0.215 * s, 0.40, 0.40), V3(0.022, 0.05, 0.028), detail: 2) { _ in black * 0.35 } }
            cocoon.tube(V3(0, 0.222, 1.288), V3(0, 0.508, 1.288), 0.007, piping, sides: 8)
        }
            for s: Float in [-1, 1] {
                var m = Mesh(), shell = Mesh(), lower = Mesh(), shoe = Mesh(), grip = Mesh()      // thigh, knee pad, shin, boot, sole
                let hip = V3(0.1 * s, -0.02, -0.02), knee = V3(0.14 * s, 0.07, -0.46), foot = V3(0.12 * s, -0.34, -0.66)
                func limb(_ m: inout Mesh, _ a: V3, _ b: V3, _ r0: Float, _ r1: Float) {
                    let ax = normalize(b - a), e1 = normalize(cross(ax, V3(1, 0, 0.2))), e2 = cross(ax, e1)
                    m.sheet(rows: 34, cols: 28) { v, an in
                        let joint: Float = pow(abs(v - 0.5) * 2, 3)
                        let wave: Float = v * 46 + sin(an) * 2.2 + 3 * wobble(V2(cos(an) + 2, v * 5), 31)
                        let folds: Float = sin(wave) * (0.25 + joint)
                        let bulge: Float = 0.10 * (wobble(V2(cos(an) * 1.5 + 4, v * 6 + sin(an)), 37) - 0.5)
                        let q: Float = lerp(r0, r1, v) * (1.03 + 0.045 * folds + bulge)
                        let d: V3 = e1 * cos(an) + e2 * sin(an)
                        return (a + (b - a) * v + d * q, mid * (0.9 + 0.12 * folds))
                    }
                }
                limb(&m, hip - (knee - hip) * 0.12, knee, 0.104, 0.078); limb(&lower, knee, foot, 0.078, 0.056)
                m.blob(knee, V3(0.08, 0.08, 0.08), detail: 3) { _ in mid }
                shell.patch(knee, V3(0.088, 0.088, 0.09), az: -0.9...0.9, el: -0.35...1.0, dark)                   // knee pad
                m.box((hip + knee) / 2 + V3(0.082 * s, 0.01, 0), V3(0.03, 0.09, 0.13), mid * 0.75)                 // thigh pocket
                let boot = Mesh.rgb(0x2B3038)
                shoe.loft([R(c: foot + V3(0, 0.1, 0.02), rx: 0.066, ry: 0.066), R(c: foot + V3(0, 0.07, 0.01), rx: 0.074, ry: 0.076), R(c: foot + V3(0, -0.06, -0.01), rx: 0.07, ry: 0.08)], sides: 16) { i, _ in i == 0 ? dark : boot }
                shoe.blob(foot + V3(0, -0.095, -0.07), V3(0.066, 0.06, 0.145), detail: 3) { $0.z < -0.72 ? boot * 0.55 : boot }
                shoe.loft([R(c: foot + V3(0, -0.125, 0.075), rx: 0.05, ry: 0.024), R(c: foot + V3(0, -0.13, 0.02), rx: 0.064, ry: 0.026), R(c: foot + V3(0, -0.13, -0.13), rx: 0.07, ry: 0.026), R(c: foot + V3(0, -0.12, -0.215), rx: 0.042, ry: 0.022)], sides: 12) { _, _ in sole }
                for k in 0..<4 { let z = -0.075 - Float(k) * 0.022, y = 0.03 - Float(k) * 0.022; shoe.tube(foot + V3(-0.03, y, z), foot + V3(0.03, y - 0.006, z - 0.006), 0.005, accent, sides: 4) }
                // Hip, knee and ankle are joints, so the pilot can stand, walk and sit.
                func joint(_ at: V3, _ parent: V3, _ mesh: [Mesh]) -> SCNNode {
                    let n = SCNNode(); n.simdPosition = at - parent
                    for (k, q) in mesh.enumerated() where !q.p.isEmpty { let c = q.node(k == 1 ? kneeMat : legMat); c.simdPosition = -at; n.addChildNode(c) }
                    return n
                }
                let thigh = joint(hip, V3(), [m, shell]), shin = joint(knee, hip, [lower]), ankle = joint(foot, knee, [shoe])
                thigh.addChildNode(shin); shin.addChildNode(ankle); pilot.addChildNode(thigh)
                legs.append((thigh, shin, ankle))
            }
            var bar = Mesh()
            bar.tube(V3(-0.17, -0.44, -0.74), V3(0.17, -0.44, -0.74), 0.012, accent, sides: 10)                      // speed bar, stowed on foot
            speedBar = bar.node(kneeMat); pilot.addChildNode(speedBar)
            if st.pod { podNode.addChildNode(cocoon.node(material(gloss: -0.04, grain: 0.10, relief: 0.9))); pilot.addChildNode(podNode) }
        if st.reserve {
            m.loft([R(c: V3(0.25, 0.0, 0.12), rx: 0.1, ry: 0.07), R(c: V3(0.33, 0.02, 0.12), rx: 0.11, ry: 0.09), R(c: V3(0.37, 0.02, 0.12), rx: 0.08, ry: 0.06)], sides: 12) { _, _ in Mesh.rgb(0xD8262F) }
            m.tube(V3(0.36, 0.1, 0.06), V3(0.36, 0.1, 0.18), 0.015, white)
        }
        for b in 0..<st.bottles {
            let s: Float = b == 0 ? -1 : 1
            let steel = Mesh.rgb(0xD6DCE6), red = Mesh.rgb(0xE23B3B)
            metal.loft([R(c: V3(0.29 * s, 0.08, 0.43), rx: 0.03, ry: 0.03), R(c: V3(0.29 * s, 0.12, 0.43), rx: 0.075, ry: 0.075), R(c: V3(0.29 * s, 0.3, 0.43), rx: 0.075, ry: 0.075),
                    R(c: V3(0.29 * s, 0.38, 0.43), rx: 0.075, ry: 0.075), R(c: V3(0.29 * s, 0.45, 0.43), rx: 0.03, ry: 0.03)], sides: 20) { i, _ in i == 2 ? red : steel }
            m.loft([R(c: V3(0.29 * s, 0.09, 0.43), rx: 0.025, ry: 0.025), R(c: V3(0.29 * s, 0.0, 0.5), rx: 0.05, ry: 0.05)], sides: 10) { _, _ in dark }
        }
        let puffy = material(gloss: 0.42, grain: 0.3, relief: 0.7)          // thin, slightly shiny nylon
        pilot.addChildNode(down.node(puffy)); head.addChildNode(hood.node(puffy))
        let gear = material(gloss: 0.2, grain: 0.42, relief: 2.6), paint = material(gloss: 0.88), mirror = material(gloss: 1.15, metal: 0.9)
        pilot.addChildNode(m.node(gear))
        for (q, mt) in [(shell, paint), (metal, material(gloss: 0.85, metal: 0.95))] where !q.p.isEmpty { pilot.addChildNode(q.node(mt)) }
        for (q, mt) in [(neck, gear), (helmet, paint), (glass, mirror)] { head.addChildNode(q.node(mt)) }
        pilot.addChildNode(head)
        pilot.simdScale = V3(repeating: 1.25)

        // Arms are posed every frame so the hands really pull the brakes.
        func seg(_ r0: Float, _ r1: Float, _ fore: Bool, _ seed: Float) -> SCNNode {
            var q = Mesh()
            q.quilt(rows: 54, cols: 48, baffles: 5.5, puff: 0.012, seed: seed) { v, a in
                let y = -0.16 + 1.2 * v, d = V3(cos(a), 0, sin(a)), cap = sqrt(max(0.0, 1 - pow(max(0, 0.22 - v) / 0.22, 2)))
                let cuff: Float = fore ? 1 - 0.26 * smooth(0.86, 1, v) : 1, w = lerp(r0, r1, v) * max(cap, 0.05) * cuff
                return (V3(d.x * w, y, d.z * w), d, fore ? (v > 0.80 ? ink : suit) : (v < 0.42 ? ink : suit))
            }
            let n = q.node(puffy)
            pilot.addChildNode(n)
            return n
        }
        for _ in 0..<2 {
            let up = seg(0.098, 0.078, false, 5), fo = seg(0.078, 0.056, true, 9)
            var h = Mesh()
            // Glove closed around the brake handle
            h.blob(V3(0, 0, 0.012), V3(0.046, 0.055, 0.03), detail: 3) { _ in dark }
            for k in 0..<4 {
                let x = -0.034 + Float(k) * 0.0225
                h.tube(V3(x, 0.035, 0.012), V3(x, 0.052, -0.022), 0.0125, dark, sides: 8)
                h.tube(V3(x, 0.052, -0.022), V3(x, 0.018, -0.034), 0.0115, dark * 1.6, sides: 8)
                h.blob(V3(x, 0.052, -0.022), V3(0.0128, 0.0128, 0.0128), detail: 1) { _ in dark }
            }
            h.tube(V3(-0.058, 0.028, -0.012), V3(0.058, 0.028, -0.012), 0.013, ink, sides: 10)
            for x: Float in [-1, 1] {                 // webbing loop of the handle up to its swivel
                h.tube(V3(0.058 * x, 0.028, -0.012), V3(0.05 * x, 0.07, -0.012), 0.0045, ink, sides: 8)
                h.tube(V3(0.05 * x, 0.07, -0.012), V3(0.004 * x, 0.118, -0.012), 0.004, ink, sides: 8)
            }
            h.tube(V3(0, 0.114, -0.012), V3(0, 0.135, -0.012), 0.0045, Mesh.rgb(0xC8CDD4), sides: 8)
            let hand = h.node(gear)
            pilot.addChildNode(hand)
            arms.append((up, fo, hand))
        }
        poseArms(0, 0)
    }

    private func buildRisers(_ s: Float) {
        let set = RiserSet(s)
        let black = Mesh.rgb(0x24262B), sleeve = Mesh.rgb(0x17181C), grey = Mesh.rgb(0x9EA2A8), blue = Mesh.rgb(0x2F74E8), pale = Mesh.rgb(0xDADCDD)
        let fabric = material(gloss: 0.12, grain: 0.35, relief: 1.6), alloy = material(gloss: 0.8, metal: 0.9)
        /// Flat webbing from y0 to y1 of a piece of unit length; its wide side faces sideways, as it hangs from the carabiner.
        func strap(_ w: inout Mesh, _ y0: Float, _ y1: Float, _ col: V3, cuts: Int) {
            let wide: Float = 0.00825, thick: Float = 0.0018
            let c = [V2(-thick, -wide), V2(thick, -wide), V2(thick, wide), V2(-thick, wide)], ns = [V3(0, 0, -1), V3(1, 0, 0), V3(0, 0, 1), V3(-1, 0, 0)]
            for i in 0..<cuts {
                let a = y0 + (y1 - y0) * Float(i) / Float(cuts), b = y0 + (y1 - y0) * Float(i + 1) / Float(cuts)
                for e in 0..<4 {
                    let p = c[e], q = c[(e + 1) % 4], n = ns[e], u: (Float, Float) = e == 1 ? (0, 1) : e == 3 ? (1, 0) : (0, 0)
                    let v = [V3(p.x, a, p.y), V3(q.x, a, q.y), V3(q.x, b, q.y), V3(p.x, b, p.y)], t = [V2(u.0, a), V2(u.1, a), V2(u.1, b), V2(u.0, b)]
                    for tr in [(0, 1, 2), (0, 2, 3)] {
                        let before = w.p.count
                        w.soft(v[tr.0], v[tr.1], v[tr.2], n, n, n, col, col, col)
                        if w.p.count > before { w.uv += w.p[before + 1] == v[tr.1] ? [t[tr.0], t[tr.1], t[tr.2]] : [t[tr.0], t[tr.2], t[tr.1]] }
                    }
                }
            }
        }
        /// Sewn neoprene sleeve: a flat oval tube, slightly wrinkled, with a hem at each end.
        func cover(_ m: inout Mesh, _ y0: Float, _ y1: Float, _ rx: Float, _ rz: Float, _ col: V3, to end: V2? = nil) {
            let e = end ?? V2(rx, rz)
            let n = 14
            m.loft((0...n).map { k in
                let f = Float(k) / Float(n), hem: Float = k <= 1 || k >= n - 1 ? 1.12 : 1
                let wr: Float = hem * (1 + 0.035 * sin(f * 31 + y0 * 50) + 0.02 * sin(f * 57))
                return Mesh.Ring(c: V3(0, lerp(y0, y1, f), 0), rx: lerp(rx, e.x, f) * wr, ry: lerp(rz, e.y, f) * wr)
            }, sides: 14) { _, _ in col }
        }
        func piece(_ w: Mesh, _ c: Mesh, _ hard: Mesh = Mesh()) -> SCNNode {
            let n = SCNNode()
            if !w.p.isEmpty {
                let mt = material(gloss: 0.12)
                mt.shaderModifiers = [.geometry: GliderNode.webbing, .surface: GliderNode.weave]
                mt.setValue(NSNumber(value: Float(0)), forKey: "loose"); mt.setValue(NSNumber(value: Float(set.mats.count) * 1.7 + s), forKey: "phase")
                set.mats.append(mt)
                n.addChildNode(w.node(mt))
            }
            if !c.p.isEmpty { n.addChildNode(c.node(fabric)) }
            if !hard.p.isEmpty { n.addChildNode(hard.node(alloy)) }
            root.addChildNode(n)
            return n
        }
        // Trunk: grey carabiner loop running into a long black sleeve
        var w = Mesh(), c = Mesh(), h = Mesh()
        for k in 0..<10 {
            func p(_ i: Int) -> V3 { let a = Float(i) / 10 * .pi; return V3(0, 0.36 - 0.42 * sin(a), 0.017 * cos(a)) }
            c.tube(p(k), p(k + 1), 0.0062, grey, sides: 8)
        }
        cover(&c, 0.32, 1.04, 0.0085, 0.0125, sleeve)
        set.trunk = piece(w, c)
        // Front branch: webbing, the wide sleeve that hides the speed system, two pulleys and the pale cords between them
        w = Mesh(); c = Mesh()
        strap(&w, 0, 1, black, cuts: 18)
        cover(&c, 0.44, 1.02, 0.0125, 0.021, sleeve, to: V2(0.0085, 0.0135))
        for dz: Float in [-0.013, -0.009] { c.tube(V3(0.0035 * s, 0.0, dz), V3(0.0035 * s, 0.42, dz), 0.0011, pale, sides: 5) }
        for y: Float in [0.0, 0.40] { h.blob(V3(0.003 * s, y, -0.011), V3(0.0045, 0.030, 0.0085), detail: 2) { _ in Mesh.rgb(0xB4BAC2) } }
        h.box(V3(0.005 * s, 0.31, -0.012), V3(0.003, 0.085, 0.009), Mesh.rgb(0xC8CDD4))                               // Brummel hook
        set.front = piece(w, c, h)
        w = Mesh(); c = Mesh()
        strap(&w, 0, 1, black, cuts: 18)
        cover(&c, 0.72, 1.02, 0.0075, 0.0115, sleeve)
        set.rear = piece(w, c)
        // The four ends: sleeves over the line loops, blue grips on the A risers
        for k in 0..<4 {
            w = Mesh(); c = Mesh()
            strap(&w, 0, 1, black, cuts: 12)
            if k < 2 { cover(&c, 0.36, 0.70, 0.0062, 0.0115, blue) }
            if k == 2 { cover(&c, 0.24, 0.70, 0.0060, 0.0105, black) }
            if k == 3 { cover(&c, 0.44, 0.70, 0.0060, 0.0105, black) }
            cover(&c, 0.69, 0.965, 0.0075, 0.0112, sleeve)
            for i in 0..<8 {
                func p(_ i: Int) -> V3 { let a = Float(i) / 8 * .pi; return V3(0, 0.95 + 0.05 * sin(a), 0.006 * cos(a)) }
                c.tube(p(i), p(i + 1), 0.0028, pale, sides: 6)
            }
            set.ends.append(piece(w, c))
        }
        // Cord that shares the speed bar out between A and B, and the ring the brake line runs through
        c = Mesh(); c.tube(V3(0, 0, -0.004), V3(0, 1, -0.004), 0.0011, pale, sides: 5); c.tube(V3(0, 0, 0.004), V3(0, 1, 0.004), 0.0011, pale, sides: 5)
        set.link = piece(Mesh(), c)
        c = Mesh(); h = Mesh()
        c.tube(V3(), V3(0, 0.86, 0), 0.0013, pale, sides: 5)
        for k in 0..<10 {
            func p(_ i: Int) -> V3 { let a = Float(i) / 10 * 2 * .pi; return V3(cos(a) * 0.0085, 1 + sin(a) * 0.16, 0) }
            h.tube(p(k), p(k + 1), 0.0024, Mesh.rgb(0xC8CDD4), sides: 6)
        }
        set.guide = piece(Mesh(), c, h)
        risers.append(set)
    }

    private func stretch(_ n: SCNNode, _ a: V3, _ b: V3) {
        let d = b - a, l = max(length(d), 1e-4)
        n.simdPosition = a
        n.simdOrientation = simd_quatf(from: V3(0, 1, 0), to: d / l)
        n.simdScale = V3(1, l, 1)
    }
    private func poseArms(_ l: Float, _ r: Float) {
        for (i, a) in arms.enumerated() {
            let s: Float = i == 0 ? -1 : 1, b = i == 0 ? l : r
            let sh = V3(0.25 * s, 0.64, 0.2), top = V3(0.40 * s, 0.97, -0.02), low = V3(0.42 * s, 0.36, 0.05)
            let hand = top + (low - top) * b
            // Two-bone reach with the elbow pushed out and back.
            let up: Float = 0.3, fo: Float = 0.29, d = min(distance(sh, hand), up + fo - 0.01), dir = normalize(hand - sh)
            let along = (up * up - fo * fo + d * d) / (2 * d), out = sqrt(max(0, up * up - along * along))
            var side = V3(0.8 * s, -0.5, 0.5)
            side = normalize(side - dir * dot(side, dir))
            let elbow = sh + dir * along + side * out, end = sh + dir * d
            stretch(a.upper, sh, elbow); stretch(a.fore, elbow, end)
            a.hand.simdPosition = end
        }
    }

    // MARK: Effects
    private func buildEffects(_ st: Style) {
        let j = SCNParticleSystem()
        j.birthRate = 0
        j.particleLifeSpan = 0.55; j.particleLifeSpanVariation = 0.25
        j.particleVelocity = 9; j.particleVelocityVariation = 4
        j.emittingDirection = SCNVector3(0, -0.35, 1)
        j.spreadingAngle = 9
        j.particleSize = 0.2; j.particleSizeVariation = 0.1
        j.particleImage = GliderNode.puff
        j.particleColor = st.comp ? hexColor(0xFF9A3C, 0.8) : hexColor(0xE8F6FF, 0.7)
        j.blendMode = st.comp ? .additive : .alpha
        j.isLightingEnabled = false
        let jn = SCNNode()
        jn.simdPosition = V3(0, 0.05, 0.8)
        jn.addParticleSystem(j)
        root.addChildNode(jn)
        jet = j
        for s: Float in [-1, 1] {
            let t = SCNParticleSystem()
            t.birthRate = 0
            t.particleLifeSpan = 0.9
            t.particleVelocity = 0
            t.particleSize = 0.09
            t.particleImage = GliderNode.puff
            t.particleColor = hexColor(0xFFFFFF, 0.35)
            t.blendMode = .alpha
            t.isLightingEnabled = false
            let n = SCNNode()
            n.simdPosition = V3((st.mini ? 4.1 : st.comp ? 6.3 : 5.15) * s, st.mini ? 4.1 : st.comp ? 4.0 : 4.6, 1.3)
            n.addParticleSystem(t)
            wing.addChildNode(n)
            tips.append(t)
        }
    }
    static let puff: NSImage = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in
        NSGradient(starting: .white, ending: NSColor(white: 1, alpha: 0))!.draw(in: NSBezierPath(ovalIn: r), relativeCenterPosition: .zero)
        return true
    }

    // MARK: Animation
    /// Ends of all lines and the state of the cloth, for the line shader.
    private var rig = [SIMD4<Float>](repeating: SIMD4(0, 1, 0, 1), count: 18)
    /// Left and right: folded tips, slack lines.
    private var tuck = V2(), loose = V2(), nerve = V2()
    private lazy var rigTex: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 18, height: 1, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        let t = Look.device.makeTexture(descriptor: d)!
        lineMat.setValue(Look.prop(t), forKey: "rigT")
        return t
    }()
    private func sendRig() { rigTex.replace(region: MTLRegionMake2D(0, 0, 18, 1), mipmapLevel: 0, withBytes: rig, bytesPerRow: 18 * 16) }
    private func poseRisers(_ f: Flight? = nil) {
        let bar = f?.bar ?? 0, limp = f.map { max($0.stall, $0.fold) } ?? 0, loose = f.map { $0.outcome == nil ? clamp((0.45 - $0.gForce) * 2, 0, 1) + 0.8 * limp : 1 } ?? 0
        for r in risers {
            let i = r.side < 0 ? 0 : 1, brake = f.map { r.side < 0 ? $0.brakeL : $0.brakeR } ?? (i == 0 ? 0 : 0.45)
            // Every strap points along the pull of the lines it carries, so harness, riser and line make one straight path.
            let pulls = loads.map { wing.simdConvertPosition(V3($0.x * r.side, $0.y, $0.z), to: root) }
            func along(_ a: V3, _ to: V3, _ l: Float) -> V3 { a + normalize(to - a) * l }
            // Webbing gives a little: the loaded side stretches, the light one rides up
            let carry = f.map { r.side < 0 ? $0.loadL : $0.loadR } ?? 1, drop = V3(0, clamp((1 - carry) * 0.035, -0.05, 0.03), 0)
            let hook = pilot.simdConvertPosition(r.hook, to: root) + drop, split = along(hook, (pulls[0] * 2 + pulls[1] + pulls[2] * 2 + pulls[3]) / 6, 0.115)
            // The bar closes the speed system between the two pulleys: A comes down 17 cm, B 11, C stays.
            let front = along(split, (pulls[0] * 2 + pulls[1]) / 3, 0.29 - 0.17 * bar), rear = along(split, (pulls[2] + pulls[3]) / 2, 0.29)
            var ends = [along(front, pulls[0], 0.255), along(front, pulls[1], 0.255), along(rear, pulls[2], 0.255 - 0.11 * bar), along(rear, pulls[3], 0.255)]
            // Straps with a sewn end sit side by side, not inside each other.
            ends[1] += (ends[1] - front) * 0.0 + V3(0.012 * r.side, 0, 0.004)
            stretch(r.trunk, hook, split); stretch(r.front, split, front); stretch(r.rear, split, rear)
            for (k, n) in r.ends.enumerated() { stretch(n, k < 2 ? front : rear, ends[k]) }
            stretch(r.link, front, rear + (ends[2] - rear) * 0.30)
            for m in r.mats { m.setValue(NSNumber(value: min(loose, 1)), forKey: "loose") }
            // Brake line: hand, ring on the C riser, fork under the trailing edge
            let fork = GliderNode.brakeFork(r.side, brake, fold: f?.fold ?? 0, stall: f?.stall ?? 0) * V3(small, small, small), knot = wing.simdConvertPosition(fork, to: root)
            let hold = rear + (ends[3] - rear) * 0.45, ring = along(hold, knot * 0.5 + hold * 0.5 + V3(0.05 * r.side, 0, 0.35), 0.06)
            stretch(r.guide, hold, ring)
            // On the ground the hands have let go.
            let held = arms.count == 2 && f?.outcome == nil, hand = held ? pilot.simdConvertPosition(arms[i].hand.simdPosition + V3(0, 0.13, -0.012), to: root) : ring
            let all = ends.map { wing.simdConvertPosition($0, from: root) } + [fork, wing.simdConvertPosition(ring, from: root), wing.simdConvertPosition(hand, from: root)]
            for (k, p) in all.enumerated() { rig[i * 7 + k] = SIMD4(p, 1) }
        }
        sendRig()
    }
    /// Legs from seated (0) to standing (1), stepping with the stride when the pilot runs.
    private func poseLegs(_ f: Flight, _ t: Float, _ dt: Float) {
        let soon = f.phase == .air && f.vy < 0 ? 1 - smooth(5, 13, f.agl) : 0, up: Float = f.outcome != nil ? (f.crashed ? 0.35 : 1) : f.phase == .air ? soon * 0.8 : 1
        stand += (up - stand) * (f.phase == .launch ? 1 : min(1, dt * (f.phase == .air ? 2.2 : 9)))
        let move = f.phase == .air || f.outcome != nil ? 0 : clamp(f.run / 5, 0, 1)
        for (i, l) in legs.enumerated() {
            let a = f.stride * 1.9 + Float(i) * .pi, swing = sin(a) * 0.75 * move, lift = max(0, cos(a)) * 1.25 * move
            let idle = (1 - stand) * 0.05 * sin(t * 1.1 + Float(i) * 1.4)
            func turn(_ x: Float) -> simd_quatf { simd_quatf(angle: x, axis: V3(1, 0, 0)) }
            l.thigh.simdOrientation = turn(-1.55 * stand + swing + idle)
            l.shin.simdOrientation = turn(1.12 * stand - lift * 0.9 + idle)
            l.ankle.simdOrientation = turn(0.43 * stand + lift * 0.3)
            l.thigh.isHidden = podNode.parent != nil && stand < 0.12
        }
        podNode.isHidden = stand >= 0.12
        speedBar.isHidden = podNode.parent != nil || stand > 0.3
    }
    /// The wing while the pilot is on foot: from a heap of cloth on the slope behind, up through the arc, to overhead or beyond.
    private func poseOnFoot(_ f: Flight, _ t: Float, _ dt: Float, up: Float) {
        let back = f.world.height(f.pos.x - f.forward.x * 9, f.pos.z - f.forward.z * 9), rest = 1.62 - atan((back - f.pos.y + 1.2) / 9)
        let front = 1.62 + atan((f.world.height(f.pos.x + f.forward.x * 9, f.pos.z + f.forward.z * 9) - f.pos.y + 1.2) / 9) * -1
        // Filling cloth: flat on the ground, then the cells open one after the other.
        let open = smooth(0.05, 0.6, up) * (1 - smooth(1.25, 1.65, up))
        root.simdOrientation = simd_quatf(angle: -f.heading, axis: V3(0, 1, 0))
        let angle = up < 1 ? (1 - up) * rest : -(up - 1) / 0.7 * front
        wing.simdOrientation = simd_quatf(angle: -f.wingSide * 0.75 * smooth(0.3, 0.8, up), axis: V3(0, 0, 1)) * simd_quatf(angle: angle, axis: V3(1, 0, 0))
        wing.simdScale = V3(lerp(0.80, 1, open), lerp(0.97, 1, open), lerp(0.16, 1, open))
        let limp = 1 - open
        for m in cloth { set(m, f.brakeL, f.brakeR, flap: 0.05 + 0.10 * limp, slack: limp, fold: 0, stall: 0.22 * limp) }
        let lean: Float = f.outcome != nil ? 0.05 : clamp(-0.06 - f.run * 0.045 - (1 - up) * 0.12 * min(f.run, 1), -0.45, 0)
        pilot.simdOrientation = simd_quatf(angle: lean + 0.03 * sin(f.stride * 3.8) * min(f.run / 4, 1), axis: V3(1, 0, 0)) * simd_quatf(angle: -0.10 * f.weight, axis: V3(0, 0, 1))
        pilot.simdPosition = V3(0, 0.05 * abs(sin(f.stride * 1.9)) * min(f.run / 4, 1), 0)
        poseArms(f.brakeL, f.brakeR)
    }
    func pose(_ f: Flight, t: Float, dt: Float, downFor: Float) {
        defer { poseRisers(f) }
        root.simdPosition = f.pos
        pilot.simdPosition = V3()
        nerve = f.phase == .air && f.spiral < 0.3 ? V2(f.canopy.nerveL, f.canopy.nerveR) : V2()
        tuck = V2(f.tuckL, f.tuckR); loose = f.phase == .air ? V2(f.slackL, f.slackR) : V2()
        poseLegs(f, t, dt)
        let yaw = simd_quatf(angle: -f.heading, axis: V3(0, 1, 0))
        let live = f.outcome == nil
        jet?.birthRate = live && f.boosting > 0 ? 260 : 0
        for p in tips { p.birthRate = live && (f.speed > 15.5 || f.spiral > 0.5) ? 130 : 0 }
        if live && f.phase != .air || (!live && f.phase == .land && !f.crashed) {
            // After the flight the wing keeps settling where it was heading.
            let k = live ? 0 : smooth(0, 1.2, downFor)
            poseOnFoot(f, t, dt, up: lerp(f.wingUp, f.wingUp < 0.9 ? 0 : 1.7, k))
            return
        }
        if !live {
            // The wing deflates and drops in front of the pilot.
            let k = smooth(0.2, 1.6, downFor)
            root.simdOrientation = yaw
            wing.simdOrientation = simd_quatf(angle: -1.45 * k, axis: V3(1, 0, 0))
            wing.simdScale = V3(1 - 0.15 * k, 1, 1 - 0.6 * k)
            pilot.simdOrientation = simd_quatf(angle: f.crashed ? -1.2 * k : 0, axis: V3(1, 0, 0))
            for m in cloth { set(m, flap: 0.35 * (1 - k)) }
            return
        }
        // In a deep stall the cloth is only half full: it sags and flutters
        let limp = max(f.stall, f.fold, 0.30 * f.mush)
        let e = f.spiral, slack = clamp((0.45 - f.gForce) * 2, 0, 1) + 0.6 * limp
        for m in cloth { set(m, f.brakeL, f.brakeR, flap: limp * 0.12, bar: f.bar, lean: f.weight * (1 - 0.5 * e), load: clamp(f.gForce - 1, -0.5, 4), slack: slack, wind: min(pow(f.speed / 10.8, 2), 5) / max(f.gForce, 0.9), fold: f.fold, stall: max(f.stall, 0.22 * f.mush)) }
        poseArms(f.brakeL, f.brakeR)

        // Nose first, then bank: engaged, the leading edge looks straight at the planet.
        root.simdOrientation = yaw * simd_quatf(angle: -f.slip, axis: V3(0, 1, 0)) * simd_quatf(angle: -f.dive * 1.35, axis: V3(1, 0, 0)) * simd_quatf(angle: -f.bank, axis: V3(0, 0, 1))
        // The wing surges ahead of the pilot or falls behind.
        let pitch = -f.pitch + 0.012 * sin(t * 1.3)
        wing.simdOrientation = simd_quatf(angle: clamp(pitch, -1.1, 1.1) + limp * 0.05 * sin(t * 11), axis: V3(1, 0, 0))
        wing.simdScale = V3(1, 1, 1)
        // The body hangs from the lines, so it tilts with them, and shifts its weight into the turn.
        pilot.simdOrientation = simd_quatf(angle: clamp(pitch, -0.9, 0.9) * 0.8 + limp * 0.06 * sin(t * 6), axis: V3(1, 0, 0))
            * simd_quatf(angle: -0.14 * f.weight * (1 - e) - f.sway, axis: V3(0, 0, 1))
    }
    /// For the other pilots in the sky.
    func circle(_ c: V3, _ r: Float, _ a: Float) {
        poseArms(0, 0.45)
        poseRisers()
        for m in cloth { set(m, 0, 0.45, lean: 0.8) }
        root.simdPosition = c + V3(cos(a) * r, 0, sin(a) * r)
        root.simdOrientation = simd_quatf(angle: .pi - a, axis: V3(0, 1, 0)) * simd_quatf(angle: -0.42, axis: V3(0, 0, 1))
    }
}
