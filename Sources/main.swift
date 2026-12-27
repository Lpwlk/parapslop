import AppKit
import SceneKit

let args = CommandLine.arguments, launched = Date()
func arg(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

final class GameView: SCNView {
    weak var game: Game?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) {
        if !e.isARepeat { game?.key(e.keyCode, e.charactersIgnoringModifiers ?? "", down: true) }
    }
    override func keyUp(with e: NSEvent) { game?.key(e.keyCode, "", down: false) }
    override func flagsChanged(with e: NSEvent) { if e.modifierFlags.contains(.shift) { game?.key(14, "e", down: true); game?.key(14, "", down: false) } }
    override func mouseDragged(with e: NSEvent) { game?.dragLook(e.deltaX, -e.deltaY) }
    override func mouseUp(with e: NSEvent) { game?.endLook() }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let g = game else { return }
        let p = convert(e.locationInWindow, from: nil)
        g.click(CGPoint(x: p.x / bounds.width * g.hud.size.width, y: p.y / bounds.height * g.hud.size.height))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!, game: Game!
    func applicationDidFinishLaunching(_ n: Notification) {
        let r = NSRect(x: 0, y: 0, width: 1280, height: 800)
        window = NSWindow(contentRect: r, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Parapslop"
        window.minSize = NSSize(width: 800, height: 560)
        window.collectionBehavior = .fullScreenPrimary
        window.delegate = self
        let v = GameView(frame: r)
        game = Game(size: r.size, seed: arg("--seed").flatMap { UInt64($0) } ?? UInt64.random(in: 1...999_999), audio: Audio(), progress: Progress(save: true), map: arg("--map") ?? UserDefaults.standard.string(forKey: "map"))
        v.game = game
        v.scene = game.scene
        v.pointOfView = game.camera
        v.overlaySKScene = game.hud
        v.delegate = game
        v.antialiasingMode = .multisampling4X
        v.preferredFramesPerSecond = 60
        v.isPlaying = true
        v.rendersContinuously = true
        window.contentView = v
        game.tooSlow = { [weak v] in
            guard let l = v?.layer, l.contentsScale > 1.1 else { return }
            l.contentsScale = max(1, l.contentsScale - 0.25)
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(v)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowDidResignKey(_ n: Notification) { game?.focusLost() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

// --perks all | none | w1,g1,b1
let testPerks = arg("--perks").map { $0 == "all" ? Perks.all : Perks(owned: Set($0.split(separator: ",").map(String.init))) } ?? Perks()

if args.contains("--selftest") {
    // Hangar rules, driven through the key handler. In memory, so it never touches a real save.
    let g = Game(size: CGSize(width: 800, height: 600), seed: 1, audio: nil, progress: Progress(feathers: 330, perks: Perks()))
    g.saves = false
    func press(_ codes: UInt16...) { for c in codes { g.key(c, c == 17 ? "t" : "", down: true); g.key(c, "", down: false); g.update(1 / 60) } }
    func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { exit(1) } }
    press(17); check(g.state == .hangar, "T opens the hangar")
    press(49); check(g.progress.perks.has("w1") && g.progress.feathers == 270, "space buys the first skill")
    press(49); check(g.progress.feathers == 270, "an owned skill cannot be bought twice")
    press(125, 125, 49); check(!g.progress.perks.has("w3") && g.progress.feathers == 270, "a locked skill cannot be bought")
    press(126, 49); check(g.progress.perks.has("w2") && g.progress.feathers == 130, "its parent can")
    press(125, 49); check(!g.progress.perks.has("w3") && g.progress.feathers == 130, "too expensive is refused")
    press(53); check(g.state == .title, "escape returns to the title")
    press(49); check(g.state == .flying && g.flight.perks.has("w2"), "the next flight uses the new gear")
    press(35); g.key(35, "p", down: true); g.update(1 / 60); check(g.state == .paused, "P pauses")
    g.key(9, "v", down: true); g.update(1 / 60); check(g.state == .atlas, "V opens the maps")
    press(53); check(g.state == .paused, "escape goes back to the paused flight")
    g.key(9, "v", down: true); g.update(1 / 60)
    for (step, id) in [(1, "midi"), (1, "surcou"), (-2, nil)] as [(Int, String?)] where RealMap.available.count == 4 {
        for _ in 0..<abs(step) { press(step > 0 ? 124 : 123) }
        press(49); check(g.state == .loading, "space travels to \(id ?? "a new valley")")
        let from = Date()
        while g.state == .loading, Date().timeIntervalSince(from) < 60 { g.update(1 / 60); usleep(5000) }
        check(g.state == .title && g.world.real?.id == id, String(format: "it arrives after %.1f s", Date().timeIntervalSince(from)))
        press(125, 49); check(g.state == .atlas, "the menu opens the maps")
    }
    press(53, 125, 49); check(g.state == .hangar, "the menu opens the skill tree")
    if Bundle.main.bundleIdentifier == nil {        // only from a loose binary: its preferences are separate
        for k in ["feathers", "skills"] { UserDefaults.standard.removeObject(forKey: k) }
        UserDefaults.standard.set(1234, forKey: "best")
        let a = Progress(save: true); check(a.feathers == 123, "old best score is credited")
        _ = a.buy(skills[0]); a.earn(7)
        let b = Progress(save: true); check(b.feathers == 70 && b.perks.has("w1"), "progress survives a restart")
        for k in ["feathers", "skills", "best"] { UserDefaults.standard.removeObject(forKey: k) }
    }
} else if args.contains("--spiral") {
    // Speeds in still air, then: hold turn + brake for 14 s from height, let go, and see what the wing does.
    let w = World(seed: 1)
    for (n, p) in [("basic", Perks()), ("all gear", Perks.all)] {
        for (label, i) in [("hands up", Input()), ("full bar", Input(bar: 1)), ("full brakes", Input(brake: 1)), ("circling", Input(turn: 1))] {
            let f = Flight(w, p); f.pos = w.lz + V3(0, 500, 0)
            let h0 = f.heading
            for _ in 0..<240 { _ = f.step(1 / 60, i) }
            print(n, label, String(format: "%.0f km/h, turned %.0f deg in 4 s", f.speed * 3.6, (f.heading - h0) * 57.3))
        }
        // Other manoeuvres: brake then release (surge), and swinging left and right (wingovers)
        for (label, plan) in [("pump", [(1.5, Input(brake: 0.8)), (4, Input())]), ("wingover", (0..<5).map { (2.1, Input(turn: $0 % 2 == 0 ? 1 : -1, brake: 1)) } + [(4, Input())])] as [(String, [(Double, Input)])] {
            let f = Flight(w, p); f.pos = w.lz + V3(0, 600, 0)
            var bk: Float = 0, bk2: Float = 0, p0: Float = 0, p1: Float = 0, up: Float = -9, gm: Float = 0, over = 0
            for (d, i) in plan { for _ in 0..<Int(d * 60) {
                for e in f.step(1 / 60, i) { if case .wingover = e { over += 1 } }
                bk = max(bk, f.bank); bk2 = min(bk2, f.bank); p0 = min(p0, f.pitch); p1 = max(p1, f.pitch); up = max(up, f.vy); gm = max(gm, f.gForce)
            } }
            print(n, label, String(format: "bank %.0f/%.0f  wing swing %.0f..%.0f deg  best vario %+.1f  max %.1f G  lost %.0f m  end %.0f km/h", bk2 * 57.3, bk * 57.3, p0 * 57.3, p1 * 57.3, up, gm, w.lz.y + 600 - f.pos.y, f.speed * 3.6), "wingovers", over)
        }
        // Stall and collapse: what the wing does when the pilot helps, and when they do not
        for (label, plan) in [("stall, hands straight up", [(Double(p.stallTime) + 2.4, Input(brake: 1)), (6, Input())]),
                              ("stall, surge caught", [(Double(p.stallTime) + 2.4, Input(brake: 1)), (0.5, Input()), (1, Input(brake: 0.8)), (4.5, Input())]),
                              ("A risers pulled", [(0.3, Input(front: true)), (5, Input())]), ("quick full brake pump", [(2, Input(brake: 1)), (5, Input())])] as [(String, [(Double, Input)])] {
            let f = Flight(w, p); f.pos = w.lz + V3(0, 600, 0)
            for _ in 0..<180 { _ = f.step(1 / 60, Input()) }
            let y = f.pos.y; var k = 0, out = "", fronts = 0, stalls = 0, sink: Float = 0
            for (d, i) in plan { for _ in 0..<Int(d * 60) {
                for e in f.step(1 / 60, i) { if case .frontal = e { fronts += 1 }; if case .stall = e { stalls += 1 } }
                sink = min(sink, f.vy); k += 1
                if k % 45 == 0 { out += String(format: " %+.0f", f.pitch * 57.3) }
            } }
            print(n, label, "| stalls", stalls, "fronts", fronts, String(format: "| lost %.0f m, worst %.0f m/s | swing every 0.75 s:", y - f.pos.y, sink), out)
        }
        let f = Flight(w, p); f.pos = w.lz + V3(0, 700, 0)
        for s in 1...22 {
            for _ in 0..<60 { _ = f.step(1 / 60, s <= 14 ? Input(turn: 1, brake: 1) : Input()) }
            print(String(format: "%2d s  bank %3.0f  nose down %2.0f  %3.0f km/h  vario %+5.1f  %.1f G  height %3.0f", s, f.bank * 57.3, f.nose * 1.35 * 57.3, f.speed * 3.6, f.vy, f.gForce, f.agl), "turns", f.turns)
        }
    }
} else if args.contains("--polar") {
    // Gear measured without a pilot: glide over the flat landing field, climb in a thermal, and a plain flare.
    for k in ["", "w1", "g1", "p1", "w1,g1,p1", "w1,w2,w3,g1,g2,p1,p2", "all"] {
        let p = k == "all" ? Perks.all : Perks(owned: Set(k.split(separator: ",").map(String.init)))
        var glide: Float = 0, bar: Float = 0, climb: Float = 0, soft = 0, tries = 0
        for seed in 1...12 as ClosedRange<UInt64> {
            let w = World(seed: seed)
            func at(_ h: Float) -> Flight { let f = Flight(w, p); f.pos = w.lz + V3(0, h, 0); f.speed = p.trim; return f }
            for b: Float in [0, 1] {
                let f = at(260)
                for _ in 0..<600 { _ = f.step(1 / 60, Input(bar: b)) }
                let r = -f.speed / (f.vy - w.lift(f.pos, day: 1, boost: p.thermal))
                if b == 0 { glide += r / 12 } else { bar += r / 12 }
            }
            let th = w.thermals[0], f = Flight(w, p)
            f.pos = V3(th.c.x - 45, w.height(th.c.x, th.c.y) + 200, th.c.y); f.heading = 0
            let y = f.pos.y
            while f.time < 25, f.outcome == nil { _ = f.step(1 / 60, Input(turn: 1)) }
            climb += (f.pos.y - y) / 25 / 12
            for h: Float in [1.5, 2, 3, 4, 5] {            // flare started at various heights
                let f = at(20)
                f.heading = Float(seed)
                f.pos -= f.forward * 80
                while f.outcome == nil, f.time < 60 { _ = f.step(1 / 60, Input(brake: f.agl < h + 1.2 || f.brake > 0.3 ? 1 : 0)) }
                tries += 1; if f.outcome == .perfect { soft += 1 }
            }
        }
        print("\((k.isEmpty ? "none" : k).padding(toLength: 22, withPad: " ", startingAt: 0))", String(format: "glide %4.1f  on bar %4.1f  climb %+4.1f m/s  soft flares %d/%d", glide, bar, climb, soft, tries))
    }
} else if args.contains("--thermal") {
    // Can a player who just holds a turn in each thermal climb? Start at 200 m above ground, near the core.
    for seed in 1...6 as ClosedRange<UInt64> {
        let w = World(seed: seed)
        let r = w.thermals.map { th -> String in
            let f = Flight(w, testPerks)
            f.pos = V3(th.c.x - 45, w.height(th.c.x, th.c.y) + 200, th.c.y)
            f.heading = 0
            let y = f.pos.y
            while f.outcome == nil, f.time < 30 { _ = f.step(1 / 60, Input(turn: 1)) }
            return String(format: "%+.0f", f.pos.y - y)
        }
        print("seed \(seed), metres gained in 30 s:", r.joined(separator: " "))
        // Straight through the middle at full bar, and hands up: does the front collapse?
        let hit = [Float(1), 0].map { b in w.thermals.filter { th in
            let f = Flight(w, testPerks); var n = 0
            f.pos = V3(th.c.x, w.height(th.c.x, th.c.y) + 260, th.c.y + 230); f.heading = 0
            while f.outcome == nil, f.time < 32 { for e in f.step(1 / 60, Input(bar: b)) { if case .frontal = e { n += 1 } } }
            return n > 0
        }.count }
        print("   front collapses crossing \(w.thermals.count) thermals: full bar \(hit[0]), hands up \(hit[1])")
    }
} else if args.contains("--launch") {
    // Take-offs by different kinds of pilots, then a few seconds of flight; and run-outs after touching down.
    let worlds = (1...(arg("--map") == nil ? 24 : 2) as ClosedRange<UInt64>).map { World(seed: $0, map: arg("--map")) }
    for (name, style) in [("autopilot", 0), ("only runs", 1), ("brakes late", 2), ("never steers", 3)] {
        var up = 0, clean = 0, tries = 0, crash = 0, secs: Float = 0, n = 0, low: Float = 0
        var pk: Float = 0, ln: Float = 0
        for w in worlds {
            let f = Flight(w, onFoot: true); var b = Bot(); n += 1
            var left = false, t: Float = 0, gone: Float = 0
            while t < 60, gone < 14, f.outcome == nil {
                var i = b.input(f)
                if f.phase == .launch { if style == 1 { i = Input(bar: 1) }; if style == 2 { i.brake = f.wingUp > 1.0 ? 1 : 0 }; if style == 3 { i.turn = 0 } } else { i = Input(); gone += 1 / 60 }
                for e in f.step(1 / 60, i) { if case .liftoff(_, let c) = e { left = true; clean += c ? 1 : 0; secs += t } }
                t += 1 / 60
            }
            pk = max(pk, f.lastPeak); ln = max(ln, f.lastLean)
            up += left ? 1 : 0; tries += f.tries; crash += left && f.outcome != nil ? 1 : 0; low += f.agl
        }
        print(String(format: "%-13@ off the ground %d/%d, clean %d, failed attempts %d, back on the ground within 14 s %d, %.1f s to lift-off, %.0f m up after 14 s; highest wing %.2f, most lean %.2f", name as NSString, up, n, clean, tries, crash, secs / Float(max(up, 1)), low / Float(n), pk, ln))
    }
    let w = World(seed: 1)
    for (name, i) in [("brakes", Input(brake: 1)), ("runs", Input(bar: 1)), ("nothing", Input())] {
        for v: Float in [4, 9] {
            let f = Flight(w); f.pos = w.lz + V3(0, 1.3, 0); f.speed = v + 0.01; var log = ""
            while f.outcome == nil, f.time < 20 { for e in f.step(1 / 60, f.phase == .air ? Input(brake: v < 6 ? 1 : 0) : i) { switch e { case .touch, .tumble, .style, .down: log += " \(e)"; default: break } }; if log.count > 900 { break } }
            print("lands at \(v) m/s, \(name):", log)
        }
    }
} else if args.contains("--gaps") {
    // Where the gaps are, and whether each can be flown: glide in along its axis with small aiming errors.
    var ok = 0, hit = 0, all = 0, early = 0, count: [Int: Int] = [:]
    for seed in 1...(arg("--map") == nil ? 30 : 6) as ClosedRange<UInt64> {
        let w = World(seed: seed, map: arg("--map"))
        count[w.gaps.count, default: 0] += 1
        if w.gaps.contains(where: { $0.half == 21 }) { early += 1 }
        var line = "seed \(seed):"
        for (i, g) in w.gaps.enumerated() {
            var good = 0
            for d in [g.dir, -g.dir] {
                for side: Float in [-0.4, 0, 0.4] {
                    let f = Flight(w), ac = g.across * side * g.half
                    f.pos = V3(g.pos.x - d.x * 90 + ac.x, g.pos.y + 9, g.pos.z - d.y * 90 + ac.y); f.heading = atan2(d.x * 10.8 - w.wind.x, w.wind.y - d.y * 10.8)
                    while f.outcome == nil, f.time < 11, !f.gaps[i].done {
                        let to = normalize(V2(g.pos.x + d.x * 25 + ac.x - f.pos.x, g.pos.z + d.y * 25 + ac.y - f.pos.z)) * f.speed - w.wind
                        _ = f.step(1 / 60, Input(turn: clamp(remainder(atan2(to.x, -to.y) - f.heading, 2 * .pi) * 1.6, -1, 1)))
                    }
                    if f.gaps[i].done, !f.gaps[i].fallen { good += 1 } else if f.gaps[i].fallen { hit += 1 }
                }
            }
            all += 6; ok += good
            line += " \(g.kind)\(g.gold ? "*" : "")@\(Int(g.pos.y))/\(Int(g.half * 2))m:\(good)"
        }
        print(line)
    }
    print("valleys with a gap near launch \(early)/30")
    print("gaps per valley", count.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }, "| straight passes that count \(ok)/\(all), pylon hits \(hit)")
} else if args.contains("--sim") {
    // Balance check: the bot flies many valleys without rendering.
    for seed in 1...UInt64(arg("--sim") ?? "20")! {
        let w = World(seed: seed, map: arg("--map")), f = Flight(w, testPerks)
        var b = Bot()
        if args.contains("--trace") { b.log = { print("  ", Int(f.time), "s y", Int(f.pos.y), "agl", Int(f.agl), $0) } }
        var fronts = 0
        while f.outcome == nil, f.time < 1800 { for e in f.step(1 / 60, b.input(f)) { if case .frontal = e { fronts += 1 } } }
        print(String(format: "%3d launch %3.0f lz %2.0f trees %d houses %d thermals %d | t %3.0f max %3.0f climbed %4.0f gaps %2d/%d fronts %d lzdist %4.0f total %5d ", seed,
                     w.launch.y, w.lz.y, w.trees.count, w.houses.count, w.thermals.count, f.time, f.maxAlt, f.climbed, f.passed, f.gaps.count, fronts, f.lzDistance, f.total), f.outcome.map { "\($0)" } ?? "STILL FLYING")
    }
} else if let out = arg("--shot") {
    // Offscreen screenshot after the bot has flown for --time seconds.
    let size = CGSize(width: 1280, height: 800)
    let g = Game(size: size, seed: UInt64(arg("--seed") ?? "1")!, audio: nil, progress: Progress(feathers: Int(arg("--feathers") ?? "0")!, perks: testPerks), map: arg("--map"))
    g.saves = false
    if args.contains("--atlas") { g.openAtlas() }
    if args.contains("--hangar") { g.openHangar() }
    let off = arg("--off") ?? ""                        // profiling: leave parts out
    if off.contains("shadow") { g.scene.rootNode.enumerateChildNodes { n, _ in n.light?.castsShadow = false } }
    g.scenery.root.enumerateChildNodes { n, _ in
        if (off.contains("cloud") && n.renderingOrder == 5) || (off.contains("woods") && n.geometry?.materials.first.map { m in g.scenery.forests.contains { $0 === m } } == true) || (off.contains("grass") && n.geometry?.elements.first?.primitiveCount == 90_000) { n.removeFromParentNode() }
    }
    if let v = arg("--shadow")?.split(separator: ",").map({ Double($0) ?? 0 }) {   // cascades, distance, samples, map size
        g.scene.rootNode.enumerateChildNodes { n, _ in
            guard let l = n.light, l.castsShadow else { return }
            l.shadowCascadeCount = Int(v[0]); l.maximumShadowDistance = v[1]; l.shadowSampleCount = Int(v[2]); l.shadowMapSize = CGSize(width: v[3], height: v[3])
        }
    }
    if off.contains("props") { g.scenery.root.enumerateChildNodes { n, _ in if (n.geometry?.elements.first?.primitiveCount ?? 0) > 3000 { n.castsShadow = false } } }
    if off.contains("ground") { g.scenery.ground.root.enumerateChildNodes { n, _ in n.castsShadow = false } }
    if off.contains("hdr") { g.camera.camera!.wantsHDR = false }
    FileHandle.standardError.write("load: \(Date().timeIntervalSince(launched)) s\n".data(using: .utf8)!)
    let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    r.scene = g.scene
    r.pointOfView = g.camera
    if !args.contains("--nohud") { r.overlaySKScene = g.hud }
    let keys = args.contains("--keys")     // drive it through the real key handler
    if !args.contains("--title"), !args.contains("--hangar"), !args.contains("--atlas"), !keys { g.demo = true; g.launch(onFoot: args.contains("--takeoff")) }
    // --at dx,height,dz,heading: start there, relative to the landing target
    if let v = arg("--at")?.split(separator: ",").map({ Float($0) ?? 0 }) {
        let p = g.world.lz + V3(v[0], 0, v[2])
        g.flight.pos = V3(p.x, g.world.ground(p) + v[1], p.z); g.flight.heading = v[3]
    }
    if let v = arg("--gap")?.split(separator: ",").map({ Float($0) ?? 0 }) {           // which, metres before it
        let q = g.world.gaps[Int(v[0])], d = q.dir
        g.flight.pos = q.pos + V3(-d.x * v[1], v[1] * 0.1, -d.y * v[1]); g.flight.heading = atan2(d.x, -d.y)
    }
    if let v = arg("--clock") { g.flight.time = Float(v)! * g.flight.dayLength }                  // share of the day already gone
    if let v = arg("--look")?.split(separator: ",").map({ Double($0) ?? 0 }) { g.dragLook(v[0] / 0.006, v[1] / 0.006) }   // radians right, up
    if args.contains("--fpv") { g.key(8, "c", down: true) }
    let total = Int((Double(arg("--time") ?? "10") ?? 10) * 60)
    let began = Date()
    // --hold turn,brake,bar applied for the last --for seconds
    let hold = arg("--hold").map { $0.split(separator: ",").map { Float($0) ?? 0 } }, holdFrom = total - Int((Double(arg("--for") ?? "6") ?? 6) * 60)
    for i in 0..<total {
        if let h = hold, i >= holdFrom { g.testInput = Input(turn: h[0], brake: h[1], bar: h[2], front: h.count > 3 && h[3] > 0) }
        if keys, i == 60 { g.key(49, " ", down: true) }
        if keys, i == 70 { g.key(49, " ", down: false) }
        if keys, i == 400 { g.key(124, "", down: true); g.key(126, "", down: true) }
        if args.contains("--boost"), i == total - 45 { g.key(14, "e", down: true) }
        g.update(1 / 60)
        // Particles only evolve while frames are drawn.
        if args.contains("--live"), i > total - 75 { _ = r.snapshot(atTime: Double(i) / 60, with: CGSize(width: 320, height: 200), antialiasingMode: .none) }
    }
    FileHandle.standardError.write("cpu per frame: \(Date().timeIntervalSince(began) / Double(max(total, 1)) * 1000) ms\n".data(using: .utf8)!)
    if let c = arg("--cam") {                 // orbit close-up: distance,azimuth,height[,lz]
        let v = c.split(separator: ",").map { Float($0) ?? 0 }, focus = v.count > 3 ? g.world.lz : g.flight.pos + V3(0, v[2] > 3 ? 4 : 0.6, 0)
        g.camera.simdPosition = focus + V3(sin(v[1]) * v[0], v[2], cos(v[1]) * v[0])
        g.camera.simdLook(at: focus, up: V3(0, 1, 0), localFront: V3(0, 0, -1))
    }
    if args.contains("--bench") {
        // GPU time alone, at Retina window size with 4x antialiasing.
        let dev = r.device!, q = dev.makeCommandQueue()!, w = 2560, h = 1600
        func tex(_ f: MTLPixelFormat, _ n: Int) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
            d.usage = .renderTarget; d.storageMode = .private
            if n > 1 { d.textureType = .type2DMultisample; d.sampleCount = n }
            return dev.makeTexture(descriptor: d)!
        }
        let ms = tex(.bgra8Unorm_srgb, 4), out = tex(.bgra8Unorm_srgb, 1), dp = tex(.depth32Float, 4)
        var times: [Double] = []
        for i in 0..<150 {
            g.update(1 / 60)
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = ms; p.colorAttachments[0].resolveTexture = out
            p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .multisampleResolve
            p.depthAttachment.texture = dp; p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 1
            let cb = q.makeCommandBuffer()!
            r.render(atTime: Double(total + i) / 60, viewport: CGRect(x: 0, y: 0, width: w, height: h), commandBuffer: cb, passDescriptor: p)
            cb.commit(); cb.waitUntilCompleted()
            if i > 30 { times.append((cb.gpuEndTime - cb.gpuStartTime) * 1000) }
        }
        times.sort()
        print(String(format: "gpu ms: median %.1f  p95 %.1f", times[times.count / 2], times[times.count * 95 / 100]))
        exit(0)
    }
    let img = r.snapshot(atTime: Double(total) / 60, with: size, antialiasingMode: .multisampling4X)
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
    sub.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
    sub.addItem(withTitle: "Quit Parapslop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    item.submenu = sub
    menu.addItem(item)
    app.mainMenu = menu
    let d = AppDelegate()
    app.delegate = d
    app.run()
}
