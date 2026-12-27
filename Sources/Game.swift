import SceneKit
import SpriteKit

final class Game: NSObject, SCNSceneRendererDelegate {
    enum State { case title, flying, paused, down, hangar, atlas, loading }

    let scene = SCNScene(), hud: HUD, camera = SCNNode()
    private let audio: Audio?
    private(set) var state = State.title
    private(set) var world: World
    private(set) var flight: Flight
    private(set) var scenery: Scenery
    private var glider: GliderNode
    let progress: Progress
    private let sun = SCNNode(), ambient = SCNNode(), sky = SCNNode(), skyMat = material(unlit: true)
    private var bot = Bot()
    var demo = false                       // screenshot mode: the bot plays
    private var firstPerson = false
    /// Head turned by dragging the mouse: right and up, in radians. Springs back when released.
    private var lookTo = V2(), look = V2(), looking = false
    func dragLook(_ dx: CGFloat, _ dy: CGFloat) {
        lock.lock(); defer { lock.unlock() }
        looking = true
        lookTo = V2(clamp(lookTo.x + Float(dx) * 0.006, -2.4, 2.4), clamp(lookTo.y + Float(dy) * 0.006, -1.0, 1.4))
    }
    func endLook() { lock.lock(); looking = false; lock.unlock() }
    private var shadeReady = false
    private var skyBaked: Float = -1
    /// Called once when frames keep arriving late, so the window can lower its resolution.
    var tooSlow: (() -> Void)?
    private var slow = 0, frames = 0, lastFrame: TimeInterval = 0
    private func watchSpeed(_ t: TimeInterval) {
        let dt = t - lastFrame
        lastFrame = t
        guard state == .flying, dt < 0.25 else { slow = 0; frames = 0; return }     // ignore pauses and hidden windows
        frames += 1
        if dt > 0.021 { slow += 1 }
        if frames == 180 {
            if slow > 60, let f = tooSlow { DispatchQueue.main.async(execute: f) }
            slow = 0; frames = 0
        }
    }
    var testInput: Input?                  // screenshots only
    private var t: Float = 0, downAt: Float = 0, last: TimeInterval?
    private var camPos = V3(), camLook = V3(), shake: Float = 0, camReady = false

    private let lock = NSLock()
    private var held = Set<UInt16>(), taps: [String] = [], clicks: [CGPoint] = []

    init(size: CGSize, seed: UInt64, audio: Audio?, progress: Progress, map: String? = nil) {
        self.audio = audio
        self.progress = progress
        glider = GliderNode(.init(progress.perks))
        hud = HUD(size: size)
        world = World(seed: seed, map: map)
        flight = Flight(world, progress.perks)
        scenery = Scenery(world)
        super.init()

        let cam = SCNCamera()
        cam.zNear = 0.4
        cam.fieldOfView = 62
        cam.categoryBitMask = ~shadowCategory
        cam.wantsHDR = true
        cam.wantsExposureAdaptation = false
        cam.exposureOffset = 0
        cam.bloomIntensity = 0.45
        cam.bloomThreshold = 1.0
        cam.bloomBlurRadius = 14
        cam.saturation = 1.08
        cam.contrast = 0.12
        cam.vignettingIntensity = 0.35
        cam.vignettingPower = 0.6
        camera.camera = cam
        scene.rootNode.addChildNode(camera)

        let l = SCNLight()
        l.type = .directional
        l.castsShadow = true
        l.shadowMapSize = CGSize(width: 2048, height: 2048)
        l.shadowCascadeCount = 3
        l.maximumShadowDistance = 1300
        l.shadowSampleCount = 4
        l.shadowBias = 4
        l.shadowColor = NSColor(white: 0, alpha: 0.82)
        sun.light = l
        scene.rootNode.addChildNode(sun)
        ambient.light = SCNLight()
        ambient.light!.type = .ambient
        scene.rootNode.addChildNode(ambient)

        // Sky: a small dome that follows the camera and is drawn first.
        let dome = SCNSphere(radius: 60)
        dome.segmentCount = 48
        skyMat.writesToDepthBuffer = false
        skyMat.readsFromDepthBuffer = false
        skyMat.shaderModifiers = [.fragment: Look.sky]
        skyMat.setValue(Look.prop(Look.noise), forKey: "noiseT")
        Look.follow(skyMat)
        dome.materials = [skyMat]
        sky.geometry = dome
        sky.castsShadow = false
        sky.renderingOrder = -100
        scene.rootNode.addChildNode(sky)
        air()

        scene.rootNode.addChildNode(glider.root)
        scene.rootNode.addChildNode(scenery.root)
        hud.setWorld(world, scenery.map)
        showTitle()
        audio?.start()
    }

    // MARK: Input (main thread)
    func key(_ code: UInt16, _ chars: String, down: Bool) {
        lock.lock(); defer { lock.unlock() }
        if down {
            held.insert(code)
            let named: [UInt16: String] = [53: "esc", 49: "go", 36: "go", 123: "left", 0: "left", 124: "right", 2: "right", 125: "down", 1: "down", 126: "up", 13: "up"]
            taps.append(named[code] ?? chars.lowercased())
        } else { held.remove(code) }
    }
    func click(_ p: CGPoint) { lock.lock(); clicks.append(p); lock.unlock() }
    func focusLost() {
        lock.lock(); held.removeAll(); if state == .flying { taps.append("esc") }; lock.unlock()
    }

    private func readInput() -> (Input, [String]) {
        lock.lock(); defer { lock.unlock() }
        func on(_ c: UInt16...) -> Float { c.contains(where: held.contains) ? 1 : 0 }
        // Physical key codes, so WASD positions also work as ZQSD on AZERTY.
        let i = Input(turn: on(124, 2) - on(123, 0), brake: on(125, 1, 49), bar: on(126, 13), front: on(3) > 0)
        let tp = taps
        taps = []
        return (i, tp)
    }

    // MARK: State changes
    var saves = true
    private func bestKey(_ id: String?) -> String { id.map { "best.\($0)" } ?? "best" }
    private var bestKey: String { bestKey(world.real?.id) }
    private var best: Int { UserDefaults.standard.integer(forKey: bestKey) }

    /// Air and view distance: 20 km in the real Alps, a hazier small valley otherwise.
    private func air() {
        let big = world.real != nil
        camera.camera!.zFar = big ? 34000 : 8000
        scene.fogStartDistance = big ? 6000 : 500
        scene.fogEndDistance = big ? 30000 : 4600
        scene.fogDensityExponent = big ? 2.2 : 1.4
    }

    // MARK: Maps
    func openAtlas() {
        backToFlight = state == .paused
        state = .atlas
        hud.hidePanel()
        hud.atlas.entries = Atlas.list { UserDefaults.standard.integer(forKey: bestKey($0)) }
        hud.atlas.select(hud.atlas.entries.firstIndex { $0.id == world.real?.id } ?? 0)
        hud.atlas.refresh(current: world.real?.id)
        hud.atlas.isHidden = false
    }
    private var ready: (World, Scenery)?
    /// Builds a place in the background and swaps it in when it is complete.
    func travel(to id: String?) {
        guard state != .loading else { return }
        state = .loading
        hud.atlas.isHidden = true
        hud.showPanel("On the way", id.flatMap { i in hud.atlas.entries.first { $0.id == i }?.name } ?? "Somewhere new", [.text("Unfolding the map...", 0xFFFFFF)], "")
        if saves { UserDefaults.standard.set(id, forKey: "map") }
        let seed = UInt64.random(in: 1...999_999)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let w = World(seed: seed, map: id), s = Scenery(w)
            lock.lock(); ready = (w, s); lock.unlock()
        }
    }
    private func arrive() {
        lock.lock(); let r = ready; ready = nil; lock.unlock()
        guard let (w, s) = r else { return }
        world = w
        flight = Flight(world, progress.perks)
        bot = Bot()
        scenery.root.removeFromParentNode()
        scenery = s
        scene.rootNode.addChildNode(s.root)
        hud.setWorld(world, scenery.map)
        air()
        shadeReady = false; skyBaked = -1; camReady = false; seen = [:]; menu = 0
        showTitle()
    }

    // MARK: Things pinned to the view
    private var seen: [Int: Bool] = [:], turnOf = 0, sunOut: Float = 0
    var showNames = true
    private func onScreen(_ p: V3, _ inv: simd_float4x4) -> V2? {
        let v = inv * SIMD4(p, 1)
        guard v.z < -1 else { return nil }
        let k = tan(Float(camera.camera!.fieldOfView) * .pi / 360) * -v.z, w = Float(hud.size.width / max(hud.size.height, 1))
        return V2(0.5 + 0.5 * v.x / (k * w), 0.5 + 0.5 * v.y / k)
    }
    /// Is there terrain between the camera and a point?
    private func hidden(_ to: V3, steps: Int = 60) -> Bool {
        let a = camera.simdPosition, d = to - a
        return (1..<steps).contains { let u = Float($0) / Float(steps); let q = a + d * (u * u); return q.y < (max(abs(q.x), abs(q.z)) < world.half ? world.height(q.x, q.z) : world.raw(V2(q.x, q.z))) - 4 }
    }
    private func pinned() {
        let inv = camera.simdWorldTransform.inverse, cp = camera.simdPosition
        var list: [(name: String, at: V2, alpha: Float)] = []
        if showNames, state == .flying || state == .title, let m = world.real {
            let ps = m.info.peaks
            for (i, p) in ps.enumerated() {
                let g = max(abs(p.pos.x), abs(p.pos.y)) < world.half ? world.height(p.pos.x, p.pos.y) : world.raw(p.pos), top = V3(p.pos.x, max(g, p.alt > 0 ? p.alt - world.seaLevel : g) + 12, p.pos.y)
                let d = distance(top, cp)
                if d < 500 { continue }
                // A few sight lines a frame are plenty
                if i % 12 == turnOf % 12 || seen[i] == nil { seen[i] = !hidden(top) }
                guard seen[i]!, let s = onScreen(top, inv), s.x > 0.04, s.x < 0.96, s.y > 0.3, s.y < 0.92 else { continue }
                list.append((p.alt > 0 ? "\(p.name)  \(Int(p.alt)) m" : p.name, s, clamp(1.1 - d / 30000, 0.65, 0.95)))
                if list.count == 9 { break }
            }
            turnOf += 1
        }
        hud.label(list)
        let far = cp + Look.sunDir * 9000, s = onScreen(far, inv), open: Float = hidden(cp + Look.sunDir * 6000, steps: 40) ? 0 : 1
        let off = s.map { length(($0 - 0.5) * V2(1.5, 1)) } ?? 9
        hud.glare(at: s, open * (1 - smooth(0.35, 1.0, off)) * (state == .hangar || state == .atlas ? 0 : 0.75))
    }

    private func showTitle() {
        state = .title
        hud.showPanel("PARAPSLOP", world.real.map { "\($0.info.name), \($0.info.place)" } ?? world.name, [
            .button("Fly", best > 0 ? "Best score \(best)" : "No flight here yet", menu == 0),
            .button("Maps", "Chamonix, Annecy, La Roche...", menu == 1),
            .button("Skill tree", "\(progress.feathers) feathers to spend", menu == 2),
            .text("", 0),
            .pair("Steer (hold to circle)", "◀  ▶"),
            .pair("Speed bar", "▲"),
            .pair("Both brakes, flare, stall if held", "▼"),
            .pair("360s, face planète: hold turn + brake", "◀ + ▼"),
            .pair("Front collapse / Boost", "F / E"),
            .pair("First person / Mute / Pause", "C / M / P"),
            .pair(world.real == nil ? "New valley" : "New gaps and wind / Peak names", world.real == nil ? "N" : "N / L"),
        ], "Arrows and SPACE, or click")
    }
    private var menu = 0, backToFlight = false
    private func pickMenu() { [launch, openAtlas, openHangar][menu]() }

    func launch() { launch(onFoot: true) }
    func launch(onFoot: Bool) {
        flight = Flight(world, progress.perks, onFoot: onFoot)
        bot = Bot()
        scenery.resetGaps()
        state = .flying
        camReady = false
        hud.hidePanel()
        if !onFoot { hud.toast("Fly!", "White spirals are thermals: circle inside to climb", now: t, for: 5) }
        audio?.chime()
    }

    func openHangar() {
        if state == .down { resetDemo() }
        state = .hangar
        camReady = false
        hud.hidePanel()
        hud.hangar.refresh(progress)
        hud.hangar.isHidden = false
    }
    private func buy() {
        let s = skills[hud.hangar.selected]
        if progress.buy(s) {
            audio?.fanfare()
            // Refit: new wing, harness and bottles appear straight away.
            glider.root.removeFromParentNode()
            glider = GliderNode(.init(progress.perks))
            scene.rootNode.addChildNode(glider.root)
            resetDemo()
        } else if progress.status(s) != .owned { audio?.stall() }
        hud.hangar.refresh(progress)
    }
    /// Flies at the chosen place: straight away if it is already loaded.
    private func leaveAtlas() {
        hud.atlas.isHidden = true
        if backToFlight { state = .paused; hud.showPanel("Paused", world.name, [], "SPACE to resume    R restart    V maps") } else { resetDemo(); showTitle() }
    }
    private func choose() {
        guard hud.atlas.entries.indices.contains(hud.atlas.selected) else { return }
        let id = hud.atlas.entries[hud.atlas.selected].id
        if id != nil, id == world.real?.id { hud.atlas.isHidden = true; resetDemo(); launch() } else { travel(to: id) }
    }
    private func resetDemo() {
        flight = Flight(world, progress.perks); bot = Bot(); camReady = false
        scenery.resetGaps()
    }

    private func newWorld() { travel(to: world.real?.id) }

    private func handle(_ k: String) {
        switch (k, state) {
        case ("m", _): audio?.muted.toggle()
        case ("c", .flying): firstPerson.toggle(); camReady = false
            if firstPerson { hud.toast("First person", "Drag the mouse to look around", now: t, for: 2) }
        case ("p", .flying), ("esc", .flying):
            state = .paused
            hud.showPanel("Paused", world.name, [], "SPACE to resume    R restart    V maps")
        case ("go", .paused), ("p", .paused), ("esc", .paused): state = .flying; hud.hidePanel()
        case ("go", .title): pickMenu()
        case ("up", .title): menu = max(menu - 1, 0); showTitle()
        case ("down", .title): menu = min(menu + 1, 2); showTitle()
        case ("go", .down) where t - downAt > 2.2: launch()
        case ("r", .flying), ("r", .paused), ("r", .down): launch()
        case ("t", .title), ("t", .down): if state == .title || t - downAt > 2.2 { openHangar() }
        case ("t", .hangar), ("esc", .hangar): hud.hangar.isHidden = true; showTitle()
        case ("left", .hangar): hud.hangar.move(-1, 0); hud.hangar.refresh(progress)
        case ("right", .hangar): hud.hangar.move(1, 0); hud.hangar.refresh(progress)
        case ("up", .hangar): hud.hangar.move(0, -1); hud.hangar.refresh(progress)
        case ("down", .hangar): hud.hangar.move(0, 1); hud.hangar.refresh(progress)
        case ("go", .hangar): buy()
        case ("v", .title), ("v", .paused), ("v", .hangar): hud.hangar.isHidden = true; openAtlas()
        case ("v", .down) where t - downAt > 2.2: openAtlas()
        case ("v", .atlas), ("esc", .atlas): leaveAtlas()
        case ("left", .atlas): hud.atlas.move(-1, 0); hud.atlas.refresh(current: world.real?.id)
        case ("right", .atlas): hud.atlas.move(1, 0); hud.atlas.refresh(current: world.real?.id)
        case ("up", .atlas): hud.atlas.move(0, -1); hud.atlas.refresh(current: world.real?.id)
        case ("down", .atlas): hud.atlas.move(0, 1); hud.atlas.refresh(current: world.real?.id)
        case ("go", .atlas): choose()
        case ("l", _): showNames.toggle()
        case ("e", .flying): flight.boost().forEach(react)
        case ("n", .title), ("n", .paused), ("n", .down): newWorld()
        default: break
        }
    }

    private func results() {
        let f = flight, record = f.total > best
        let earned = f.total / 10
        progress.earn(earned)
        if record, !demo, saves { UserDefaults.standard.set(f.total, forKey: bestKey) }
        let (title, line, color): (String, String, Int) = {
            switch f.outcome! {
            case .perfect: return f.lzDistance < 5 ? ("BULLSEYE!", "Straight onto the dot", 0x7CF29A) : ("Soft landing", "The marmots applaud", 0x7CF29A)
            case .rough: return ("Bumpy landing", "Brake just before you touch down for full points", 0xFFD166)
            case .crash: return ("Ouch!", "Too hard: slow down, level out, then flare", 0xFF7A6B)
            case .splash: return ("Splash!", "Wings do not float", 0x7CC7FF)
            case .rock: return ("Into the rock", "Keep more distance from the slope", 0xFF7A6B)
            case .roof: return ("Rooftop landing", "The locals would rather you used the field", 0xFF7A6B)
            case .tree: return ("Tree landing", "Someone is fetching a ladder", 0xFF7A6B)
            }
        }()
        var rows: [HUD.Row] = [
            .pair("Gaps  \(f.passed)/\(f.gaps.count)", "\(f.gapPts)"),
            .pair("Low passes", "\(f.lowPts)"),
            .pair("Take-off / landing style", "\(f.launchPts) / \(f.stylePts)"),
            .pair(f.crashed ? "Landing" : "Landing, \(Int(f.lzDistance)) m from target", "\(f.landingPts)"),
        ]
        if f.acroPts > 0 { rows.append(.pair("Acro", "\(f.acroPts)")) }
        if f.sweepPts > 0 { rows.append(.pair("Every gap flown", "\(f.sweepPts)")) }
        if f.crashed { rows.append(.pair("Crash penalty", "-\(f.subtotal - f.total)")) }
        rows.append(.pair("Highest point / total climb", "\(Int(f.maxAlt)) m / \(Int(f.climbed)) m"))
        rows.append(.pair(record ? "TOTAL, new best!" : "TOTAL  (best \(best))", "\(f.total)"))
        rows.append(.pair("Feathers earned  (you have \(progress.feathers))", "+\(earned)"))
        let canBuy = skills.contains { progress.status($0) == .buyable }
        hud.showPanel(title, line, rows, canBuy ? "T to spend feathers    SPACE to fly again    V maps" : "SPACE to fly again    V maps    T skill tree", color: color)
        if record { audio?.fanfare() }
    }

    // MARK: Loop
    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let dt = Float(min(time - (last ?? time), 0.05))
        last = time
        watchSpeed(time)
        update(dt)
    }

    func update(_ dt: Float) {
        var (input, tp) = readInput()
        tp.forEach(handle)
        lock.lock(); let cl = clicks; clicks = []; lock.unlock()
        if state == .loading { arrive() }
        for c in cl where state == .title {
            if let i = hud.button(at: c) { menu = i; pickMenu(); break }
        }
        for c in cl where state == .atlas {
            guard let i = hud.atlas.hit(hud.atlas.convert(c, from: hud)) else { continue }
            if i == hud.atlas.selected { choose(); break } else { hud.atlas.select(i); hud.atlas.refresh(current: world.real?.id) }
        }
        for c in cl where state == .hangar {
            guard let i = hud.hangar.hit(hud.hangar.convert(c, from: hud)) else { continue }
            if i == hud.hangar.selected { buy() } else { hud.hangar.select(i); hud.hangar.refresh(progress) }
        }
        if state != .paused { t += dt }
        if state == .title || state == .hangar || state == .atlas || state == .loading || demo { input = bot.input(flight) }
        if let i = testInput { input = i }
        if state != .paused {
            let n = max(1, Int(ceil(dt * 120)))
            for _ in 0..<n { flight.step(dt / Float(n), input).forEach(react) }
        }
        if state == .title || state == .hangar || state == .atlas || state == .loading, flight.outcome != nil { resetDemo() }
        if state == .down, downAt > 0, t - downAt > 2, t - dt - downAt <= 2 { results() }

        scenery.update(t, thermal: flight.thermalPower, eye: camera.simdPosition)
        glider.pose(flight, t: t, dt: dt, downFor: t - downAt)
        moveCamera(dt)
        guide()
        light()
        pinned()
        audio?.active = state == .flying
        audio?.climb = flight.vy
        audio?.wind = clamp((flight.speed - 4) / 22, 0.05, 1)
        hud.update(flight, now: t, showFlight: state == .flying || state == .paused)
    }

    private func react(_ e: Event) {
        let live = state == .flying || state == .down || state == .paused
        switch e {
        case .gap(let i, let pts, let combo):
            scenery.gapDone(i)
            guard live else { return }
            let g = flight.gaps[i], name = g.kind == .trees ? "Between the trees" : "Through the gate"
            hud.toast("+\(pts)", (g.gold ? "Golden gap" : name) + (combo > 1 ? "   combo x\(combo)" : ""), g.gold ? 0xFFC21A : 0xFFFFFF, now: t, for: 1.8)
            audio?.pop(combo)
        case .lowPass(let p) where live:
            hud.toast("+\(p)", "Low pass", 0xFFE27A, now: t, for: 1.6); audio?.chime()
        case .facePlanet where live: hud.toast("FACE PLANÈTE!", "Let go to swoop out, and mind your height", 0xFF9A5A, now: t, for: 1.8)
        case .spin(let n) where live: if n > 1 { hud.toast("360  x\(n)", "", 0xD9A8FF, now: t, for: 1.2) }; audio?.pop(min(n, 5))
        case .acro(let p, let n) where live:
            hud.toast("+\(p)", n == 1 ? "One clean 360" : "\(n) x 360", 0xD9A8FF, now: t, for: 1.6); audio?.chime()
        case .boost where live: shake = 0.25; audio?.boost()
        case .refill where live: hud.toast("Bottle refilled", "Press E to boost", 0x8FE3FF, now: t, for: 1.6); audio?.chime()
        case .reserve where live: hud.toast("RESERVE!", "It saved you, this once", 0xFFD166, now: t, for: 3)
        case .wingover(let p) where live: hud.toast("WINGOVER!", "+\(p)", 0xD9A8FF, now: t, for: 1.4); audio?.pop(2)
        case .stall where live:
            hud.toast("STALL!", "Hands up to fly again, then brake to catch the surge", 0xFF7A6B, now: t, for: 3); audio?.stall()
        case .frontal where live:
            hud.toast("FRONT COLLAPSE!", "It reopens by itself, a little brake helps", 0xFF7A6B, now: t, for: 2.4); shake = 0.35; audio?.collapse()
        case .pylon(let i):
            scenery.topple(i, t)
            if live { hud.toast("Pylon down!", "That gate is lost", 0xFF7A6B, now: t, for: 1.8); shake = 0.3; audio?.collapse() }
        case .aborted(let why) where live:
            hud.toast(["It shot over you!", "It fell to the side", "It dropped back"][why], ["Brake as the wing comes overhead", "Step towards the side it leans to", "Keep running once it is up"][why], 0xFFB067, now: t, for: 2.6); audio?.collapse()
        case .liftoff(let p, let clean) where live:
            hud.toast(clean ? "Perfect take-off! +\(p)" : "Airborne! +\(p)", "White spirals are thermals: circle inside to climb", clean ? 0x7CF29A : 0xFFFFFF, now: t, for: 4); audio?.chime()
        case .touch(let soft) where live: shake = soft ? 0.08 : 0.4; if !soft { audio?.thud() }
        case .tumble where live: hud.toast("Oof, on your knees", "Run it out or brake", 0xFFB067, now: t, for: 1.8); shake = 0.6; audio?.thud()
        case .style(let what, let p) where live: hud.toast("+\(p)", what, 0x8FE3FF, now: t, for: 1.5); audio?.pop(3)
        case .allGaps where live:
            hud.toast("Clean sweep! +1500", "Now go stick the landing", 0x7CF29A, now: t, for: 4); audio?.fanfare()
        case .dusk where live:
            hud.toast("The sun is setting", "Thermals are fading, head for the target", 0xFFB067, now: t, for: 4)
        case .down(let o) where live:
            state = .down
            downAt = t
            shake = o == .perfect || o == .rough ? 0 : 1.2
            switch o {
            case .perfect: audio?.fanfare()
            case .rough: audio?.chime()
            case .splash: audio?.splash()
            default: audio?.thud()
            }
        default: break
        }
    }

    /// Puts a marker with the distance over the next gap.
    private func guide() {
        guard state == .flying, let i = flight.nextGap else { return hud.point(at: nil, 0, gold: false) }
        let g = flight.gaps[i], v = camera.simdWorldTransform.inverse * SIMD4(V3(g.pos.x, g.hi + (9), g.pos.z), 1)
        guard v.z < -1 else { return hud.point(at: nil, 0, gold: false) }
        let k = tan(Float(camera.camera!.fieldOfView) * .pi / 360) * -v.z, w = Float(hud.size.width / max(hud.size.height, 1))
        hud.point(at: V2(0.5 + 0.5 * v.x / (k * w), 0.5 + 0.5 * v.y / k), distance(g.pos, flight.pos), gold: g.gold)
    }

    /// Through the pilot's eyes. The body swings with the wing; the head stays a little more level and looks into the turn.
    private func seatedView(_ dt: Float) {
        let f = flight
        lock.lock()
        if !looking { lookTo *= exp(-dt * 3) }
        let want = lookTo
        lock.unlock()
        look += (want + V2(0.32 * f.weight, 0) - look) * (camReady ? min(1, dt * 7) : 1)
        camReady = true
        func turn(_ a: Float, _ x: Float, _ y: Float, _ z: Float) -> simd_quatf { simd_quatf(angle: a, axis: V3(x, y, z)) }
        let body = turn(-f.heading, 0, 1, 0) * turn(-f.dive * 1.1 - 0.2 - f.pitch * 0.5, 1, 0, 0) * turn(-f.bank * 0.85, 0, 0, 1)
        var p = glider.pilot.simdConvertPosition(GliderNode.eye - V3(0, 0, 0.42 * smooth(0.1, 0.65, -look.y)), to: nil)      // lean out to look down
        p.y = max(p.y, world.ground(p) + 0.8)
        shake *= exp(-dt * 2.5)
        p += V3(sin(t * 47), sin(t * 53), sin(t * 41)) * shake * 0.3
        camera.simdPosition = p
        camera.simdOrientation = body * turn(-look.x, 0, 1, 0) * turn(look.y, 1, 0, 0)
        let fov = 74 + CGFloat(clamp(f.speed - 11, 0, 16)) * 0.6
        camera.camera!.fieldOfView += (fov - camera.camera!.fieldOfView) * CGFloat(min(1, dt * 4))
        sky.simdPosition = p
    }

    private func moveCamera(_ dt: Float) {
        // Hands and risers are closer than the chase camera ever gets to anything.
        let seated = firstPerson && state == .flying
        glider.head.isHidden = seated
        camera.camera!.zNear = seated ? 0.08 : 0.4
        let f = flight, up = V3(0, 1, 0)
        var pos: V3, look: V3, roll: Float = 0, k: Float = 5
        if state == .hangar {
            // Showroom: a slow orbit close to the pilot, with the glider right of the panel.
            let a = t * 0.35, r: Float = 23, c = f.pos + V3(0, 3.6, 0)
            pos = c + V3(cos(a) * r, 1.5, sin(a) * r)
            look = c + V3(sin(a), 0, -cos(a)) * (-13.5); k = 4
        } else if state == .title || state == .down || state == .atlas || state == .loading {
            let a = t * 0.16 + 1, r: Float = state == .down ? 20 : 25
            let c = f.pos + V3(0, state == .down ? 2 : 3.5, 0)
            pos = c + V3(cos(a) * r, 5, sin(a) * r); look = c + V3(sin(a), 0, -cos(a)) * (-7); k = 2.5
        } else if firstPerson {
            seatedView(dt)
            return
        } else {
            if f.phase != .air {
                // On foot: from the side, so the wing coming up behind is in the picture
                let a: Float = f.phase == .launch ? 0.62 : 0.35, d = V3(sin(f.heading + a), 0, -cos(f.heading + a)), up = smooth(0.2, 1, f.wingUp)
                pos = f.pos - d * lerp(17, 15, up) + V3(0, lerp(4.5, 5.5, up), 0)
                look = f.pos + f.forward * lerp(-3, 4, up) + V3(0, lerp(1.2, 3.4, up), 0); k = 2.6
            } else {
            // In a spiral the camera follows the nose down, so the ground spins in front of you.
            let e = f.spiral, dn = f.dive
            let dir = f.forward * cos(dn) - V3(0, sin(dn), 0)
            pos = f.pos - dir * (17 + 0.4 * max(0, min(f.speed, 17) - 11) + 2 * e) + V3(0, 10.5 * (1 - e), 0)
            look = f.pos + dir * 14 + V3(0, 1.8 * (1 - e), 0); roll = lerp(f.bank * 0.3, f.bank * 0.45, e); k = lerp(f.time < 4 ? 2.4 : 5, 8, e)
            }
        }
        // The camera is smoothed in the glider's frame, so speed adds no lag.
        let off = pos - f.pos, lo = look - f.pos
        let m = camReady ? 1 - exp(-dt * k) : 1
        camPos += (off - camPos) * m; camLook += (lo - camLook) * m
        camReady = true
        var p = f.pos + camPos
        p.y = max(p.y, world.ground(p) + 2.5)
        shake *= exp(-dt * 2.5)
        p += V3(sin(t * 47), sin(t * 53), sin(t * 41)) * shake
        camera.simdPosition = p
        let fwd = normalize(f.pos + camLook - p), right = normalize(cross(fwd, up)), u = cross(right, fwd)
        camera.simdOrientation = simd_quatf(simd_float3x3(right, u, -fwd)) * simd_quatf(angle: -roll, axis: V3(0, 0, 1))
        let fov = 62 + CGFloat(clamp(f.speed - 11, 0, 18)) * 0.8
        camera.camera!.fieldOfView += (fov - camera.camera!.fieldOfView) * CGFloat(min(1, dt * 3))
        sky.simdPosition = p
    }

    private func light() {
        let d: Float = state != .flying && state != .down && state != .paused ? (world.real == nil ? 0.1 : 0.3) : max(world.real == nil ? 0 : 0.18, smooth(0.3, 1.05, flight.time / flight.dayLength))
        let lz = normalize(V2(world.lz.x - world.launch.x, world.lz.z - world.launch.z))
        let el = world.real == nil ? lerp(0.85, 0.12, d) : lerp(0.80, 0.10, d), az = lerp(3.35, 5.0, d)
        // In a real place the sun crosses the real sky, from the south to the west.
        let h = world.real != nil ? V2(sin(az), -cos(az)) : V2(lz.x * 0.75 - lz.y * 0.66, lz.x * 0.66 + lz.y * 0.75)
        let dir = normalize(V3(h.x * cos(el), sin(el), h.y * cos(el)))
        sun.simdPosition = dir * 100
        sun.simdLook(at: V3())
        // In the real places the light stays white until late, then turns to gold.
        let e: Float = world.real == nil ? d : smooth(0.38, 1.0, d)
        func mix(_ a: Int, _ b: Int) -> V3 { Mesh.rgb(a) * (1 - e) + Mesh.rgb(b) * e }
        func ns(_ c: V3) -> NSColor {
            func s(_ x: Float) -> CGFloat { CGFloat(pow(x, 1 / 2.2)) }
            return NSColor(srgbRed: s(c.x), green: s(c.y), blue: s(c.z), alpha: 1)
        }
        let zen = mix(0x2A6CC4, 0x2A2C66), hor = mix(0xB4D3EA, 0xF29A6E), warm = mix(0xFFF1DC, 0xFF8A48)
        sun.light!.color = ns(warm)
        sun.light!.intensity = CGFloat(lerp(1900, 1250, e))
        ambient.light!.intensity = 0                       // the sky itself lights the shadows now
        scene.fogColor = ns(hor)
        skyMat.setValue(NSValue(scnVector3: SCNVector3(zen)), forKey: "zenith")
        skyMat.setValue(NSValue(scnVector3: SCNVector3(hor)), forKey: "horizon")
        scenery.ground.shade.update(dir, now: !shadeReady); shadeReady = true
        Look.light(dir, warm, hor + (zen - hor) * 0.25)
        if abs(d - skyBaked) > 0.05 {
            skyBaked = d
            scene.lightingEnvironment.contents = Look.panorama(zen, hor, warm, dir)
            scene.lightingEnvironment.intensity = 1.15
        }
    }
}
