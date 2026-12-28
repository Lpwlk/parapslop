import AppKit
import SceneKit

let args = CommandLine.arguments, launched = Date()
func arg(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

/// Valleys for the checks below, each built once, several at a time.
func valleys(_ seeds: ClosedRange<UInt64>, map: String? = nil) -> [World] {
    var out = [World?](repeating: nil, count: seeds.count)
    out.withUnsafeMutableBufferPointer { b in let o = b.baseAddress!; DispatchQueue.concurrentPerform(iterations: seeds.count) { o[$0] = World(seed: seeds.lowerBound + UInt64($0), map: map) } }
    return out.map { $0!.weather = testWeather; return $0! }
}
// --perks all | none | w1,g1,b1
var testPerks = arg("--perks").map { $0 == "all" ? Perks.all : Perks(owned: Set($0.split(separator: ",").map(String.init))) } ?? Perks()

/// --weather fine | dusk | windy | overcast
let testWeather = arg("--weather").flatMap { n in Weather.allCases.first { "\($0)" == n } } ?? .fine

/// Developer commands: checks, balance figures and offscreen pictures. False if none was asked for.
@_optimize(none) func runChecks() -> Bool {
    if let n = arg("--wing"), let w = Wing.allCases.first(where: { "\($0)" == n }) { testPerks.wing = w }        // white, spectra, eiko, koyot, hiko, mini
    if args.contains("--mini") { testPerks.mini = true }
    if let out = arg("--music") {
        // A minute of the music as a WAV file: calm first, then climbing.
        var m = Music(rate: 44100), peak: Float = 0, sum: Float = 0
        var pcm = Data(), n = 44100 * 60
        m.level = 0.85
        for i in 0..<n { m.lift = i > n / 2 ? 0.9 : 0; let s = m.next(); peak = max(peak, abs(s)); sum += s * s; withUnsafeBytes(of: Int16(max(-1, min(1, s)) * 32000).littleEndian) { pcm.append(contentsOf: $0) } }
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        func u16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }
        n = pcm.count
        var file = Data("RIFF".utf8)
        for part in [u32(36 + n), Data("WAVEfmt ".utf8), u32(16), u16(1), u16(1), u32(44100), u32(88200), u16(2), u16(16), Data("data".utf8), u32(n), pcm] as [Data] { file.append(part) }
        try! file.write(to: URL(fileURLWithPath: out))
        print(String(format: "peak %.2f, average level %.3f", peak, (sum / Float(n / 2)).squareRoot()))
    } else if args.contains("--selftest") {
        // Hangar rules, driven through the key handler. In memory, so it never touches a real save.
        let g = Game(size: CGSize(width: 800, height: 600), seed: 1, audio: nil, progress: Progress(feathers: 330, perks: Perks()))
        g.saves = false; g.choose(.fine); g.settings = Settings()
        func press(_ codes: UInt16...) { for c in codes { g.key(c, c == 17 ? "t" : "", down: true); g.key(c, "", down: false); g.update(1 / 60) } }
        var wrong = 0
        func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { wrong += 1 } }
        press(17); check(g.state == .hangar, "T opens the hangar")
        press(49); check(g.progress.perks.has("w1") && g.progress.feathers == 270, "space buys the first skill")
        press(49); check(g.progress.feathers == 270, "an owned skill cannot be bought twice")
        press(125, 125, 49); check(!g.progress.perks.has("w3") && g.progress.feathers == 270, "a locked skill cannot be bought")
        press(126, 49); check(g.progress.perks.has("w2") && g.progress.feathers == 130, "its parent can")
        press(125, 49); check(!g.progress.perks.has("w3") && g.progress.feathers == 130, "too expensive is refused")
        press(53); check(g.state == .title, "escape returns to the title")
        press(124); check(g.weather == .dusk && g.world.weather == .dusk && g.flight.share > 0.8, "right picks dusk, and the sun is low")
        press(123); check(g.weather == .fine && g.flight.share < 0.1, "left goes back to a fine day")
        g.key(40, "k", down: true); g.update(1 / 60); check(g.state == .help, "K shows the controls"); press(53); check(g.state == .title, "escape closes them")
        // Settings: every one can be changed, is remembered by name, and comes back
        func letter(_ c: String) { g.key(200, c, down: true); g.update(1 / 60) }
        letter("o"); check(g.state == .settings, "O opens the settings")
        press(125, 123); check(g.settings.resolution == 0, "an option stops at its end"); press(124, 124); check(g.settings.resolution == 2 && g.settings.preset == nil, "right changes it, and the preset becomes custom")
        press(126, 124); check(g.settings.preset != nil, "a preset sets everything again")
        letter("r"); check(g.settings == Settings() && g.settings.preset == 2, "R goes back to the defaults, which are High")
        for p in Settings.pages { for o in p.options {
            var a = Settings(), b = Settings(); a.change(o, by: -1); if a == b { a.change(o, by: 1) }
            b.stored = a.stored
            if a == Settings() || b != a { check(false, "setting \(o.key) changes and is kept: " + a.stored.filter { b.stored[$0.key] != $0.value }.map { "\($0.key) \($0.value) became \(b.stored[$0.key] ?? 0)" }.joined(separator: ", ")) }
        } }
        check(true, "all \(Settings.pages.flatMap(\.options).count) settings change and are kept")
        var odd = Settings(); odd.stored = ["shadows": 99, "hud": -5, "rate": -3, "nonsense": 1]; check(odd.shadows == 4 && odd.hud == 0.6 && odd.rate == 0, "damaged settings are brought back into range")
        for scale in stride(from: Float(0.6), through: 1.6, by: 0.5) { g.settings.hud = scale; g.update(1 / 60) }
        press(53); check(g.state == .title, "escape closes the settings"); g.settings = Settings()
        // Rolls come out of the physics: speed and rhythm carry the wing over, brake alone does not
        func rolls(_ p: Perks, _ plan: [(Float, Input)]) -> (over: Int, bank: Float) {
            let f = Flight(g.world, p); f.pos = g.world.lz + V3(0, 900, 0); var n = 0, most: Float = 0
            for (d, i) in plan { for _ in 0..<Int(d * 60) { for e in f.step(1 / 60, n > 0 ? Input() : i) { if case .barrel = e { n += 1 } }; most = max(most, abs(f.lean)) } }
            return (n, most)
        }
        let L = Input(turn: -1, brake: 1), R = Input(turn: 1, brake: 1), mini = Perks(mini: true)
        check(rolls(mini, [(2.7, R), (3.5, L), (4, Input())]).over == 1, "the mini goes over after one good swing")
        check(rolls(Perks(), [(3.0, R), (4.5, L), (4, Input())]).over == 1, "the classic wing does too, with a longer one")
        check(rolls(mini, [(12, R)]).over == 0 && rolls(Perks(), [(12, R)]).over == 0, "holding the brake alone winds up a spiral, not a roll")
        check(rolls(mini, [(0.3, R), (4, L), (3, Input())]).over == 0, "a hasty swing is not enough")
        // Every wing flies, and each in its own way
        func calm(_ p: Perks, _ i: Input, _ secs: Int = 12) -> Flight { let f = Flight(g.world, p); f.pos = g.world.lz + V3(0, 900, 0); for _ in 0..<(secs * 60) { _ = f.step(1 / 60, i) }; return f }
        let sinks = Wing.allCases.map { w -> (Wing, Float, Float) in let f = calm(Perks(wing: w), Input()); return (w, f.speed * 3.6, f.speed / max(-f.vy, 0.1)) }
        check(sinks.allSatisfy { $0.1 > 33 && $0.2 > 3 }, "every wing flies: " + sinks.map { String(format: "\($0.0) %.0f km/h %.1f", $0.1, $0.2) }.joined(separator: ", "))
        check(sinks[4].2 > sinks[0].2 && sinks[0].2 > sinks[3].2, "the Hiko glides furthest, the Koyot less than the PI")
        check(sinks[0].2 > 9.5, "calm flight is steady: hands up, the wing does not pump by itself")
        // Big ears
        let plain = calm(Perks(), Input()), eared = calm(Perks(), Input(ears: true)), fast = calm(Perks(), Input(bar: 1, ears: true))
        check(eared.ears == 1 && -eared.vy > -plain.vy * 1.8 && abs(eared.bank) < 0.1, String(format: "big ears sink %.1f m/s instead of %.1f, %.1f with the bar", -eared.vy, -plain.vy, -fast.vy))
        // Folds: by hand on one side, on the nose, and what helps
        func fly(_ p: Perks, _ plan: [(Float, Input)]) -> (f: Flight, turned: Float, folds: Int, fronts: Int) {
            let f = Flight(g.world, p); f.pos = g.world.lz + V3(0, 900, 0); var n = 0, m = 0; for _ in 0..<180 { _ = f.step(1 / 60, Input()) }; let h = f.heading
            for (d, i) in plan { for _ in 0..<Int(d * 60) { for e in f.step(1 / 60, i) { if case .tuck = e { n += 1 }; if case .frontal = e { m += 1 } } } }
            return (f, abs(f.heading - h) * 57.3, n, m)
        }
        let alone = fly(Perks(), [(0.3, Input(turn: 1, front: true)), (3.7, Input())]), caught = fly(Perks(), [(0.3, Input(turn: 1, front: true)), (3.7, Input(hands: V2(0.25, 0), lean: -1))])
        check(alone.folds == 1 && alone.turned > 40, String(format: "one side pulled down: it folds and turns %.0f degrees if you let it", alone.turned))
        check(caught.turned < alone.turned * 0.7, String(format: "leaning away and braking the open side holds it to %.0f", caught.turned))
        let nose = fly(Perks(), [(0.3, Input(front: true)), (6, Input())]); check(nose.fronts >= 1 && nose.f.fold < 0.05 && nose.f.outcome == nil, "a front collapse opens by itself")
        // Energy: a fast spiral swoops back up, and the surge after it has to be caught
        func swoop(_ p: Perks, _ secs: Int, caught: Bool) -> (up: Float, ahead: Float, fronts: Int) {
            let f = calm(p, Input(turn: 1, brake: 1), secs); var low = f.pos.y, high: Float = -9999, ahead: Float = 0, fronts = 0, hands: Float = 0
            for k in 0..<720 {
                if f.pitch > 0.15, k > 60 { hands = 0.75 } else if f.pitch < 0 { hands = 0 }
                for e in f.step(1 / 60, Input(brake: caught ? hands : 0)) { if case .frontal = e { fronts += 1 } }
                if f.pos.y < low { low = f.pos.y; high = low }; high = max(high, f.pos.y); ahead = max(ahead, f.pitch * 57.3)
            }
            return (high - low, ahead, fronts)
        }
        let wild = swoop(Perks(), 8, caught: false), braked = swoop(Perks(), 8, caught: true)
        check(braked.up > 10 && braked.fronts == 0, String(format: "out of a spiral it swoops %.0f m back up; caught, the wing goes %.0f degrees ahead", braked.up, braked.ahead))
        check(wild.fronts > 0, String(format: "left alone it shoots %.0f degrees ahead and the front folds", wild.ahead))
        // Leaning alone, in rhythm, builds up swings; a single lean only turns
        func pump(_ p: Perks) -> [Float] {
            let f = calm(p, Input(), 3); var side: Float = 1, top: Float = 0, out: [Float] = [], since = 0
            for _ in 0..<1200 where out.count < 6 { _ = f.step(1 / 60, Input(turn: side, hands: V2(), lean: side)); since += 1; top = max(top, f.bank * side); if top > 0.15, f.bank * side < top - 0.03, since > 25 { out.append(top * 57.3); side = -side; top = 0; since = 0 } }
            return out
        }
        let sway = pump(Perks()), one = calm(Perks(), Input(turn: 1), 6)
        check(sway.count == 6 && sway[4] > sway[0] * 1.6 && sway[4] > 35, "leaning left and right builds up: " + sway.map { String(format: "%.0f", $0) }.joined(separator: " "))
        check(abs(one.bank) < 0.8, String(format: "a plain turn stays at %.0f degrees", abs(one.bank) * 57.3))
        // Deep stall and helicopter from the keyboard, and back to flying
        for style in [Hands.Style.simple, .progressive, .pilot] {
            var h = Hands(), deep = 0, turns = 0, sink: Float = 0; let f = calm(Perks(), Input(), 3)
            func hold(_ k: Keys, _ secs: Int) { for _ in 0..<(secs * 60) { for e in f.step(1 / 60, h.keys(k, 1 / 60, style: style, pace: 1, low: false, foot: false)) { if case .deepStall = e { deep += 1 }; if case .helico(let n) = e { turns = n } } } }
            hold(Keys(up: true, down: true), 7); sink = -f.vy; let was = f.mushing
            hold(Keys(right: true, up: true, down: true), 6); hold(Keys(up: true, down: true), 1); hold(Keys(), 7)
            check(was && deep == 1 && sink > 5 && turns >= 2 && !f.mushing && f.speed > 8 && f.outcome == nil, String(format: "\(style) keys: deep stall at %.1f m/s down, \(turns) helicopter turns, then it flies again", sink))
        }
        // Keys and sticks
        var h1 = Hands(); var tapd = Input(), long = Input()
        for k in 0..<90 { let i = h1.keys(Keys(right: true), 1 / 60, style: .progressive, pace: 1, low: false, foot: false); if k == 8 { tapd = i }; long = i }
        check((tapd.hands?.y ?? 1) < 0.25 && (long.hands?.y ?? 0) > 0.55 && long.hands?.x == 0, "a short press brakes a little, a long one more")
        var h2 = Hands(); var solo = Input(); for _ in 0..<120 { solo = h2.keys(Keys(leftHand: true), 1 / 60, style: .pilot, pace: 1, low: false, foot: false) }
        check((solo.hands?.x ?? 0) > 0.95 && solo.lean == 0 && solo.hands?.y == 0, "pilot keys: one hand, no lean")
        let soft = Pad(x: 0.3).input(style: .stick, dead: 0.1, curve: 1.6, low: false, foot: false), full = Pad(x: 1, y: -1).input(style: .stick, dead: 0.1, curve: 1.6, low: false, foot: false)
        check((soft.lean ?? 1) < 0.15 && (full.hands?.y ?? 0) > 0.95 && (full.hands?.x ?? 1) < 0.15, "a stick is gentle near the middle and full at the end")
        check(Pad(left: 0.5).input(style: .triggers, dead: 0.1, curve: 1.6, low: false, foot: false).hands == V2(0.5, 0), "each trigger is one hand")
        var raw = Pad(); raw.take(page: 1, usage: 0x30, raw: 255, lo: 0, hi: 255); raw.take(page: 9, usage: 2, raw: 1, lo: 0, hi: 1); check(raw.x == 1 && raw.pressed == ["ears"], "a plain joystick is understood")
        g.testPad = Pad(); g.update(1 / 60); g.testPad = Pad(pressed: ["down"]); g.update(1 / 60); g.testPad = nil; g.key(126, "", down: true); g.key(126, "", down: false); g.update(1 / 60)
        // The mini is fast and brings you down in about three minutes
        func settle(_ p: Perks, _ i: Input) -> (speed: Float, sink: Float) { let f = Flight(g.world, p); f.pos = g.world.lz + V3(0, 900, 0); for _ in 0..<720 { _ = f.step(1 / 60, i) }; return (f.speed * 3.6, -f.vy) }
        let cruise = settle(mini, Input()), race = settle(mini, Input(bar: 1))
        check(cruise.speed > 60 && race.speed > 85, String(format: "the mini flies %.0f km/h, %.0f on the bar", cruise.speed, race.speed))
        check(740 / cruise.sink < 185, String(format: "740 m of height last %.0f s, %.0f s on the bar", 740 / cruise.sink, 740 / race.sink))
        // The window's side of it, without opening one
        let view = GameView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800)); view.drawableSize = CGSize(width: 2560, height: 1600)
        var s = Settings(); view.apply(s); check(abs(view.share - 0.77) < 0.01 && view.preferredFramesPerSecond == 60, "with MetalFX the world is drawn at 77 % and enlarged")
        s.resolution = 1; s.rate = 0; s.upscale = false; view.apply(s); check(view.share == 0.5 && view.preferredFramesPerSecond == 30, "half resolution and 30 frames reach the window")
        var pace = Pace(); for _ in 0..<400 { pace.adjust(24 * Double(pace.factor * pace.factor), budget: 16.7) }
        check(pace.factor < 0.85 && pace.factor > 0.7, String(format: "a GPU that is late settles at %.0f %%", pace.factor * 100))
        for _ in 0..<1200 { pace.adjust(6, budget: 16.7) }; check(pace.factor == 1, "and goes back up when it has time")
        press(49); check(g.state == .flying && g.flight.perks.has("w2"), "the next flight uses the new gear")
        press(35); g.key(35, "p", down: true); g.update(1 / 60); check(g.state == .paused, "P pauses")
        g.key(9, "v", down: true); g.update(1 / 60); check(g.state == .atlas, "V opens the maps")
        press(53); check(g.state == .paused, "escape goes back to the paused flight")
        g.key(9, "v", down: true); g.update(1 / 60)
        for (step, id) in [(1, "midi"), (1, "surcou"), (3, "hilaire"), (-5, nil)] as [(Int, String?)] where RealMap.available.count == 5 {
            for _ in 0..<abs(step) { press(step > 0 ? 124 : 123) }
            press(49); check(g.state == .loading, "space travels to \(id ?? "a new valley")")
            let from = Date()
            while g.state == .loading, Date().timeIntervalSince(from) < 60 { g.update(1 / 60); usleep(5000) }
            check(g.state == .title && g.world.real?.id == id, String(format: "it arrives after %.1f s", Date().timeIntervalSince(from)))
            if id == "hilaire" {
                let sud = g.world.launch; check(g.world.starts.map(\.name) == ["Sud", "Nord"], "Saint-Hilaire has two take-offs")
                press(125, 125, 125, 125, 125, 125, 49); check(g.world.starts[g.world.start].name == "Nord" && distance(g.world.launch, sud) > 200 && distance(g.flight.pos, g.world.launch) < 60, "the menu moves you to the other one")
                press(126, 126, 126, 126, 126, 126)
            }
            press(125, 49); check(g.state == .atlas, "the menu opens the maps")
        }
        press(53, 125, 49); check(g.state == .hangar, "the menu opens the skill tree")
        press(53); for _ in 0..<180 { g.update(1 / 60) }                 // let the camera settle
        let was = g.camera.simdPosition - g.flight.pos
        g.swipe(300, 0); for _ in 0..<30 { g.update(1 / 60) }
        check(distance(g.camera.simdPosition - g.flight.pos, was) > 10, "two fingers turn the camera")
        g.resetView(); g.pinch(1); for _ in 0..<60 { g.update(1 / 60) }
        check(length(g.camera.simdPosition - g.flight.pos) < length(was) * 0.8, "pinching out moves closer")
        g.resetView()
        press(125, 49); check(g.progress.perks.wing == .spectra, "the menu changes the wing"); press(49, 49, 49, 49); check(g.progress.perks.mini && g.state == .title, "then to the mini wing")
        press(126, 126, 126, 49); check(g.state == .flying && g.flight.perks.mini, "and the next flight uses it")
        // New keys: windgram (which stops the clock while it fills the screen), air threads, music
        press(35); if g.state == .flying { press(35) }; press(49)
        func tap(_ c: String) { g.key(200, c, down: true); g.update(1 / 60) }
        let air0 = g.showAir, tune0 = g.music
        for _ in 0..<600 where g.flight.phase != .air { g.key(126, "", down: true); g.update(1 / 60) }
        check(g.flight.phase == .air, "holding the arrow takes off")
        tap("k"); let held = g.flight.time; for _ in 0..<30 { g.update(1 / 60) }
        check(g.state == .help && g.flight.time == held, "K in flight: the flight waits"); tap("k"); check(g.state == .paused, "and stays paused"); g.key(49, " ", down: true); g.key(49, "", down: false); g.update(1 / 60); check(g.state == .flying, "space flies on")
        for _ in 0..<200 { g.update(1 / 60) }
        tap("r"); check(g.state == .board && (g.hud.board?.log.time ?? 0) > 2 && (g.hud.board?.log.distance ?? 0) > 10, "stopping a run shows its report")
        press(49); check(g.state == .flying && g.hud.board == nil && g.flight.log.time < 1, "then the next run starts")
        for _ in 0..<900 where g.flight.phase != .air { g.key(126, "", down: true); g.update(1 / 60) }
        tap("b"); let stopped = g.flight.time; for _ in 0..<30 { g.update(1 / 60) }
        check(g.hud.gramMode == .full && g.flight.time == stopped, "B opens the windgram and the flight waits")
        tap("b"); for _ in 0..<30 { g.update(1 / 60) }; check(g.hud.gramMode == .off && g.flight.time > stopped, "B again hides it and the flight goes on")
        tap("h"); check(g.showAir != air0, "H switches the air threads"); tap("h")
        tap("j"); check(g.music != tune0, "J switches the music"); tap("j")
        // The windgram shows the same air the wing feels: its wind is the weather plus the valley breeze
        let up = V3(g.world.lz.x, g.world.lz.y + 500, g.world.lz.z), felt = g.world.air.sample(up, 100, 0.3), told = g.world.air.forecast(Air.hour(0.3), up.y)
        check(distance(V2(felt.weather.x, felt.weather.z), told.wind) < 0.8 + length(V2(felt.valley.x, felt.valley.z)), "windgram and air agree")
        // The ground you see is the ground you land on
        if let q = g.world.patches.first { check(abs(g.world.height(q.c.x, q.c.y) - q.hs[600 * World.Patch.n + 600]) < 0.01, "sharp ground is the solid ground") }
        if Bundle.main.bundleIdentifier == nil {        // only from a loose binary: its preferences are separate
            for k in ["feathers", "skills", "mini", "spectra", "wing"] { UserDefaults.standard.removeObject(forKey: k) }
            UserDefaults.standard.set(1234, forKey: "best")
            let a = Progress(save: true); check(a.feathers == 123, "old best score is credited")
            _ = a.buy(skills[0]); a.earn(7); for _ in 0..<5 { a.swapWing() }
            let b = Progress(save: true); check(b.feathers == 70 && b.perks.has("w1") && b.perks.mini, "progress survives a restart")
            // Settings survive an update; another set of settings means defaults, and the old ones are kept aside
            let u = UserDefaults(suiteName: "local.parapslop.check")!, clean = { u.removePersistentDomain(forName: "local.parapslop.check") }
            clean(); check(!Settings.load(u).reset, "a first start says nothing about settings")
            var mine = Settings(); mine.stored = ["hud": 1.3, "shadows": 1]; mine.save(u)
            check(Settings.load(u).settings == mine && !Settings.load(u).reset, "settings are kept for the next version")
            u.set("other", forKey: "settings.shape"); check(Settings.load(u) == (Settings(), true), "different settings: back to defaults, and it says so")
            Settings().save(u); check(!Settings.load(u).reset && (u.dictionary(forKey: "settings.before")?["shadows"] as? Double) == 1, "said once, and the old values are kept aside")
            u.set("rubbish", forKey: "settings"); check(Settings.load(u).reset, "unreadable settings go back to defaults too"); clean()
            for k in ["feathers", "skills", "best", "mini", "spectra", "wing"] { UserDefaults.standard.removeObject(forKey: k) }
        }
        print(wrong == 0 ? "all fine" : "\(wrong) failed"); if wrong > 0 { exit(1) }
    } else if args.contains("--spiral") {
        // Speeds in still air, then: hold turn + brake for 14 s from height, let go, and see what the wing does.
        let w = World(seed: 1)
        for (n, p) in [("basic", Perks()), ("all gear", Perks.all), ("mini", Perks(mini: true)), ("mini, all gear", Perks(owned: Perks.all.owned, mini: true))] {
            for (label, i) in [("hands up", Input()), ("full bar", Input(bar: 1)), ("full brakes", Input(brake: 1)), ("circling", Input(turn: 1))] {
                let f = Flight(w, p); f.pos = w.lz + V3(0, 500, 0)
                let h0 = f.heading; for _ in 0..<(p.mini ? 900 : 480) { _ = f.step(1 / 60, i) }; let settled = (f.speed * 3.6, f.vy); f.heading = h0
                for _ in 0..<240 { _ = f.step(1 / 60, i) }
                print(n, label, String(format: "%.0f km/h, %.1f m/s, glide %.1f, turned %.0f deg in 4 s", settled.0, settled.1, settled.0 / 3.6 / max(-settled.1, 0.1), (f.heading - h0) * 57.3))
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
        let worlds = valleys(1...12)
        for k in ["", "w1", "g1", "p1", "w1,g1,p1", "w1,w2,w3,g1,g2,p1,p2", "all"] {
            var p = k == "all" ? Perks.all : Perks(owned: Set(k.split(separator: ",").map(String.init)))
            p.mini = testPerks.mini
            var how: [String: Int] = [:]
            var glide: Float = 0, bar: Float = 0, climb: Float = 0, soft = 0, tries = 0
            for w in worlds {
                let seed = w.seed
                func at(_ h: Float) -> Flight { let f = Flight(w, p); f.pos = w.lz + V3(0, h, 0); f.speed = p.trim; return f }
                for b: Float in [0, 1] {
                    let f = at(260)
                    // Averaged over the last six seconds, less what the air itself did
                    var far: Float = 0, down: Float = 0
                    for k in 0..<660 { _ = f.step(1 / 60, Input(bar: b)); if k >= 300 { far += f.speed; down -= f.vy - f.airNow.total.y } }
                    let r = far / down
                    if b == 0 { glide += r / 12 } else { bar += r / 12 }
                }
                let th = w.thermals[0], f = Flight(w, p), y0 = w.height(th.c.x, th.c.y) + 200
                f.time = w.air.prime(0); let k0 = w.air.core(0, at: y0, f.time, f.share).c, from = f.time
                f.pos = V3(k0.x - 45, y0, k0.y); f.heading = 0
                let y = f.pos.y
                while f.time < from + 25, f.outcome == nil { _ = f.step(1 / 60, Input(turn: 1)) }
                climb += (f.pos.y - y) / 25 / 12
                for h: Float in [1.5, 2, 3, 4, 5] {            // flare started at various heights
                    let f = at(20)
                    f.heading = Float(seed)
                    f.pos -= f.forward * 80
                    while f.outcome == nil, f.time < 60 { _ = f.step(1 / 60, Input(brake: f.agl < h + 1.2 || f.brake > 0.3 ? 1 : 0)) }
                    tries += 1; if f.outcome == .perfect { soft += 1 }; how["\(f.outcome.map { "\($0)" } ?? "none")", default: 0] += 1
                }
            }
            print("\((k.isEmpty ? "none" : k).padding(toLength: 22, withPad: " ", startingAt: 0))", String(format: "glide %4.1f  on bar %4.1f  climb %+4.1f m/s  soft flares %d/%d", glide, bar, climb, soft, tries), how.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
    } else if args.contains("--thermal") {
        // Can a player who just holds a turn in each thermal climb? Start at 200 m above ground, near the core.
        for w in valleys(1...6) {
            let seed = w.seed
            let r = w.thermals.indices.map { i -> String in
                let th = w.thermals[i], f = Flight(w, testPerks), y0 = w.height(th.c.x, th.c.y) + 200
                f.time = min(w.air.prime(i), f.dayLength * 0.55); let k = w.air.core(i, at: y0, f.time, f.share), from = f.time
                f.pos = V3(k.c.x - 45, y0, k.c.y)
                f.heading = 0
                let y = f.pos.y
                while f.outcome == nil, f.time < from + 30 { _ = f.step(1 / 60, Input(turn: 1)) }
                return String(format: "%+.0f", f.pos.y - y)
            }
            print("seed \(seed), metres gained in 30 s:", r.joined(separator: " "))
            // Straight through the middle at full bar, and hands up: does the front collapse?
            let hit = [Float(1), 0].map { b in w.thermals.indices.filter { i in
                let th = w.thermals[i], f = Flight(w, testPerks), y0 = w.height(th.c.x, th.c.y) + 260; var n = 0
                f.time = min(w.air.prime(i), f.dayLength * 0.55); let c = w.air.core(i, at: y0, f.time, f.share).c, from = f.time
                f.pos = V3(c.x, y0, c.y + 230); f.heading = 0
                while f.outcome == nil, f.time < from + 32 { for e in f.step(1 / 60, Input(bar: b)) { if case .frontal = e { n += 1 } } }
                return n > 0
            }.count }
            print("   front collapses crossing \(w.thermals.count) thermals: full bar \(hit[0]), hands up \(hit[1])")
        }
    } else if args.contains("--launch") {
        // Take-offs by different kinds of pilots, then a few seconds of flight; and run-outs after touching down.
        let worlds = valleys(1...(arg("--map") == nil ? 24 : 2), map: arg("--map"))
        for (name, style) in [("autopilot", 0), ("only runs", 1), ("brakes late", 2), ("never steers", 3), ("slow human", 4), ("both keys", 5), ("stop and go", 6)] {
            var up = 0, clean = 0, tries = 0, crash = 0, secs: Float = 0, n = 0, low: Float = 0
            var pk: Float = 0, ln: Float = 0
            for w in worlds {
                let f = Flight(w, testPerks, onFoot: true); var b = Bot(); n += 1
                var left = false, t: Float = 0, gone: Float = 0
                var seen: [(up: Float, side: Float)] = []          // a person reacts about 0.35 s late
                while t < 60, gone < 14, f.outcome == nil {
                    var i = b.input(f)
                    if f.phase == .launch { if style == 1 { i = Input(bar: 1) }; if style == 2 { i.brake = f.wingUp > 1.0 ? 1 : 0 }; if style == 3 { i.turn = 0 }
                        seen.append((f.wingUp, f.wingSide))
                        let s = seen[max(0, seen.count - 21)]
                        if style == 4 { i = Input(turn: abs(s.side) > 0.34 ? (s.side > 0 ? 1 : -1) : 0, brake: s.up > 0.5 && s.up < 0.9 ? 1 : 0, bar: 1) }
                        if style == 5 { i = Input(brake: 1, bar: 1) }
                        if style == 6 { i = Input(bar: t.truncatingRemainder(dividingBy: 1.6) < 1.2 ? 1 : 0) }
                    } else { i = Input(); gone += 1 / 60 }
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
                let f = Flight(w, testPerks); f.pos = w.lz + V3(0, 1.3, 0); f.speed = v + 0.01; var log = ""
                while f.outcome == nil, f.time < 20 { for e in f.step(1 / 60, f.phase == .air ? Input(brake: v < 6 ? 1 : 0) : i) { switch e { case .touch, .tumble, .style, .down: log += " \(e)"; default: break } }; if log.count > 900 { break } }
                print("lands at \(v) m/s, \(name):", log)
            }
        }
    } else if args.contains("--air") {
        // The air model taken apart: by hour and height over the landing field and over launch, and whether the parts add up.
        let w = World(seed: UInt64(arg("--seed") ?? "1")!, map: arg("--map"))
        func ms(_ v: V3) -> String { String(format: "%4.1f/%+4.1f", length(V2(v.x, v.z)), v.y) }
        for (name, at) in [("landing", w.lz), ("launch", w.launch)] {
            print("\(name): level / vertical m/s   weather     valley      slope       ridge       lee         thermal     gust        rough  windgram wind, climb")
            for share: Float in [0, 0.3, 0.6, 0.95] { for up: Float in [5, 60, 300, 900] {
                let p = V3(at.x, w.ground(at) + up, at.z), a = w.air.sample(p, share * 500, share), f = w.air.forecast(Air.hour(share), p.y)
                let all: [V3] = [a.weather, a.valley, a.slope, a.ridge, a.lee, a.thermal, a.gust], cells: [String] = all.map(ms), level: Float = length(f.wind)
                print(String(format: "%4.1f h %4.0f m          ", Air.hour(share), up), cells.joined(separator: "  "), String(format: " %.2f   %.1f, %.1f", a.rough, level, f.climb))
            } }
        }
        var worst: Float = 0, r = RNG(3), rising: Float = 0, n = 0
        for _ in 0..<20000 { let p = V3(r.f(-0.7, 0.7) * w.half, 0, r.f(-0.7, 0.7) * w.half), up: Float = w.ground(p) + r.f(20, 900), q = V3(p.x, up, p.z), a = w.air.sample(q, r.f(0, 500), r.f(0, 0.6)); worst = max(worst, length(a.total)); if a.thermal.y > 1 { rising += 1 }; n += 1 }
        print(String(format: "strongest air anywhere %.1f m/s, thermals over 1 m/s fill %.1f%% of the sky", worst, rising / Float(n) * 100))
    } else if args.contains("--rough") {
        // How often the wing folds: ten minutes of straight and circling flight per wing and speed, in ordinary air.
        let worlds = valleys(1...4)
        let ways: [(String, Bool, Input)] = [("classic, hands up", false, Input()), ("classic, a little brake", false, Input(brake: 0.25)), ("classic, full bar", false, Input(bar: 1)), ("classic, circling", false, Input(turn: 1)), ("mini, hands up", true, Input()), ("mini, full bar", true, Input(bar: 1))]
        for (label, mini, i) in ways {
            var fronts = 0, tucks = 0, secs: Float = 0
            for w in worlds { for k in 0..<w.thermals.count where k < 5 {
                let f = Flight(w, Perks(mini: mini)), th = w.thermals[k], y0 = w.height(th.c.x, th.c.y) + 420
                f.time = min(w.air.prime(k), 200); let c = w.air.core(k, at: y0, f.time, f.share).c
                f.pos = V3(c.x, y0, c.y + 300); f.heading = 0
                for _ in 0..<(30 * 120) where f.outcome == nil && f.agl > 40 { secs += 1 / 120; for e in f.step(1 / 120, i) { if case .frontal = e { fronts += 1 }; if case .tuck = e { tucks += 1 } } }
            } }
            print(label.padding(toLength: 26, withPad: " ", startingAt: 0), String(format: "%.0f min through thermals: %.1f front collapses and %.1f side tucks per 10 min", secs / 60, Float(fronts) / secs * 600, Float(tucks) / secs * 600))
        }
    } else if args.contains("--overs") {
        let w = World(seed: 1)
        for wing in [Wing.white, .hiko, .mini] { for (n, pull, from) in [("lean + 0.5", Float(0.5), Float(0)), ("lean + 0.7", 0.7, 0), ("lean + 1.0", 1, 0), ("keys turn", -1, 0), ("keys turn+brake late", -2, 0.35)] {
            let f = Flight(w, Perks(wing: wing)); f.pos = w.lz + V3(0, 1400, 0); for _ in 0..<120 { _ = f.step(1 / 60, Input()) }
            var side: Float = 1, out: [String] = [], peak: Float = 0, tops: Float = 0, k = Keys(), h = Hands(), since: Float = 0
            for _ in 0..<1500 {
                var i = Input()
                if pull > 0 { i = Input(turn: side, hands: side > 0 ? V2(0, pull) : V2(pull, 0), lean: side) }
                else { k.left = side < 0; k.right = side > 0; k.down = pull < -1.5 && f.bank * side > 0 && abs(f.bank) > from; i = h.keys(k, 1 / 60, style: .progressive, pace: 1, low: false, foot: false) }
                for e in f.step(1 / 60, i) { switch e { case .wingover, .barrel, .rollFailed, .frontal, .tuck, .stall, .deepStall, .spun: out.append("<\(e)>"); default: break } }
                since += 1 / 60; if abs(f.bank) > abs(tops) { tops = f.bank }
                if f.bank * side > peak { peak = f.bank * side }
                // The pilot changes sides as the wing goes through the given bank, or when it comes back by itself
                if peak > 0.85 || (peak > 0.2 && f.bank * side < peak - 0.05), since > 0.35 { out.append("\(Int(tops * 57.3))"); tops = 0; side = -side; peak = 0; since = 0 }
            }
            print(wing, n, String(format: "%.0f km/h", f.speed * 3.6), out.prefix(26).joined(separator: " "))
        } }
    } else if args.contains("--calm") {
        let w = World(seed: 1)
        func start(_ p: Perks) -> Flight { let f = Flight(w, p); f.pos = w.lz + V3(0, 1100, 0); return f }
        for wing in Wing.allCases {
            let f = start(Perks(wing: wing)); var s = "", y0: Float = 0, d: Float = 0
            for k in 0..<2700 { _ = f.step(1 / 60, Input()); if k == 900 { y0 = f.pos.y }; if k > 900 { d += f.speed / 60 }; if k % 150 == 0, k >= 300 { s += String(format: " %.0f/%.0f", f.speed * 3.6, f.pitch * 57.3) } }
            print(wing, String(format: "mean glide %.1f sink %.2f | speed/pitch", d / (y0 - f.pos.y), (y0 - f.pos.y) / 30), s)
        }
        let R = Input(turn: 1, brake: 1), L = Input(turn: -1, brake: 1)
        for (n, p) in [("mini", Perks(mini: true)), ("classic", Perks())] {
            var f = start(p), s = ""
            for k in 0..<720 { for e in f.step(1 / 60, R) { s += " <\(e)>" }; if k % 30 == 0 { s += String(format: " %.0f(%.1f)", f.bank * 57.3, f.rollRate) } }; print(n, "held 12 s:", s)
            for d in [Float(0.3), 0.5, 0.8, 1.1] { f = start(p); var n2 = 0; for (t, i) in [(d, R), (4, L), (3, Input())] { for _ in 0..<Int(t * 60) { for e in f.step(1 / 60, i) { if case .barrel = e { n2 += 1 } } } }; print(n, "swing of", d, "s:", n2, "rolls") }
        }
        var h = Hands(), s = ""; let f = start(Perks()); for _ in 0..<180 { _ = f.step(1 / 60, Input()) }
        for (k, secs) in [(Keys(up: true, down: true), 7), (Keys(right: true, up: true, down: true), 6), (Keys(up: true, down: true), 1), (Keys(), 9)] { for j in 0..<(secs * 60) { for e in f.step(1 / 60, h.keys(k, 1 / 60, style: .progressive, pace: 1, low: false, foot: false)) { s += " <\(e)>" }; if j % 30 == 0 { s += String(format: " %.0f", f.speed * 3.6) } }; s += " |" }
        print("deep stall keys, km/h:", s)
    } else if args.contains("--feel") {
        // Does it have energy? Pull-outs, surges, swings by leaning alone, deep stall and helicopter.
        let w = World(seed: 1)
        func fresh(_ p: Perks) -> Flight { let f = Flight(w, p); f.pos = w.lz + V3(0, 1000, 0); for _ in 0..<120 { _ = f.step(1 / 60, Input()) }; return f }
        for wing in [Wing.white, .hiko, .mini] {
            let p = Perks(wing: wing)
            for (n, catch_) in [("hands up", false), ("surge caught", true)] {
                let f = fresh(p); var fronts = 0
                for _ in 0..<480 { _ = f.step(1 / 60, Input(turn: 1, brake: 1)) }
                let v0 = f.speed, y0 = f.pos.y; var low = y0, high: Float = -9999, g: Float = 0, ahead: Float = 0, back: Float = 0, at: Float = 0, braked = false
                for k in 0..<720 {
                    if f.pitch > 0.15 && k > 60 { braked = true } else if f.pitch < 0 { braked = false }
                    for e in f.step(1 / 60, Input(brake: catch_ && braked ? 0.75 : 0)) { if case .frontal = e { fronts += 1 } }
                    if f.pos.y < low { low = f.pos.y; high = low }; high = max(high, f.pos.y); g = max(g, f.gForce); back = min(back, f.pitch); if f.pitch > ahead { ahead = f.pitch; at = Float(k) / 60 }
                }
                print("\(wing) spiral then \(n):", String(format: "from %.0f km/h, loses %.0f m, climbs back %.0f m, %.1f G, wing behind %.0f ahead %.0f deg after %.1f s, front collapses %d", v0 * 3.6, y0 - low, high - low, g, back * 57.3, ahead * 57.3, at, fronts))
            }
            for (n, i) in [("leaning only", Input(turn: 0, hands: V2(), lean: 1)), ("lean + inner brake", Input(turn: 1, hands: V2(0, 0.7), lean: 1))] {
                let f = fresh(p); var dir: Float = 1, peaks: [Int] = [], last: Float = 0, was: Float = 0, since: Float = 0
                for _ in 0..<1500 where peaks.count < 9 {
                    var q = i; q.lean = dir; q.hands = dir > 0 ? i.hands : V2(i.hands!.y, i.hands!.x); _ = f.step(1 / 60, q); since += 1 / 60
                    // Changes side as a pilot does: when the wing has reached its highest point and starts to come back
                    if abs(f.bank) < abs(last), was * f.bank > 0, abs(f.bank) > 0.06, since > 0.5, f.bank * dir > 0 { peaks.append(Int(f.bank * 57.3)); dir = -dir; since = 0 }
                    was = f.bank; last = f.bank
                }
                print("\(wing) swings,", n, peaks)
            }
            var f = fresh(p); var ring: [Int] = []
            for _ in 0..<90 { _ = f.step(1 / 60, Input(turn: 1, brake: 1)) }
            for k in 0..<480 { _ = f.step(1 / 60, Input()); if k % 45 == 0 { ring.append(Int(f.bank * 57.3)) } }
            print("\(wing) let go after a short pull, bank every 0.75 s", ring)
            f = fresh(p); var nod: [Int] = []; for _ in 0..<80 { _ = f.step(1 / 60, Input(brake: 0.7)) }
            for k in 0..<540 { _ = f.step(1 / 60, Input()); if k % 45 == 0 { nod.append(Int(f.pitch * 57.3)) } }
            print("\(wing) nodding after a brake pump, every 0.75 s", nod)
            f = fresh(p); var out = "", stalls = 0, deeps = 0, turns = 0
            func go(_ secs: Float, _ i: Input, _ tag: String) { let h = f.heading, y = f.pos.y; for _ in 0..<Int(secs * 60) { for e in f.step(1 / 60, i) { if case .stall = e { stalls += 1 }; if case .deepStall = e { deeps += 1 }; if case .helico(let n) = e { turns = n } } }; out += String(format: " | %@: %.1f m/s down, %.0f km/h, pitch %.0f, bank %.0f, turned %.0f", tag, (y - f.pos.y) / secs, f.speed * 3.6, f.pitch * 57.3, f.bank * 57.3, (f.heading - h) * 57.3) }
            go(p.stallTime + 1.4, Input(hands: V2(1, 1), lean: 0), "stall"); go(1.5, Input(hands: V2(0.66, 0.66), lean: 0), "opening"); go(4, Input(hands: V2(0.66, 0.66), lean: 0), "deep stall"); go(6, Input(hands: V2(0.24, 0.86), lean: 0.5), "helicopter"); go(2, Input(hands: V2(0.66, 0.66), lean: 0), "deep again"); go(1.2, Input(), "hands up"); go(4, Input(), "after")
            print("\(wing)", "stalls \(stalls) deep \(deeps) helicopter turns \(turns)", out)
        }
    } else if args.contains("--canopy") {
        // Sudden sink under one side, at three strengths and speeds: how much folds, what the wing does, how long it takes. Then spins.
        let w = World(seed: 1)
        for (n, mini) in [("classic", false), ("mini", true)] { for (label, i) in [("hands up", Input()), ("full bar", Input(bar: 1)), ("some brake", Input(brake: 0.3))] { for side: Float in [-1, 1] { for hole: Float in [1.5, 3, 5] {
            var c = Canopy(); let p = Perks(mini: mini), v = i.bar > 0 ? p.trim + p.barSpeed : p.trim, lean = pow(p.trim / v, 2)
            var most: Float = 0, back: Float = -1, folded = 0
            for k in 0..<720 {
                let t = Float(k) / 120, d = t > 1 && t < 2.2 ? hole : 0, air = SIMD8<Float>(side < 0 ? -d : 0, side < 0 ? -d * 0.45 : 0, 0, side > 0 ? -d * 0.45 : 0, side > 0 ? -d : 0, 0, 0, 0)
                if c.step(1 / 120, air: air, speed: v, lean: lean, brakes: V2(i.brake, i.brake), roll: 0, pitchRate: 0, half: 4, may: true) != nil { folded += 1 }
                let lost = max(c.lostL, c.lostR); if lost > most { most = lost }; if most > 0.05, lost < 0.05, back < 0 { back = t - 1 }
            }
            if side < 0 { print(String(format: "\(n), \(label), %.1f m/s hole: %2.0f %% of the side folds, flying again after %.1f s", hole, most * 100, max(back, 0)), terminator: " ") } else { print(String(format: "   | right side %2.0f %%", most * 100)) }
        } } } }
        for mini in [false, true] {
            for (label, plan) in [("slow, then one hand up", [(Float(2.3), Input(brake: 1)), (2.5, Input(turn: 1, brake: 1)), (4, Input())]), ("one brake from trim speed", [(1, Input()), (4, Input(turn: 1, brake: 1)), (4, Input())])] as [(String, [(Float, Input)])] {
                let f = Flight(w, Perks(mini: mini)); f.pos = w.lz + V3(0, 700, 0); var spun = 0, most: Float = 0; let h = f.heading, y = f.pos.y
                for (d, i) in plan { for _ in 0..<Int(d * 60) { for e in f.step(1 / 60, i) { if case .spun = e { spun += 1 } }; most = max(most, abs(f.slip)) } }
                print(mini ? "mini" : "classic", label, spun > 0 ? "SPINS" : "no spin", String(format: "turned %.0f deg, yaw off the airflow %.0f deg, lost %.0f m, ends at %.0f km/h, bank %.0f", (f.heading - h) * 57.3, most * 57.3, y - f.pos.y, f.speed * 3.6, f.bank * 57.3))
            }
        }
    } else if args.contains("--rolls") {
        // How each wing leans, and what it takes to go over the top: swing left and right with turn and brake in different rhythms, then hold.
        let w = World(seed: 1)
        func start(_ p: Perks) -> Flight { let f = Flight(w, p); f.pos = w.lz + V3(0, 900, 0); return f }
        for (label, p) in [("classic", Perks()), ("mini   ", Perks(mini: true)), ("cl gear", Perks.all), ("mi gear", Perks(owned: Perks.all.owned, mini: true))] {
            // Plain turn: how fast it leans, how far it overshoots, and how it comes out
            for (n, i) in [("turn", Input(turn: 1)), ("deep", Input(turn: 1, brake: 1))] {
                let f = start(p); var tr: [Float] = []
                for k in 0..<(12 * 60) { _ = f.step(1 / 60, k < 360 ? i : Input()); tr.append(f.bank * 57.3) }
                let at = { (s: Float) in String(format: "%4.0f", tr[Int(s * 60)]) }
                print(label, n, "bank at .5 1 1.5 2 3 4 5.9 |release +.5 1 2 3 4:", [0.5, 1, 1.5, 2, 3, 4, 5.9].map(at).joined(), "|", [6.5, 7, 8, 9, 10].map(at).joined())
            }
            for swings in 0...4 {
                var line = ""
                for beat in stride(from: Float(1.2), through: 3.0, by: 0.3) {
                    let f = start(p); var side: Float = 1, got = 0, failed = 0, ready = 0, t0: Float = 0, t1: Float = 0, y0: Float = 0, lost: Float = 0, g: Float = 0, v0: Float = 0, h0: Float = 0, turned: Float = 0, slow: Float = 99, pk: Float = 0
                    func fly(_ s: Float, _ i: () -> Input) { for _ in 0..<Int(s * 60) {
                        let was = f.rolling
                        for e in f.step(1 / 60, i()) { if case .barrel = e { got += 1; if got == 1 { t1 = f.time; lost = y0 - f.pos.y; turned = abs(f.heading - h0) * 57.3 } }; if case .rollFailed = e { failed += 1 }; if case .rollReady = e { ready += 1 } }
                        if was == 0, f.rolling != 0, got == 0 { t0 = f.time; y0 = f.pos.y; v0 = f.speed; h0 = f.heading }
                        if f.rolling != 0, got == 0 { slow = min(slow, f.speed); g = max(g, f.gForce) }
                        if f.rolling == 0, got == 0 { pk = max(pk, abs(f.rollRate)) }
                    } }
                    for _ in 0..<swings { let s = side; fly(beat) { Input(turn: s, brake: 1) }; side = -side }
                    let s = side
                    fly(4) { got > 0 ? Input() : Input(turn: s, brake: 1) }; fly(4) { Input() }
                    line += ready > 0 ? " *" : "  "
                    line += got > 0 ? String(format: " [%.1fs: x%d %.1fs in%2.0f min%2.0f -%2.0fm %.1fG %3.0f°]", beat, got, t1 - t0, v0 * 3.6, slow * 3.6, lost, g, turned) : failed > 0 ? String(format: " [%.1fs: FELL]", beat) : String(format: " [%.1fs: no %.1f]", beat, pk)
                }
                print(label, swings, "swings", line)
            }
        }
    } else if args.contains("--gaps") {
        // Where the gaps are, and whether each can be flown: glide in along its axis with small aiming errors.
        var ok = 0, hit = 0, all = 0, early = 0, count: [Int: Int] = [:]
        for w in valleys(1...(arg("--map") == nil ? 30 : 6), map: arg("--map")) {
            let seed = w.seed
            count[w.gaps.count, default: 0] += 1
            if w.gaps.contains(where: { $0.half == 21 }) { early += 1 }
            var line = "seed \(seed):"
            for (i, g) in w.gaps.enumerated() {
                var good = 0
                for d in [g.dir, -g.dir] {
                    for side: Float in [-0.4, 0, 0.4] {
                        let f = Flight(w), ac = g.across * side * g.half, wind = w.air.sample(g.pos, 0, 0).steady
                        f.pos = V3(g.pos.x - d.x * 90 + ac.x, g.pos.y + 9, g.pos.z - d.y * 90 + ac.y); f.heading = atan2(d.x * 10.8 - wind.x, wind.z - d.y * 10.8)
                        while f.outcome == nil, f.time < 11, !f.gaps[i].done {
                            let to = normalize(V2(g.pos.x + d.x * 25 + ac.x - f.pos.x, g.pos.z + d.y * 25 + ac.y - f.pos.z)) * f.speed - f.wind
                            _ = f.step(1 / 60, Input(turn: clamp(remainder(atan2(to.x, -to.y) - f.heading, 2 * .pi) * 1.6, -1, 1)))
                        }
                        if f.gaps[i].done, !f.gaps[i].fallen { good += 1 } else if f.gaps[i].fallen { hit += 1 }
                    }
                }
                all += 6; ok += good
                line += " gate\(g.gold ? "*" : "")@\(Int(g.pos.y))/\(Int(g.half * 2))m:\(good)"
            }
            print(line)
        }
        print("valleys with a gap near launch \(early)/30")
        print("gaps per valley", count.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }, "| straight passes that count \(ok)/\(all), pylon hits \(hit)")
    } else if args.contains("--sim") {
        // Balance check: the bot flies many valleys without rendering.
        for w in valleys(1...UInt64(arg("--sim") ?? "20")!, map: arg("--map")) {
            let seed = w.seed, f = Flight(w, testPerks)
            var b = Bot()
            if args.contains("--trace") { b.log = { print("  ", Int(f.time), "s y", Int(f.pos.y), "agl", Int(f.agl), $0) } }
            var fronts = 0, folds = 0, spins = 0
            while f.outcome == nil, f.time < 1800 { for e in f.step(1 / 60, b.input(f)) { if case .frontal = e { fronts += 1 }; if case .tuck = e { folds += 1 }; if case .spun = e { spins += 1 } } }
            print(String(format: "%3d launch %3.0f lz %2.0f trees %d houses %d thermals %d | t %3.0f max %3.0f climbed %4.0f gaps %2d/%d fronts %d folds %d spins %d lzdist %4.0f total %5d ", seed,
                         w.launch.y, w.lz.y, w.woods.count, w.houses.count, w.thermals.count, f.time, f.maxAlt, f.climbed, f.passed, f.gaps.count, fronts, folds, spins, f.lzDistance, f.total), f.outcome.map { "\($0)" } ?? "STILL FLYING")
        }
    } else if let out = arg("--shot") {
        // Offscreen screenshot after the bot has flown for --time seconds.
        var size = CGSize(width: 1280, height: 800)
        if let v = arg("--size") { let p = v.split(separator: "x"); size = CGSize(width: Double(p[0])!, height: Double(p[1])!) }
        let g = Game(size: size, seed: UInt64(arg("--seed") ?? "1")!, audio: nil, progress: Progress(feathers: Int(arg("--feathers") ?? "0")!, perks: testPerks), map: arg("--map"))
        g.saves = false
        g.choose(testWeather)
        var tuned = Settings()                              // --set shadows=0,hud=1.4
        tuned.stored = Dictionary((arg("--set") ?? "").split(separator: ",").compactMap { p in let q = p.split(separator: "="); return q.count == 2 ? Double(q[1]).map { (String(q[0]), $0) } : nil }, uniquingKeysWith: { $1 })
        g.settings = tuned
        if args.contains("--help") { g.key(40, "k", down: true); g.update(1 / 60) }
        if let n = arg("--start").flatMap({ Int($0) }) { g.world.takeOff(from: n) }
        if args.contains("--atlas") { g.openAtlas() }
        if args.contains("--hangar") { g.openHangar() }
        let off = arg("--off") ?? ""                        // profiling: leave parts out
        if off.contains("shadow") { g.scene.rootNode.enumerateChildNodes { n, _ in n.light?.castsShadow = false } }
        g.scenery.root.enumerateChildNodes { n, _ in
            if (off.contains("cloud") && n.renderingOrder == 5) || (off.contains("woods") && n.geometry?.materials.first.map { m in g.scenery.forest.materials.contains { $0 === m } } == true) || (off.contains("grass") && n.geometry?.elements.first?.primitiveCount == Settings.mostBlades) { n.removeFromParentNode() }
        }
        if let v = arg("--shadow")?.split(separator: ",").map({ Double($0) ?? 0 }) {   // cascades, distance, samples, map size
            g.scene.rootNode.enumerateChildNodes { n, _ in
                guard let l = n.light, l.castsShadow else { return }
                l.shadowCascadeCount = Int(v[0]); l.maximumShadowDistance = v[1]; l.shadowSampleCount = Int(v[2]); l.shadowMapSize = CGSize(width: v[3], height: v[3])
            }
        }
        if off.contains("props") { g.scenery.root.enumerateChildNodes { n, _ in if (n.geometry?.elements.first?.primitiveCount ?? 0) > 3000 { n.castsShadow = false } } }
        if off.contains("ground") { g.scenery.ground.root.enumerateChildNodes { n, _ in n.castsShadow = false } }
        if off.contains("veil") { g.scenery.forest.veil = false }
        if off.contains("hdr") { g.camera.camera!.wantsHDR = false }
        FileHandle.standardError.write("load: \(Date().timeIntervalSince(launched)) s\n".data(using: .utf8)!)
        let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        r.scene = g.scene
        r.pointOfView = g.camera
        let keys = args.contains("--keys")     // drive it through the real key handler
        if !args.contains("--title"), !args.contains("--help"), !args.contains("--hangar"), !args.contains("--atlas"), !keys { g.demo = true; g.launch(onFoot: args.contains("--takeoff")) }
        // --at dx,height,dz,heading: start there, relative to the landing target
        if let v = arg("--at")?.split(separator: ",").map({ Float($0) ?? 0 }) {
            let p = g.world.lz + V3(v[0], 0, v[2])
            g.flight.pos = V3(p.x, g.world.ground(p) + v[1], p.z); g.flight.heading = v[3]
        }
        if let v = arg("--gap")?.split(separator: ",").map({ Float($0) ?? 0 }) {           // which, metres before it
            let q = g.world.gaps[Int(v[0])], d = q.dir
            g.flight.pos = q.pos + V3(-d.x * v[1], v[1] * 0.1, -d.y * v[1]); g.flight.heading = atan2(d.x, -d.y)
        }
        if let v = arg("--in")?.split(separator: ",").map({ Float($0) ?? 0 }) {            // thermal, metres above the ground, metres before the core
            let k = Int(v[0]), th = g.world.thermals[k], y = g.world.height(th.c.x, th.c.y) + v[1]; g.flight.time = min(g.world.air.prime(k), g.flight.dayLength * 0.5)
            let c = g.world.air.core(k, at: y, g.flight.time, g.flight.share).c
            g.flight.pos = V3(c.x, y, c.y + v[2]); g.flight.heading = 0
        }
        if let v = arg("--clock") { g.flight.time = Float(v)! * g.flight.dayLength }                  // share of the day already gone
        if let v = arg("--look")?.split(separator: ",").map({ Double($0) ?? 0 }) { g.dragLook(v[0] / 0.006, v[1] / 0.006) }   // radians right, up
        if let v = arg("--orbit")?.split(separator: ",").map({ Double($0) ?? 0 }) { g.swipe(v[0], v[1]); g.pinch(v[2]) }      // points right, down, and pinch
        if let p = arg("--settings") { g.openSettings(); g.hud.options.open(Int(p) ?? 0); g.hud.options.refresh(g.settings) }
        if args.contains("--gram") { g.hud.cycleGram(.full) }
        if args.contains("--fpv") { g.key(8, "c", down: true) }
        let total = Int((Double(arg("--time") ?? "10") ?? 10) * 60)
        if args.contains("--ears") { g.testInput = Input(ears: true) }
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
        if let v = arg("--zoom")?.split(separator: ",").map({ Float($0) ?? 0 }), v.count > 5 {      // from, to: metres right, up, back of the pilot; then the lens in degrees
            let q = simd_quatf(angle: -g.flight.heading, axis: V3(0, 1, 0))
            g.camera.simdPosition = g.flight.pos + q.act(V3(v[0], v[1], v[2])); g.camera.simdLook(at: g.flight.pos + q.act(V3(v[3], v[4], v[5])), up: V3(0, 1, 0), localFront: V3(0, 0, -1))
            g.camera.camera!.fieldOfView = CGFloat(v.count > 6 ? v[6] : 30)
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
            // Three pictures on their way, so the GPU never idles and keeps its clock. The whole pipeline counts.
            _ = tex
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false); d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
            let out = dev.makeTexture(descriptor: d)!, frame = Frame(dev), sem = DispatchSemaphore(value: 3), lock = NSLock()
            var times: [Double] = [], busy: [Double] = [], cpu = 0.0, last = 0.0
            let set = g.settings, share = set.share ?? (set.upscale ? 0.77 : 1)
            g.hud.size = CGSize(width: w / 2, height: h / 2)
            for i in 0..<200 {
                sem.wait()
                let from = CACurrentMediaTime()
                g.scenery.forest.update(g.camera.simdWorldPosition)
                frame.draw(g, into: out, share: share, samples: [1, 2, 4][set.edges], upscale: set.upscale, time: Double(total) / 60, hud: !args.contains("--nohud")) { cb in
                    cb.addCompletedHandler { c in lock.lock(); if i > 60 { times.append((c.gpuEndTime - last) * 1000); busy.append((c.gpuEndTime - c.gpuStartTime) * 1000) }; last = c.gpuEndTime; lock.unlock(); sem.signal() }
                }
                cpu += CACurrentMediaTime() - from
            }
            for _ in 0..<3 { sem.wait() }
            times.sort(); busy.sort()
            print(String(format: "gpu %.1f frame %.1f cpu %.1f", busy[busy.count / 10], times[times.count / 10], cpu / 200 * 1000))
            exit(0)
        }
        if args.contains("--report") { g.key(15, "r", down: true); g.update(1 / 60) }
        // The instruments are drawn on their own thread: give them a moment, then show the last picture
        if !args.contains("--nohud") { for _ in 0..<4 { usleep(120_000); g.hud.update(g.flight, now: g.hud.clock + 1, showFlight: g.showsFlight) } }
        // The same way the window draws it
        let dev = Look.device, d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        let shot = dev.makeTexture(descriptor: d)!, frame = Frame(dev), set = g.settings
        let share = arg("--share").flatMap { Double($0) }.map { CGFloat($0) } ?? set.share ?? 1            // whole by default: these pictures are small already
        g.hud.size = size
        for k in 0..<2 {
            let done = DispatchSemaphore(value: 0)
            frame.draw(g, into: shot, share: share, samples: [1, 2, 4][set.edges], upscale: set.upscale, time: Double(total + k) / 60, hud: !args.contains("--nohud")) { $0.addCompletedHandler { _ in done.signal() } }
            done.wait()
        }
        let W = shot.width, H = shot.height
        var px = [UInt8](repeating: 255, count: W * H * 4); shot.getBytes(&px, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        let img = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
    } else { return false }
    Canvas.finish()
    return true
}
