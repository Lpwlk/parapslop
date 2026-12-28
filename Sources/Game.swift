import SceneKit
import SpriteKit

final class Game: NSObject {
    enum State { case title, flying, paused, down, hangar, atlas, loading, help, settings, board }

    let scene = SCNScene(), hud: HUD, camera = SCNNode()
    private let audio: Audio?
    private(set) var state = State.title
    /// The controls and settings screens cover the title or a paused flight; what is behind it stays as it was.
    private var behind = State.title
    private var stage: State { state == .help || state == .settings ? behind : state == .board ? .paused : state }
    private(set) var world: World
    private(set) var flight: Flight
    private(set) var scenery: Scenery
    private var glider: GliderNode
    let progress: Progress
    private let sun = SCNNode(), ambient = SCNNode(), sky = SCNNode(), skyMat = material(unlit: true)
    private var bot = Bot()
    let volume = Volume()
    private var lightNow = (dir: V3(0, 1, 0), sun: V3(1, 1, 1), sky: V3(1, 1, 1))
    var demo = false                       // screenshot mode: the bot plays
    private var firstPerson = false
    /// Head turned by dragging the mouse: right and up, in radians. Springs back when released.
    private var lookTo = V2(), look = V2(), looking = false
    func dragLook(_ dx: CGFloat, _ dy: CGFloat) {
        lock.lock(); defer { lock.unlock() }
        looking = true
        lookTo = V2(clamp(lookTo.x + Float(dx) * 0.006, -2.4, 2.4), clamp(lookTo.y + Float(dy) * 0.006, -1.0, 1.4))
    }
    /// Orbit around the pilot (radians right and up from the usual view) and distance, set with the trackpad.
    private var orbitTo = V2(), orbit = V2(), zoomTo: Float = 1, zoom: Float = 1
    /// Two fingers: circle the pilot, or turn the head in first person.
    func swipe(_ dx: CGFloat, _ dy: CGFloat, coasting: Bool = false) {
        if firstPerson, state == .flying { if !coasting { dragLook(-dx, dy) }; return }
        lock.lock(); defer { lock.unlock() }
        orbitTo = V2(clamp(orbitTo.x - Float(dx) * 0.006, -.pi, .pi), clamp(orbitTo.y + Float(dy) * 0.005, -0.7, 1.2))
    }
    func pinch(_ k: CGFloat) { lock.lock(); zoomTo = clamp(zoomTo / Float(max(0.2, 1 + k)), 0.4, 3); lock.unlock() }
    func resetView() { lock.lock(); orbitTo = V2(); zoomTo = 1; lock.unlock() }
    func drag(_ dx: CGFloat, _ dy: CGFloat) { if firstPerson, state == .flying { dragLook(dx, -dy) } else { swipe(dx, dy) } }
    func endLook() { lock.lock(); looking = false; lock.unlock() }
    private var shadeReady = false
    private var skyBaked: Float = -1
    private var lastFrame: TimeInterval = 0, spent: TimeInterval = 0, drawn = 0
    /// One picture's worth of game: called before each one is drawn.
    func tick(_ time: TimeInterval) {
        let gone = time - lastFrame
        lastFrame = time
        if gone < 0.5 { spent += gone; drawn += 1 }
        if spent > 0.5 { hud.fps = Int((Double(drawn) / spent).rounded()); spent = 0; drawn = 0 }
        update(Float(clamp(Float(gone), 0, 0.05)))
    }
    var testInput: Input?                  // screenshots only
    private var t: Float = 0, downAt: Float = 0
    private var camPos = V3(), camLook = V3(), shake: Float = 0, camReady = false, otherSide = false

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
        world.weather = weather
        recallStart()
        flight = Flight(world, progress.perks)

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
        l.maximumShadowDistance = 1100
        l.shadowSampleCount = 2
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
        let kept = Settings.load()
        settings = kept.settings; settingsReset = kept.reset
        applySettings()
        showTitle()
        audio?.start()
        if audio != nil {
            pads.changed = { [weak self] n in guard let self else { return }; self.hud.toast(n.map { "\($0) connected" } ?? "Controller gone", n == nil ? "Back to the keyboard" : "O for how it steers", now: self.t, for: 3) }
            pads.start()
        }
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

    private var hands = Hands(), pad = Pad()
    let pads = Pads()
    /// Big ears stay in until you let them go.
    private(set) var ears = false
    /// A gamepad for tests and screenshots.
    var testPad: Pad?
    private func readInput(_ dt: Float) -> (Input, [String]) {
        lock.lock(); defer { lock.unlock() }
        func on(_ c: UInt16...) -> Bool { c.contains(where: held.contains) }
        // Physical key codes, so WASD positions also work as ZQSD on AZERTY.
        let k = Keys(left: on(123), right: on(124), up: on(126, 13), down: on(125, 1, 49), leftHand: on(0), rightHand: on(2), front: on(3))
        let foot = flight.phase != .air, low = flight.agl < 18
        var i = hands.keys(k, dt, style: Hands.Style(rawValue: settings.keyboard) ?? .progressive, pace: settings.pace, low: low, foot: foot)
        if let p = testPad ?? pads.read() {
            for n in p.pressed.subtracting(pad.pressed) { taps.append(n) }
            if p.busy { i = p.input(style: Pad.Style(rawValue: settings.pad) ?? .stick, dead: settings.dead, curve: settings.curve, low: low, foot: foot, deep: flight.mushing) }
            // The right stick looks around
            let x = Pad.shape(p.lookX, dead: 0.15, curve: 1.5), y = Pad.shape(p.lookY, dead: 0.15, curve: 1.5)
            if firstPerson { if x != 0 || y != 0 { looking = true; lookTo = V2(x * 2.2, y * 1.1) } else if pad.lookX != 0 { looking = false } }
            else if x != 0 || y != 0 { orbitTo = V2(clamp(orbitTo.x - x * dt * 2.6, -.pi, .pi), clamp(orbitTo.y + y * dt * 1.6, -0.7, 1.2)) }
            pad = p
        }
        i.ears = ears
        let tp = taps
        taps = []
        return (i, tp)
    }

    // MARK: State changes
    var saves = true
    /// Everything on the settings screen. Any change shows at once.
    var settings = Settings() {
        didSet {
            if settings == oldValue { return }
            if saves { settings.save() }
            applySettings()
        }
    }
    /// This version has other settings than the one that saved them, so they went back to the defaults. Said on the title until it has been seen.
    private(set) var settingsReset = false
    private func acknowledge() { if settingsReset { settingsReset = false; if saves { settings.save() } } }
    var music: Bool { get { settings.music } set { settings.music = newValue } }
    /// Threads of moving air around the pilot.
    var showAir: Bool { get { settings.air } set { settings.air = newValue } }
    /// Are the instruments on screen? Also behind their own page of the settings.
    var showsFlight: Bool { hud.board == nil && stage == .flying || (stage == .paused && state != .board) || (state == .settings && hud.panelShowsHUD) }
    /// Tells the window about resolution, edges and frame rate.
    var display: ((Settings) -> Void)?
    private func applySettings() {
        let s = settings, cam = camera.camera!, l = sun.light!, sh = s.shadow
        cam.exposureOffset = CGFloat(s.brightness)
        cam.contrast = CGFloat(0.12 * s.contrast)
        cam.saturation = CGFloat(1.08 * s.colour)
        cam.bloomIntensity = CGFloat(0.45 * s.bloom)
        cam.vignettingIntensity = CGFloat(0.35 * s.vignette)
        cam.screenSpaceAmbientOcclusionIntensity = s.occlusion ? 1.4 : 0
        cam.screenSpaceAmbientOcclusionRadius = 4
        l.castsShadow = s.shadows > 0
        l.shadowCascadeCount = sh.cascades; l.shadowSampleCount = sh.samples
        l.shadowMapSize = CGSize(width: sh.size, height: sh.size); l.maximumShadowDistance = CGFloat(sh.reach)
        Look.tune(s, volume)
        air()
        scenery.apply(s)
        hud.settings = s
        if s.gram != (hud.gramMode != .off) { hud.cycleGram(s.gram ? .small : .off) }
        audio?.music = s.music; audio?.volume = s.volume
        display?(s)
    }
    /// The day you fly in, chosen on the title screen and remembered.
    private(set) var weather = Weather(rawValue: UserDefaults.standard.integer(forKey: "weather")) ?? .fine
    func choose(_ w: Weather) {
        weather = w; world.weather = w
        if saves { UserDefaults.standard.set(w.rawValue, forKey: "weather") }
        shadeReady = false; skyBaked = -1
        if state == .title { showTitle() }
    }
    private func bestKey(_ id: String?) -> String { id.map { "best.\($0)" } ?? "best" }
    private var bestKey: String { bestKey(world.real?.id) }
    private var best: Int { UserDefaults.standard.integer(forKey: bestKey) }

    /// Air and view distance: 20 km in the real Alps, a hazier small valley otherwise.
    private func air() {
        let big = world.real != nil
        camera.camera!.zFar = big ? 34000 : 8000
        let clear = 1 / CGFloat(max(settings.haze, 0.1))
        scene.fogStartDistance = (big ? 14000 : 500) * clear
        scene.fogEndDistance = (big ? 60000 : 4600) * clear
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
        world = w; world.weather = weather; recallStart()
        flight = Flight(world, progress.perks)
        bot = Bot()
        scenery.root.removeFromParentNode()
        scenery = s
        scenery.apply(settings)
        scene.rootNode.addChildNode(s.root)
        hud.setWorld(world, scenery.map)
        air()
        shadeReady = false; skyBaked = -1; camReady = false; seen = [:]; menu = 0
        showTitle()
    }

    // MARK: Things pinned to the view
    private var seen: [Int: Bool] = [:], turnOf = 0, sunOut: Float = 0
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
        if settings.names, stage == .flying || stage == .title || (state == .settings && hud.panelShowsHUD), let m = world.real {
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
        hud.glare(at: settings.glare ? s : nil, open * (1 - smooth(0.35, 1.0, off)) * (state == .hangar || state == .atlas ? 0 : 0.75))
    }

    private func showTitle() {
        state = .title
        hud.showPanel("PARAPSLOP", world.real.map { "\($0.info.name), \($0.info.place)" } ?? world.name, [
            .button("Fly", best > 0 ? "Best score \(best)" : "No flight here yet", menu == 0),
            .button("Maps", "Chamonix, Annecy, Saint-Hilaire...", menu == 1),
            .button("Skill tree", "\(progress.feathers) feathers to spend", menu == 2),
            .button("Wing: \(progress.perks.wing.name)", progress.perks.has("w4") && progress.perks.wing.pattern == 0 ? "Comp wing, long and slender" : progress.perks.wing.note, menu == 3),
            .button("Weather: \(weather.name)", weather.note, menu == 4),
            .button("Settings", "Graphics, HUD size, sound", menu == 5),
        ] + (world.starts.count > 1 ? [.button("Take-off: \(world.starts[world.start].name)", "\(Int(world.launch.y - 20 + world.seaLevel)) m, facing \(Game.point(world.launchHeading))", menu == 6)] : []) + (settingsReset ? [.text("Settings changed in this version: back to defaults", Theme.amber)] : []), "SPACE or click    ◀ ▶ weather    K controls    O settings")
    }
    private var menu = 0, backToFlight = false
    private func pickMenu() { [launch, openAtlas, openHangar, swapWing, { [self] in choose(weather.next) }, openSettings, nextStart][menu]() }
    private static func point(_ a: Float) -> String { ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"][Int((a * 4 / .pi).rounded() + 8) % 8] }
    /// The next take-off of this place. Remembered for each map.
    private func nextStart() {
        world.takeOff(from: (world.start + 1) % max(world.starts.count, 1))
        if saves, let id = world.real?.id { UserDefaults.standard.set(world.start, forKey: "start.\(id)") }
        resetDemo(); showTitle()
    }
    private func recallStart() { if let id = world.real?.id { world.takeOff(from: UserDefaults.standard.integer(forKey: "start.\(id)")) } }

    /// Every key on one screen. A flight waits meanwhile.
    private func openHelp() {
        behind = state == .title ? .title : .paused
        state = .help
        hud.showPanel("CONTROLS", behind == .title ? "Everything you can press" : "The flight waits for you", [
            .pair("Steer, hold to circle", "◀  ▶"),
            .pair("Take-off run / speed bar", "▲"),
            .pair("Both brakes, flare, stall if held", "▼  or SPACE"),
            .pair("360s, face planète", "◀ + ▼  or  ▶ + ▼"),
            .pair("Front collapse / one side", "F  /  F + ◀ or ▶"),
            .pair("Big ears, in and out", "TAB  or  U"),
            .pair("Deep stall / helicopter", "▲ + ▼  /  add ◀ or ▶"),
            .pair("Boost, once unlocked", "E  or SHIFT"),
            .pair("Pilot keyboard: left / right hand", "A  /  D"),
            .pair("Gamepad: brakes / front / ears", "L2 R2 / X / B"),
            .pair("Look around / zoom", "Two fingers / pinch"),
            .pair("Camera back to normal", "X"),
            .pair("First person", "C"),
            .pair("Air ahead, whole day, hidden", "B"),
            .pair("Air threads / peak names", "H / L"),
            .pair("Pause / restart, with a report", "P / R"),
            .pair("Maps / skill tree / settings", "V / T / O"),
            .pair("Change wing, on the title", "G"),
            .pair("Weather, on the title", "◀  ▶"),
            .pair(world.real == nil ? "New valley" : "New gaps and wind", "N"),
            .pair("Music / mute all", "J / M"),
        ], "K or Esc to close")
    }
    private func closeHelp() { state = behind; if state == .title { showTitle() } else { showPause() } }

    /// Settings, with the landscape still in view so every change can be judged at once.
    func openSettings() {
        acknowledge()
        behind = state == .title ? .title : .paused
        state = .settings
        hud.hidePanel()
        if hud.gramMode == .full { hud.cycleGram(.small) }
        hud.options.refresh(settings)
        hud.options.isHidden = false
    }
    private func closeSettings() {
        hud.options.isHidden = true
        state = behind
        if state == .title { showTitle() } else { showPause() }
    }
    private func adjust(_ d: Int) {
        if hud.options.row < 0 { hud.options.open(hud.options.page + d, -1) } else if let o = hud.options.option { settings.change(o, by: d) }
        hud.options.refresh(settings)
    }
    private var pressing: Float = 0
    /// A held arrow runs along a slider.
    private func holdArrow(_ dt: Float) {
        lock.lock(); let d = (held.contains(124) ? 1 : 0) - (held.contains(123) ? 1 : 0); lock.unlock()
        guard d != 0, let o = hud.options.option, case .slide = o.kind else { pressing = 0; return }
        pressing += dt
        if pressing > 0.42 { pressing -= 0.06; adjust(d) }
    }
    private func showPause() { hud.showPanel("Paused", world.name, [], "SPACE resume   R restart   V maps   K controls   O settings") }

    func launch() { launch(onFoot: true) }
    func launch(onFoot: Bool) {
        acknowledge()
        ears = false; hands = Hands()
        flight = Flight(world, progress.perks, onFoot: onFoot)
        bot = Bot()
        scenery.resetGaps()
        lock.lock(); orbitTo = V2(); orbit = V2(); lock.unlock()
        state = .flying
        camReady = false
        hud.hidePanel()
        if !onFoot { hud.toast("Fly!", "Orange threads show rising air: circle in it to climb", now: t, for: 5) }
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
            refit()
        } else if progress.status(s) != .owned { audio?.stall() }
        hud.hangar.refresh(progress)
    }
    /// New wing, harness and bottles appear straight away.
    private func refit() {
        glider.root.removeFromParentNode()
        glider = GliderNode(.init(progress.perks))
        scene.rootNode.addChildNode(glider.root)
        resetDemo()
    }
    func swapWing() {
        progress.swapWing()
        refit()
        audio?.chime()
        showTitle()
    }
    /// Flies at the chosen place: straight away if it is already loaded.
    private func leaveAtlas() {
        hud.atlas.isHidden = true
        if backToFlight { state = .paused; showPause() } else { resetDemo(); showTitle() }
    }
    private func choose() {
        guard hud.atlas.entries.indices.contains(hud.atlas.selected) else { return }
        let id = hud.atlas.entries[hud.atlas.selected].id
        let go = { [self] in if id != nil, id == world.real?.id { hud.atlas.isHidden = true; resetDemo(); launch() } else { travel(to: id) } }
        if backToFlight { backToFlight = false; hud.atlas.isHidden = true; state = .paused; breakOff(go) } else { go() }
    }
    private func resetDemo() {
        flight = Flight(world, progress.perks); bot = Bot(); camReady = false
        scenery.resetGaps()
    }

    private func newWorld() { travel(to: world.real?.id) }

    private func handle(_ k: String) {
        switch (k, state) {
        case ("m", _): audio?.muted.toggle()
        case ("j", _):
            music.toggle()
            hud.toast(music ? "Music on" : "Music off", now: t, for: 1.4)
        case ("c", .flying): firstPerson.toggle(); camReady = false
            if firstPerson { hud.toast("First person", "Drag the mouse to look around", now: t, for: 2) }
        case ("esc", .flying) where hud.gramMode == .full: hud.cycleGram(.small)
        case ("p", .flying), ("esc", .flying):
            state = .paused
            showPause()
        case ("go", .paused), ("p", .paused), ("esc", .paused): state = .flying; hud.hidePanel()
        case ("go", .title): pickMenu()
        case ("up", .title): menu = max(menu - 1, 0); showTitle()
        case ("down", .title): menu = min(menu + 1, world.starts.count > 1 ? 6 : 5); showTitle()
        case ("left", .title): choose(weather.previous)
        case ("right", .title): choose(weather.next)
        case ("k", .title), ("k", .flying), ("k", .paused), ("?", .title), ("?", .flying), ("?", .paused): openHelp()
        case ("k", .help), ("?", .help), ("esc", .help), ("go", .help): closeHelp()
        case ("go", .down) where t - downAt > 2.2: launch()
        case ("r", .flying), ("r", .paused): breakOff { [self] in launch() }
        case ("r", .down): launch()
        case ("go", .board), ("r", .board): hud.hidePanel(); let next = then; then = nil; state = .title; next?()
        case ("esc", .board), ("esc", .down): if state == .board || t - downAt > 2.2 { then = nil; hud.hidePanel(); resetDemo(); showTitle() }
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
        case ("l", _): settings.names.toggle()
        case ("o", .title), ("o", .flying), ("o", .paused): openSettings()
        case ("o", .settings), ("esc", .settings): closeSettings()
        case ("up", .settings): hud.options.move(-1); hud.options.refresh(settings)
        case ("down", .settings): hud.options.move(1); hud.options.refresh(settings)
        case ("left", .settings): adjust(-1)
        case ("right", .settings), ("go", .settings): adjust(1)
        case ("\t", .settings): hud.options.open(hud.options.page + 1); hud.options.refresh(settings)
        case ("r", .settings): settings = Settings(); hud.options.refresh(settings)
        case ("b", .flying), ("b", .paused):
            hud.cycleGram()
            settings.gram = hud.gramMode != .off
        case ("h", .flying), ("h", .paused):
            showAir.toggle()
            hud.toast(showAir ? "Air shown" : "Air hidden", showAir ? "Orange threads rise, blue ones sink" : "Watch the birds, the clouds and the vario", now: t, for: 2)
        case ("\t", .flying), ("ears", .flying), ("u", .flying):
            if flight.phase == .air { ears.toggle(); hud.toast(ears ? "Big ears" : "Ears out", ears ? "Down faster, straight ahead. Lean to steer, TAB to let go" : "Pump the brakes to help them open", now: t, for: 2) }
        case ("ears", .title), ("ears", .settings), ("ears", .help), ("ears", .atlas), ("ears", .hangar), ("ears", .board): handle("esc")       // the second button goes back
        case ("x", _): resetView()
        case ("g", .title): swapWing()
        case ("e", .flying): flight.boost().forEach(react)
        case ("n", .title), ("n", .down): newWorld()
        case ("n", .paused): breakOff { [self] in newWorld() }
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
        let canBuy = skills.contains { progress.status($0) == .buyable }
        hud.hidePanel()
        report(title, line, color, total: "\(f.total)", note: (record ? "points, new best!" : "points  (best \(best))") + "    +\(earned) feathers",
               keys: canBuy ? "SPACE fly again    T spend feathers    V maps    ESC title" : "SPACE fly again    V maps    T skill tree    ESC title")
        if record { audio?.fanfare() }
    }

    /// Puts the report of the flight on screen.
    private func report(_ title: String, _ line: String, _ color: Int, total: String, note: String, keys: String) {
        let f = flight
        var rows = [("Gaps  \(f.passed) of \(f.gaps.count)", "\(f.gapPts)"), ("Low passes", "\(f.lowPts)"), ("Take-off and landing style", "\(f.launchPts + f.stylePts)")]
        if f.outcome != nil { rows.append((f.crashed ? "Landing" : "Landing, \(Int(f.lzDistance)) m from the target", "\(f.landingPts)")) }
        rows.append(("Acro", "\(f.acroPts)"))
        if f.sweepPts > 0 { rows.append(("Every gap flown", "\(f.sweepPts)")) }
        if f.crashed { rows.append(("Crash penalty", "\u{2212}\(f.subtotal - f.total)")) }
        let wing = f.perks.wing.name
        hud.board = Board(log: f.log, title: title, line: line, color: color, place: [world.real?.info.name ?? world.name, world.starts.count > 1 ? "from \(world.starts[world.start].name)" : nil, wing, weather.name].compactMap { $0 }.joined(separator: "   "),
                          sea: world.seaLevel, lz: V2(world.lz.x, world.lz.z), points: rows, total: total, totalNote: note, keys: keys)
    }
    private var then: (() -> Void)?
    /// A run that is broken off gets its report too, then goes on to what was asked for.
    private func breakOff(_ next: @escaping () -> Void) {
        guard state == .flying || state == .paused, flight.log.time > 2, flight.outcome == nil else { next(); return }
        then = next
        hud.hidePanel()
        if hud.gramMode == .full { hud.cycleGram(.small) }
        state = .board
        report("Run stopped", "Broken off after \(Int(flight.log.time)) s, so the points do not count", Theme.amber, total: "\(flight.subtotal)", note: "points so far, not counted", keys: "SPACE or R go on    ESC title")
    }

    // MARK: Loop
    func update(_ dt: Float) {
        var (input, tp) = readInput(dt)
        tp.forEach(handle)
        lock.lock(); let cl = clicks; clicks = []; lock.unlock()
        if state == .loading { arrive() }
        for c in cl where state == .title {
            if let i = hud.button(at: c) { menu = i; pickMenu(); break }
        }
        for c in cl where state == .settings {
            switch hud.options.hit(hud.options.convert(c, from: hud)) {
            case .tab(let i): hud.options.open(i)
            case .row(let i): hud.options.open(hud.options.page, i)
            case .step(let i, let d): hud.options.open(hud.options.page, i); adjust(d)
            case .slide(let i, let u): hud.options.open(hud.options.page, i); if let o = hud.options.option { settings.slide(o, to: u) }
            case nil: continue
            }
            hud.options.refresh(settings)
        }
        if state == .settings { holdArrow(dt) }
        for c in cl where state == .atlas {
            guard let i = hud.atlas.hit(hud.atlas.convert(c, from: hud)) else { continue }
            if i == hud.atlas.selected { choose(); break } else { hud.atlas.select(i); hud.atlas.refresh(current: world.real?.id) }
        }
        for c in cl where state == .hangar {
            guard let i = hud.hangar.hit(hud.hangar.convert(c, from: hud)) else { continue }
            if i == hud.hangar.selected { buy() } else { hud.hangar.select(i); hud.hangar.refresh(progress) }
        }
        if stage != .paused { t += dt }
        if stage == .title || stage == .hangar || stage == .atlas || stage == .loading || demo { input = bot.input(flight) }
        if let i = testInput { input = i }
        if stage != .paused, !(stage == .flying && hud.gramMode == .full) {       // reading the big windgram stops the clock
            let n = max(1, Int(ceil(dt * 120)))
            for _ in 0..<n { flight.step(dt / Float(n), input).forEach(react) }
        }
        if stage == .title || stage == .hangar || stage == .atlas || stage == .loading, flight.outcome != nil { resetDemo() }
        if stage == .down, downAt > 0, t - downAt > 2, t - dt - downAt <= 2 { results() }

        scenery.update(t, dt, flight, eye: camera.simdPosition, flying: stage == .flying || stage == .paused || stage == .title)
        glider.pose(flight, t: t, dt: dt, downFor: t - downAt)
        moveCamera(dt)
        guide()
        light()
        pinned()
        audio?.active = stage == .flying && hud.gramMode != .full
        audio?.climb = flight.vy
        audio?.wind = clamp((flight.speed - 4) / 22, 0.05, 1)
        hud.update(flight, now: t, showFlight: showsFlight)
    }

    private func react(_ e: Event) {
        let live = state == .flying || state == .down || state == .paused
        switch e {
        case .gap(let i, let pts, let combo):
            scenery.gapDone(i)
            guard live else { return }
            let g = flight.gaps[i]
            hud.toast("+\(pts)", (g.gold ? "Golden gap" : "Through the gate") + (combo > 1 ? "   combo x\(combo)" : ""), g.gold ? 0xFFC21A : 0xFFFFFF, now: t, for: 1.8)
            audio?.pop(combo)
        case .lowPass(let p) where live:
            hud.toast("+\(p)", "Low pass", 0xFFB347, now: t, for: 1.6); audio?.chime()
        case .facePlanet where live: hud.toast("FACE PLANÈTE!", "Let go to swoop out, and mind your height", 0xFF9A5A, now: t, for: 1.8)
        case .spin(let n) where live: if n > 1 { hud.toast("360  x\(n)", "", 0xFFC46B, now: t, for: 1.2) }; audio?.pop(min(n, 5))
        case .acro(let p, let n) where live:
            hud.toast("+\(p)", n == 1 ? "One clean 360" : "\(n) x 360", 0xFFC46B, now: t, for: 1.6); audio?.chime()
        case .boost where live: shake = 0.25; audio?.boost()
        case .refill where live: hud.toast("Bottle refilled", "Press E to boost", 0xFFC98A, now: t, for: 1.6); audio?.chime()
        case .reserve where live: hud.toast("RESERVE!", "It saved you, this once", 0xFFD166, now: t, for: 3)
        case .wingover(let p) where live: hud.toast("WINGOVER!", "+\(p)", 0xFFC46B, now: t, for: 1.4); audio?.pop(2)
        case .tuck(let s) where live: hud.toast(s < 0 ? "Left side tucks" : "Right side tucks", "Lean to the open side and hold it straight, it refills by itself", 0xFFB067, now: t, for: 1.8); shake = 0.18; audio?.collapse()
        case .spun where live: hud.toast("SPIN!", "One half has stalled: hands up at once", 0xFF7A6B, now: t, for: 2.6); shake = 0.3; audio?.stall()
        case .deepStall where live: hud.toast("DEEP STALL", "Hold it there. Add ◀ or ▶ for a helicopter, let go to fly", 0xFFA23E, now: t, for: 3); audio?.stall()
        case .helico(let n) where live: hud.toast("HELICOPTER  x\(n)", "+80", 0xFFA23E, now: t, for: 1.4); audio?.pop(min(n, 5))
        case .cravat(let s) where live: hud.toast("CRAVAT!", s < 0 ? "Left tip caught in the lines: lean right, pump the left brake" : "Right tip caught in the lines: lean left, pump the right brake", 0xFF7A6B, now: t, for: 3.4); shake = 0.25; audio?.collapse()
        case .freed where live: hud.toast("Free!", "The tip is open again", 0x7CF29A, now: t, for: 1.6); audio?.chime()
        case .rollReady where live: hud.toast("Energy!", "Keep turn + brake held: over the top", 0xFFC46B, now: t, for: 1.8); audio?.chime()
        case .barrel(let n, let p) where live: hud.toast(n == 1 ? "BARREL ROLL!  +\(p)" : "\(n) ROLLS IN A ROW!  +\(p)", "Hold on for another, let go to fly out", 0xFFA23E, now: t, for: 2); audio?.fanfare()
        case .rollFailed where live: hud.toast("It fell out of the roll", "More speed first, and hold the inner brake all the way round", 0xFF7A6B, now: t, for: 2.4); shake = 0.4; audio?.collapse()
        case .stall where live:
            hud.toast("STALL!", "Hands up to fly again, then brake to catch the surge", 0xFF7A6B, now: t, for: 3); audio?.stall()
        case .frontal where live:
            hud.toast("FRONT COLLAPSE!", "It reopens by itself, a little brake helps", 0xFF7A6B, now: t, for: 2.4); shake = 0.35; audio?.collapse()
        case .pylon(let i):
            scenery.topple(i, t)
            if live { hud.toast("Flag down!", "That gate is lost", 0xFF7A6B, now: t, for: 1.8); shake = 0.3; audio?.collapse() }
        case .aborted(let why) where live:
            hud.toast(["It shot over you!", "It fell to the side", "It dropped back"][why], ["Keep holding ▲ to run with it", "Step towards the side it leans to", "Keep holding ▲ until you fly"][why], 0xFFB067, now: t, for: 2.6); audio?.collapse()
        case .liftoff(let p, let clean) where live:
            hud.toast(clean ? "Perfect take-off! +\(p)" : "Airborne! +\(p)", "Orange threads show rising air: circle in it to climb", clean ? 0x7CF29A : 0xFFFFFF, now: t, for: 4); audio?.chime()
        case .touch(let soft) where live: shake = soft ? 0.08 : 0.4; if !soft { audio?.thud() }
        case .tumble where live: hud.toast("Oof, on your knees", "Run it out or brake", 0xFFB067, now: t, for: 1.8); shake = 0.6; audio?.thud()
        case .style(let what, let p) where live: hud.toast("+\(p)", what, 0xFFC98A, now: t, for: 1.5); audio?.pop(3)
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
        guard settings.marker, state == .flying || state == .settings, let i = flight.nextGap else { return hud.point(at: nil, 0, gold: false) }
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
        let body = turn(-f.heading - f.slip, 0, 1, 0) * turn(-f.dive * 1.1 - 0.2 - f.pitch * 0.5, 1, 0, 0) * turn(0.15 * f.lean - f.bank, 0, 0, 1)
        var p = glider.pilot.simdConvertPosition(GliderNode.eye - V3(0, 0, 0.42 * smooth(0.1, 0.65, -look.y)), to: nil)      // lean out to look down
        p.y = max(p.y, world.ground(p) + 0.8)
        shake *= exp(-dt * 2.5)
        p += V3(sin(t * 47), sin(t * 53), sin(t * 41)) * shake * 0.3 * settings.shake
        camera.simdPosition = p
        camera.simdOrientation = body * turn(-look.x, 0, 1, 0) * turn(look.y, 1, 0, 0)
        let fov = CGFloat(settings.fov) + 12 + CGFloat(clamp(f.speed - 11, 0, 16)) * 0.6
        camera.camera!.fieldOfView += (fov - camera.camera!.fieldOfView) * CGFloat(min(1, dt * 4))
        sky.simdPosition = p
    }

    /// Raises a camera position until hills, roofs and trees no longer hide the pilot.
    private func clearView(_ from: V3, _ to: V3) -> V3 {
        var p = from
        for _ in 0..<20 {
            let blocked = (0..<10).contains { let q = p + (to - p) * (Float($0) / 11), h = world.ground(q), xz = V2(q.x, q.z)
                return q.y < max(h + 1.2 + world.woods.top(xz), (world.roof(xz) ?? -999) + 1.2) }
            if !blocked { break }
            p.y += 1.2
        }
        return p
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
        } else if stage == .title || stage == .down || stage == .atlas || stage == .loading {
            let a = t * 0.16 + 1, r: Float = state == .down ? 20 : 25
            let c = f.pos + V3(0, state == .down ? 2 : 3.5, 0)
            pos = c + V3(cos(a) * r, 5, sin(a) * r); look = c + V3(sin(a), 0, -cos(a)) * (-7); k = 2.5
        } else if firstPerson {
            seatedView(dt)
            return
        } else {
            if f.phase != .air {
                // On foot: from the side, so the wing coming up behind is in the picture
                let a: Float = f.phase == .launch ? 0.62 : 0.35, up = smooth(0.2, 1, f.wingUp)
                // From whichever side has the clearer view
                let views = [a, -a].map { s -> V3 in
                    let q = f.pos - V3(sin(f.heading + s), 0, -cos(f.heading + s)) * lerp(17, 15, up) + V3(0, lerp(4.5, 5.5, up), 0)
                    return clearView(q, f.pos + V3(0, 1, 0))
                }
                if !camReady { otherSide = views[1].y < views[0].y - 1 }
                pos = views[otherSide ? 1 : 0]
                look = f.pos + f.forward * lerp(-3, 4, up) + V3(0, lerp(1.2, 3.4, up), 0); k = 2.6
            } else {
            // In a spiral the camera follows the nose down, so the ground spins in front of you.
            let e = f.spiral, dn = f.dive
            let dir = f.forward * cos(dn) - V3(0, sin(dn), 0)
            pos = f.pos - dir * (17 + 0.4 * max(0, min(f.speed, 17) - 11) + 2 * e) + V3(0, 10.5 * (1 - e), 0)
            look = f.pos + dir * 14 + V3(0, 1.8 * (1 - e), 0); roll = lerp(f.lean * 0.3, f.lean * 0.45, e); k = lerp(f.time < 4 ? 2.4 : 5, 8, e)
            if f.agl < 40, e < 0.3 { pos = clearView(pos, f.pos + V3(0, 1, 0)) }
            }
        }
        if flight.perks.mini, state == .flying, f.phase == .air { pos = f.pos + (pos - f.pos) * 0.88 }
        // The camera is smoothed in the glider's frame, so speed adds no lag.
        let off = pos - f.pos, lo = look - f.pos
        let m = camReady ? 1 - exp(-dt * k) : 1
        camPos += (off - camPos) * m; camLook += (lo - camLook) * m
        camReady = true
        lock.lock(); let aim = orbitTo, near = zoomTo; lock.unlock()
        orbit += (aim - orbit) * min(1, dt * 12); zoom += (near - zoom) * min(1, dt * 10)
        // Turned away from the usual view, the camera looks at the wing and pilot instead of ahead.
        let turned = smooth(0, 0.5, length(orbit)), middle = V3(0, f.perks.mini ? 2.8 : 3.4, 0), arm = camPos - middle, flat = max(length(V2(arm.x, arm.z)), 0.01)
        let el = clamp(atan2(arm.y, flat) + orbit.y, -0.9, 1.4), az = atan2(arm.x, arm.z) + orbit.x, far = length(arm) * zoom
        roll *= 1 - turned
        let gaze = camLook + (middle - camLook) * turned
        var p = f.pos + middle + V3(sin(az) * cos(el), sin(el), cos(az) * cos(el)) * far
        p.y = max(p.y, world.ground(p) + 2.5)
        shake *= exp(-dt * 2.5)
        p += V3(sin(t * 47), sin(t * 53), sin(t * 41)) * shake * settings.shake
        camera.simdPosition = p
        let fwd = normalize(f.pos + gaze - p), right = normalize(cross(fwd, up)), u = cross(right, fwd)
        camera.simdOrientation = simd_quatf(simd_float3x3(right, u, -fwd)) * simd_quatf(angle: -roll, axis: V3(0, 0, 1))
        let fov = CGFloat(settings.fov) + CGFloat(clamp(f.speed - 11, 0, 18)) * 0.8
        camera.camera!.fieldOfView += (fov - camera.camera!.fieldOfView) * CGFloat(min(1, dt * 3))
        sky.simdPosition = p
    }

    private static let skyHalf: Float = 11_000
    private var open = V2(1, 1)
    /// Works out the light in the air for the picture about to be drawn, on the same queue.
    func prepare(_ q: MTLCommandQueue) {
        let m = camera.simdWorldTransform, col = { (i: Int) in V3(m[i].x, m[i].y, m[i].z) }, real = world.real != nil, shade = scenery.ground.shade
        var a = Volume.Air()
        a.eye = camera.simdWorldPosition; a.right = col(0); a.up = col(1); a.ahead = -col(2); a.open = open
        a.sun = lightNow.dir; a.sunCol = lightNow.sun; a.skyCol = lightNow.sky
        a.haze = settings.haze * weather.haze * (real ? 1 : 0.55); a.layer = real ? 950 : 420
        a.mist = weather.mist * settings.mist; a.floor = max(world.lz.y, 0)
        a.time = t; a.cloudY = world.cloudBase + 150; a.cloudHalf = Game.skyHalf; a.cloudShade = 0.9 * (1 - weather.grey) * smooth(0.02, 0.12, lightNow.dir.y)
        a.landHalf = shade.tallHalf; a.clouds = scenery.clouds
        volume.fill(q, a, land: shade.tall)
    }
    private func light() {
        // Behind the menus: a pleasant hour of the chosen day
        let idle = stage != .flying && stage != .down && stage != .paused, start = weather.start, grey = weather.grey, idleShare = start + 0.35 * (1 - start)
        let d: Float = idle && start == 0 ? (world.real == nil ? 0.1 : 0.3) : max(world.real == nil ? 0 : 0.18, smooth(0.3, 1.05, idle ? idleShare : flight.share))
        let dir = world.air.sun(!idle ? flight.share : start > 0 ? idleShare : world.real == nil ? 0.41 : 0.5)
        sun.simdPosition = dir * 100
        sun.simdLook(at: V3())
        // In the real places the light stays white until late, then turns to gold.
        let e: Float = world.real == nil ? d : smooth(0.38, 1.0, d)
        func mix(_ a: Int, _ b: Int) -> V3 { Mesh.rgb(a) * (1 - e) + Mesh.rgb(b) * e }
        func ns(_ c: V3) -> NSColor {
            func s(_ x: Float) -> CGFloat { CGFloat(pow(x, 1 / 2.2)) }
            return NSColor(srgbRed: s(c.x), green: s(c.y), blue: s(c.z), alpha: 1)
        }
        let warm = mix(0xFFF1DC, 0xFF8A48), through = 1 - 0.78 * grey
        // The air thins with height: a deep blue over Chamonix, a paler one over the plain
        let thin = exp(-(world.real == nil ? 1200 : world.seaLevel + max(camera.simdPosition.y, 0)) / 8000), side = normalize(V3(dir.z, 0, -dir.x))
        func sky(_ h: Float) -> V3 { (Look.scatter(normalize(side + V3(0, h, 0)), dir, thin: thin, dusk: e) + Look.scatter(normalize(V3(0, h, 0) - side), dir, thin: thin, dusk: e)) / 2 }
        let cover = V3(repeating: grey * 0.95), hor = simd_mix(sky(0.03), V3(0.50, 0.54, 0.60), cover), zen = simd_mix(Look.scatter(V3(0, 1, 0), dir, thin: thin, dusk: e), V3(0.46, 0.50, 0.56), cover)
        sun.light!.color = ns(warm)
        sun.light!.intensity = CGFloat(lerp(1900, 1250, e) * through)
        ambient.light!.intensity = 0                       // the sky itself lights the shadows now
        scene.fogColor = ns(hor)
        skyMat.setValue(NSNumber(value: thin), forKey: "thin")
        skyMat.setValue(NSNumber(value: e), forKey: "dusk")
        skyMat.setValue(NSNumber(value: grey), forKey: "grey")
        scenery.ground.shade.update(dir, now: !shadeReady); shadeReady = true
        // The grid of lit air covers a little more than the picture
        let tall = tan(Float(camera.camera!.fieldOfView) * .pi / 360) * 1.04, wide = tall * Float(hud.size.width / max(hud.size.height, 1))
        lightNow = (dir, warm * through, hor + (zen - hor) * 0.25); open = V2(wide, tall)
        Look.light(dir, warm * through, lightNow.sky, open: open, clouds: V3(world.cloudBase + 150, Game.skyHalf, 0.9 * (1 - grey) * smooth(0.02, 0.12, dir.y)))
        if abs(d - skyBaked) > 0.05 {
            skyBaked = d
            scene.lightingEnvironment.contents = Look.panorama(warm * through, dir, thin: thin, dusk: e, grey: grey, bounce: world.real?.id == "midi" ? V3(1.05, 1.08, 1.12) : V3(0.95, 1, 0.86))
            scene.lightingEnvironment.intensity = CGFloat(1.15 + 0.35 * grey)
        }
    }
}
