import Foundation
import simd

/// What the pilot wants. `turn` and `brake` alone fly the wing for you; with `hands` (left, right) and `lean` you do it yourself.
struct Input { var turn: Float = 0; var brake: Float = 0; var bar: Float = 0; var front = false; var hands: V2? = nil; var lean: Float? = nil; var ears = false }

enum Outcome { case perfect, rough, crash, splash, tree, rock, roof }

enum Event {
    case gap(Int, Int, Int)         // which, points, combo
    case lowPass(Int), acro(Int, Int), spin(Int), facePlanet, boost, refill, reserve
    case wingover(Int), stall, frontal, allGaps, dusk
    case down(Outcome)
    /// The wing did not come up properly and has to be laid out again: 0 shot over, 1 fell sideways, 2 dropped back.
    case aborted(Int)
    case liftoff(Int, Bool), touch(Bool), tumble, style(String, Int)
    case pylon(Int)
    /// One side of the wing folded: -1 left, 1 right.
    case tuck(Int)
    /// One half stalled and the wing turns flat around it.
    case spun(Int)
    /// The wing hangs open above the pilot and sinks without flying; one half flying around the other, and how many turns of it.
    case deepStall, helico(Int)
    /// A folded tip has caught in the lines (-1 left, 1 right), and has come free again.
    case cravat(Int), freed(Int)
    /// Barrel rolls: ready for one, flown (how many in a row, points), or fallen out of the top.
    case rollReady, barrel(Int, Int), rollFailed
}

/// One flight, start to touchdown. Knows nothing about rendering.
final class Flight {
    let perks: Perks
    var dayLength: Float { perks.day * world.day }
    var boosts = 0, boosting: Float = 0
    private var reserve = false

    // MARK: On foot
    /// Before lift-off the pilot pulls the wing up and runs; after touchdown they run it out and put the wing down.
    enum Phase { case launch, air, land }
    private(set) var phase = Phase.air
    /// Where the wing is: 0 lying behind, 1 overhead, beyond that falling in front. And how far it leans to one side.
    private(set) var wingUp: Float = 1, wingSide: Float = 0
    private(set) var run: Float = 0, stride: Float = 0, tries = 0
    private var wingRate: Float = 0, sideRate: Float = 0, peak: Float = 0, worst: Float = 0, reset: Float = 0, grace: Float = 0, barLock = false, footTime: Float = 0, quality = Outcome.perfect, bestUp: Float = 0
    /// Failed attempt: the wing is being laid out again.
    var layingOut: Bool { reset > 0 }
    var headwind: Float { max(0, -(wind.x * forward.x + wind.y * forward.z)) }

    // MARK: Air
    /// Share of the flying day that has gone.
    var share: Float { let s = world.weather.start; return s + (1 - s) * time / dayLength }
    /// The air at the wing, and the level wind that carries everything along.
    private(set) var airNow = Air.Parts(), wind = V2()
    private func feelAir(_ p: V3) { airNow = world.air.sample(p, time, share, boost: perks.thermal); wind = V2(airNow.total.x, airNow.total.z) }
    var launchPts = 0, stylePts = 0
    private(set) var lastPeak: Float = 0, lastLean: Float = 0

    private func swingWing(_ dt: Float, _ force: Float, _ damping: Float) {
        wingRate += (force - wingRate * damping) * dt
        wingUp = clamp(wingUp + wingRate * dt, 0, 1.7)
        if wingUp <= 0 { wingRate = max(wingRate, 0) }
    }
    private func walk(_ dt: Float) {
        pos += forward * run * dt
        pos.y = world.ground(pos) + 1.2
        stride += dt * (run > 0.2 ? 2.2 + run * 1.15 : 0)
        speed = run + headwind; vy = 0; gForce = 1; bank += (0 - bank) * min(1, dt * 6); dive = 0; path = -0.1; pitch = 0; pitchRate = 0; rollRate = 0
    }

    /// Hold the run key and the wing comes up and flies. Braking as it arrives and staying under it make the take-off clean.
    private func takeoff(_ dt: Float, _ i: Input) -> [Event] {
        feelAir(pos + V3(0, 4, 0))
        let b = brake, start = V2(world.launch.x, world.launch.z)
        if reset > 0 {
            reset -= dt
            wingUp = max(0, wingUp + (wingUp > 1 && reset > 0.9 ? 1.2 : -1.6) * dt); run = max(0, run - 6 * dt)
            walk(dt)
            if reset <= 0 {
                wingUp = 0; wingRate = 0; wingSide = 0; sideRate = 0; peak = 0; worst = 0; bestUp = 0; run = 0
                pos = V3(start.x, 0, start.y); heading = world.launchHeading; walk(0)
            }
            return []
        }
        footTime += dt
        let go = i.bar > 0, flow = min((run + headwind) / 4, 1.4)
        if go || wingUp > 0 {
            // Airflow carries the wing up and over; without it the cloth sinks back. The brakes stop it, or drag it down.
            var f: Float = (1.02 - wingUp) * 1.75 * flow - 0.7 * max(0, 1 - flow * 1.6)
            f -= b * (go ? 0.25 : wingUp < 0.55 ? 3.2 : 0.9)
            // A running pilot keeps up with the wing, so on its own it only swings a little too far.
            f -= 14 * max(0, wingUp - 1.12)
            swingWing(dt, f, 0.25 + (go ? 0.5 * smooth(0.6, 0.95, wingUp) : 0) + 7 * b * smooth(0.45, 0.75, wingUp))
        }
        let top: Float = go ? (wingUp < 0.75 ? 2.4 : 7.8 * (1 - 0.25 * b)) : 0
        run += clamp(top - run, -1.2 * dt, 1.9 * dt)         // letting go for a moment only costs a little speed
        if wingUp > 0.4 {
            // A wing overhead always wants to fall to one side: step under it.
            let puff = 0.5 * sin(footTime * 1.9 + Float(world.seed % 7)) + 0.4 * sin(footTime * 3.1 + Float(tries) * 2)
            // Every failed attempt makes the next one calmer.
            let calmer = 1 / (1 + 0.6 * Float(tries))
            sideRate += ((0.6 * wingSide + 0.55 * puff) * calmer - 2.4 * i.turn - 1.3 * sideRate) * dt
            wingSide += sideRate * dt
            heading += i.turn * 0.12 * dt
        }
        walk(dt)
        peak = max(peak, wingUp); bestUp = max(bestUp, wingUp); worst = max(worst, abs(wingSide))
        let gone = distance(V2(pos.x, pos.z), start)
        func fail(_ why: Int) -> [Event] { reset = 1.2; tries += 1; return [.aborted(why)] }
        if wingUp > 1.36 { return fail(0) }
        if abs(wingSide) > 0.95 { return fail(1) }
        if (bestUp > 0.75 && wingUp < 0.35) || gone > 82 { return fail(2) }
        let need: Float = 8.7 / sqrt(1 + 0.8 * min(b, 0.6))
        if wingUp > 0.82, wingUp < 1.22, run + headwind > need || (gone > 40 && run > 4) {
            phase = .air; grace = 4; barLock = true
            speed = max(run + headwind, (perks.mini ? 0.72 : 0.87) * perks.trim); path = 0.02; pos.y += 0.25; bank = wingSide * 0.35; pitch = (wingUp - 1) * 0.6
            let clean = tries == 0 && peak < 1.15 && worst < 0.45
            launchPts = clean ? 200 : tries == 0 ? 100 : 30
            lastPeak = peak; lastLean = worst; wingUp = 1; wingSide = 0
            return [.liftoff(launchPts, clean)]
        }
        return []
    }

    private func beginRun(_ o: Outcome, _ flat: Float, _ ev: inout [Event]) {
        phase = .land; quality = o; run = flat; wingUp = 1 + clamp(pitch, -0.3, 0.3); wingRate = 0.25; wingSide = bank * 0.6; footTime = 0; barLock = true
        lzDistance = distance(V2(pos.x, pos.z), V2(world.lz.x, world.lz.z))
        endLowPass(&ev)
        func award(_ s: String, _ p: Int) { stylePts += p; ev.append(.style(s, p)) }
        ev.append(.touch(o == .perfect))
        if o == .perfect, flat < 4.6 { award("Tiptoe touchdown", 100) }
        if headwind > 0.6 * length(wind), length(wind) > 0.6 { award("Into the wind", 75) }
    }
    /// Run off the speed that is left, and drop the wing behind you with the brakes.
    private func rollout(_ dt: Float, _ i: Input) -> [Event] {
        var ev: [Event] = []
        footTime += dt
        feelAir(pos + V3(0, 4, 0))
        let b = brake, legs = i.bar > 0, flow = min((run + headwind) / 4, 1.4)
        // Fast, with neither legs nor brakes: that ends on the knees.
        if quality == .perfect, run > 4.7, !legs, b < 0.35, footTime > 0.5 { quality = .rough; wingRate += 0.8; ev.append(.tumble) }
        run = max(0, run - (legs ? 1.7 : 2.3) * dt - 3.0 * b * dt)
        let fall: Float = (wingUp > 1 ? 1.5 : -1.5) * max(0, 1 - flow)
        swingWing(dt, (1.02 - wingUp) * 2.2 * flow * (1 - b) + 0.55 * (1 - b) + fall * (1 - 0.5 * b) - 3.0 * b, 1.0)
        wingSide *= 1 - min(1, dt)
        walk(dt)
        if world.height(pos.x, pos.z) < 0 { touchdown(.splash, &ev); return ev }
        if run < 0.25, wingUp < 0.25 || wingUp > 1.6 || footTime > 6 {
            if wingUp < 0.5 { stylePts += 100; ev.append(.style("Wing under control", 100)) }
            touchdown(quality, &ev)
        }
        return ev
    }

    let world: World
    var gaps: [Gap]
    var pos: V3, heading: Float
    var bank: Float = 0, speed: Float = 10.8, vy: Float = 0
    /// Where the pilot's hands and feet are: 0 hands up, 1 fully pulled (or bar fully pushed).
    private(set) var brakeL: Float = 0, brakeR: Float = 0, bar: Float = 0, weight: Float = 0
    var brake: Float { min(brakeL, brakeR) }
    /// Path angle (climbing is positive), roll rate, and the wing's swing ahead of (+) or behind the pilot.
    private(set) var path: Float = -0.103, rollRate: Float = 0, pitch: Float = 0
    private var pitchRate: Float = 0, liftNow: Float = 1, rise: Float = 0
    private(set) var gForce: Float = 1, turns = 0
    /// How far the flight path points below a normal glide.
    var nose: Float { -path - 0.1 }
    /// How far the glider itself points down. A wing that is not flying drops flat, with the pilot upright below it.
    private(set) var dive: Float = 0
    /// 0 in normal flight, 1 in a fully engaged spiral.
    var spiral: Float { rolling != 0 ? 0 : smooth(0.85, 1.3, abs(bank)) * smooth(0.3, 0.75, -path) }
    private var spins: Float = 0, faced = false, peakSide: Float = 0, peakTime: Float = -100, overs = 0
    var time: Float = 0
    /// How far the wing has stalled, and how far its front has folded under: 0 flying, 1 completely.
    private(set) var stall: Float = 0, fold: Float = 0
    private var stalled = false, shut: Float = 0, calm: Float = 0
    /// How hard a spiral has been wound up: grows while the inner brake stays deep.
    private(set) var tight: Float = 0
    // MARK: Left and right
    /// Load on each riser as a share of the pilot's weight on it in level flight, how slack its lines are, and how much of
    /// that side of the wing has folded under.
    private(set) var loadL: Float = 1, loadR: Float = 1, slackL: Float = 0, slackR: Float = 0, tuckL: Float = 0, tuckR: Float = 0
    private(set) var canopy = Canopy()
    /// Big ears: 0 open, 1 both tips folded in.
    private(set) var ears: Float = 0
    private var deep: Float = 1, folding = false
    /// Which half has stopped flying in a spin (-1 left, 1 right, 0 none), and how far that has gone.
    private(set) var spin: Float = 0
    private var half: Float = 0, slow: Float = 0
    /// Deep stall: 0 flying, 1 sinking under an open wing that no longer flies.
    private(set) var mush: Float = 0
    private(set) var mushing = false, helicos = 0
    private var parked: Float = 0, around: Float = 0
    /// The nose points a little beside the flight path, and the pilot swings sideways below the wing. Radians.
    private(set) var slip: Float = 0, sway: Float = 0
    private var swayRate: Float = 0, slipRate: Float = 0
    /// Going over the top: -1 left, 1 right, 0 not.
    private(set) var rolling: Float = 0
    private(set) var rolls = 0
    private var lastRoll: Float = -100
    private var told: Float = -100
    /// The bank as the eye sees it: the same after a full turn, so views never jump when a roll is complete.
    var lean: Float { atan2(sin(bank), max(cos(bank), 0.36)) }

    /// Height needed to get out of the current dive.
    var pullOut: Float { spiral > 0.4 ? max(0, -vy) * 3 : 0 }
    private var brakeHold: Float = 0
    private var combo = 0, lastGap: Float = -100
    private var lowRun: Float = 0, duskSaid = false

    var gapPts = 0, lowPts = 0, acroPts = 0, landingPts = 0, sweepPts = 0
    var maxAlt: Float = 0, climbed: Float = 0
    var outcome: Outcome?
    var lzDistance: Float = 0

    @inline(never) init(_ w: World, _ perks: Perks = Perks(), onFoot: Bool = false) {
        world = w
        self.perks = perks
        boosts = perks.maxBoosts
        reserve = perks.has("p4")
        gaps = w.gaps
        pos = w.launch
        heading = w.launchHeading
        maxAlt = pos.y
        speed = perks.trim
        if onFoot { phase = .launch; wingUp = 0; walk(0); maxAlt = pos.y }
    }

    /// Keys pull the brakes progressively, like arms do.
    private func moveHands(_ dt: Float, _ i: Input) {
        var l = i.brake, r = i.brake
        if i.turn != 0 {
            let a = abs(i.turn)
            // Turn alone: a clean circle. Turn + brake: deep inner hand, outer hand up.
            // Close to the ground that becomes a flare you can still steer.
            let inner = i.brake > 0 ? 1 : 0.4 * a, outer = i.brake > 0 ? (agl < 45 ? 0.72 : 0.1) : Float(0)
            (l, r) = i.turn < 0 ? (inner, outer) : (outer, inner)
        }
        if let h = i.hands { l = h.x; r = h.y }
        // The hands that hold the ears in cannot brake much
        if ears > 0.25 { l = min(l, 0.22); r = min(r, 0.22) }
        func slew(_ x: Float, _ to: Float, _ up: Float, _ down: Float) -> Float { to > x ? min(to, x + up * dt) : max(to, x - down * dt) }
        let quick: Float = i.hands != nil ? 6 : phase == .air ? 2.6 : 3.2
        brakeL = slew(brakeL, l, quick, 4.5)
        brakeR = slew(brakeR, r, quick, 4.5)
        bar = slew(bar, i.bar * (1 - i.brake), 0.8, 1.6)
        weight += ((i.lean ?? i.turn) - weight) * min(1, dt * 8)
    }

    var forward: V3 { V3(sin(heading), 0, -cos(heading)) }
    var agl: Float { pos.y - world.ground(pos) }
    var dayLeft: Float { max(0, dayLength - time) }
    var thermalPower: Float { 1 - smooth(0.78, 1, time / dayLength) }
    var passed: Int { gaps.filter { $0.done && !$0.fallen }.count }
    var subtotal: Int { gapPts + lowPts + acroPts + landingPts + sweepPts + launchPts + stylePts }
    var crashed: Bool { outcome == .crash || outcome == .splash || outcome == .tree || outcome == .rock || outcome == .roof }
    var total: Int { crashed ? subtotal / 2 : subtotal }
    var lowPassing: Bool { lowRun > 0.6 }

    /// The pilot, the middle of the wing and both wing tips can knock a pylon over.
    private var touchedPylon: Int? {
        guard world.gaps.contains(where: { distance_squared(V2($0.pos.x, $0.pos.z), V2(pos.x, pos.z)) < 6400 }) else { return nil }
        let right = V3(-forward.z, 0, forward.x), up = V3(0, cos(bank), 0) + right * sin(bank), span = right * cos(bank) - V3(0, sin(bank), 0)
        for q in [pos] + ([-5, 0, 5] as [Float]).map({ pos + up * (perks.mini ? 6.3 : 7.5) + span * $0 * (perks.mini ? 0.76 : 1) }) { if let i = world.pylon(at: q, margin: 0.4), !gaps[i].fallen { return i } }
        return nil
    }
    /// The gap most worth pointing out: close, and roughly ahead.
    var nextGap: Int? {
        func cost(_ g: Gap) -> Float {
            let d = V2(g.pos.x - pos.x, g.pos.z - pos.z)
            return length(d) + abs(remainder(atan2(d.x, -d.y) - heading, 2 * .pi)) * 160 + max(0, g.pos.y - pos.y) * 4
        }
        return gaps.indices.filter { !gaps[$0].done }.min { cost(gaps[$0]) < cost(gaps[$1]) }
    }

    /// Fires a bottle if one is left.
    func boost() -> [Event] {
        guard phase == .air, boosts > 0, boosting <= 0, stall < 0.2, fold < 0.2, outcome == nil else { return [] }
        boosts -= 1
        boosting = perks.boostTime
        return [.boost]
    }

    /// Everything worth telling about this flight.
    private(set) var log = FlightLog()
    func step(_ dt: Float, _ raw: Input) -> [Event] {
        let ev = advance(dt, raw)
        log.note(self, ev, dt)
        return ev
    }
    @inline(never) private func advance(_ dt: Float, _ raw: Input) -> [Event] {
        guard outcome == nil else { return [] }
        var ev: [Event] = []
        var inp = raw
        if phase != .air {
            var h = raw
            if phase == .land, barLock { if raw.bar == 0 { barLock = false } }
            h.turn = 0
            moveHands(dt, h)
            weight += (raw.turn - weight) * min(1, dt * 5)
            return phase == .launch ? takeoff(dt, raw) : rollout(dt, raw)
        }
        time += dt
        // The key that made you run is also the speed bar: it waits until you let go once.
        if barLock { if raw.bar == 0 { barLock = false } else { inp.bar = 0 } }
        grace = max(0, grace - dt)

        // Edge of the valley: a gentle hand turns you back.
        let r = world.real == nil ? length(V2(pos.x, pos.z)) : max(abs(pos.x), abs(pos.z))
        if r > world.edge {
            let home = atan2(-pos.x, pos.z)
            inp.turn = clamp(remainder(home - heading, 2 * .pi) * 2, -1, 1); inp.hands = nil; inp.lean = nil
        }

        moveHands(dt, inp)
        let low = agl

        // Big ears: both tips folded in by hand. Less wing and more drag bring you down without a turn; you steer by leaning.
        let pulled = inp.ears && stall < 0.1 && fold < 0.2 && rolling == 0 && spiral < 0.4
        ears = clamp(ears + (pulled ? 0.9 : -0.55 - 1.2 * brake) * dt, 0, 1)

        // Both brakes deep for too long stall the wing, except in a landing flare. It drops behind the pilot and stays
        // stalled, a flapping horseshoe, until the hands go up; then it dives forward to pick up speed again.
        brakeHold = brake > 0.9 && low > 12 ? brakeHold + dt : max(0, brakeHold - dt * 2)
        if brakeHold > perks.stallTime, !stalled, fold < 0.3 { stalled = true; brakeHold = 0; pitchRate -= 2.6; ev.append(.stall) }
        let deepHand = max(brakeL, brakeR), highHand = min(brakeL, brakeR)
        if stalled, stall > 0.6, deepHand < 0.92, deepHand > 0.45, highHand > 0.12 {
            // Hands part of the way up: the wing opens again overhead, but does not fly
            stalled = false; mushing = true; pitchRate += 0.9; calm = 0; ev.append(.deepStall)
        } else if stalled, brake < 0.45, stall > 0.9 { stalled = false; pitchRate += 3.0; calm = 0 }
        // Or straight from very slow flight, if the hands stay just short of the stall
        parked = !stalled && !mushing && brake > 0.6 && brake < 0.9 && speed < perks.trim * 0.74 && low > 30 && rolling == 0 && fold < 0.1 ? parked + dt : 0
        if parked > 1.1 { parked = 0; mushing = true; ev.append(.deepStall) }
        if mushing {
            if rolling != 0 || low < 6 { mushing = false }
            else if deepHand < 0.45 { mushing = false; calm = 0; pitchRate += 3.0 * 0.8 * mush }      // both hands up: it shoots forward to fly again
            else if highHand < 0.10, spin != 0 { mushing = false; calm = 0; rollRate += spin * 1.4; pitchRate += 1.2 }      // outer hand too high: it dives out of the turn
        }
        mush += ((mushing ? 1 : 0) - mush) * min(1, dt * (mushing ? 2.4 : 1.8))
        stall = clamp(stall + (stalled ? 3 : -1.1) * dt, 0, 1)

        // The front folds under when the airflow meets it from above: a surge nobody stops with the brakes,
        // sinking air at full speed bar, or the pilot pulling down the A risers. It reopens by itself, sooner with some brake.
        let right0 = V3(-forward.z, 0, forward.x), up0 = V3(0, cos(bank), 0) + right0 * sin(bank), span0 = right0 * cos(bank) - V3(0, sin(bank), 0), wing0 = pos + up0 * (perks.mini ? 6.3 : 7.5)
        let was0 = wind
        feelAir(wing0)
        // Every slice of the wing flies in its own air: five looks at it from tip to tip.
        let reach: Float = perks.mini ? 3.4 : 4.6
        func lift(_ at: Float) -> Float { world.air.sample(wing0 + span0 * reach * at, time, share, boost: perks.thermal).total.y }
        let mid = airNow.total.y, gust = rise - mid
        calm += dt
        let firm = low > 25 && rolling == 0 && spiral < 0.2 && stall < 0.1 && fold < 0.1 && spin == 0 && mush < 0.1 && calm > 4
        let flat0 = pow(10.8 / min(perks.topSpeed, perks.trim + perks.barSpeed * bar), 2) * pow(perks.trim / 10.8, 2)
        if let side = canopy.step(dt, air: SIMD8(lift(-1), lift(-0.5), mid, lift(0.5), lift(1), 0, 0, 0), speed: speed, lean: flat0 * perks.firm * (1 + 0.45 * ears), brakes: V2(brakeL, brakeR), roll: rollRate, pitchRate: pitchRate, half: reach, may: firm) { calm = 0; ev.append(.tuck(side)) }
        let shaken = 0.35 + 0.65 * smooth(4, 35, low), lopsided = clamp(canopy.uneven * 0.82, -5, 5) * shaken, tucked = canopy.lost      // gusts die down near the ground
        // One A riser pulled down: that side folds, a good half of it
        if inp.front, abs(inp.lean ?? inp.turn) > 0.5, fold < 0.1, stall < 0.1, rolling == 0, low > 15 {
            let side = (inp.lean ?? inp.turn) < 0 ? -1 : 1
            if canopy.pull(side, from: 0.42) { calm = 0; ev.append(.tuck(side)) }
        }
        for e in canopy.news { ev.append(e > 0 ? .cravat(e == 1 ? -1 : 1) : .freed(e == -1 ? -1 : 1)) }
        tuckL = max(min(canopy.lostL * 1.5, 1), ears * 0.55); tuckR = max(min(canopy.lostR * 1.5, 1), ears * 0.55)

        // Slow, with one hand still deep: that half stops flying and the wing turns flat around it, until the hand goes up.
        let hang: Float = brakeL > 0.8 && brakeR < 0.6 ? -1 : brakeR > 0.8 && brakeL < 0.6 ? 1 : 0
        if mushing {
            // One hand deep, the other a little higher: that half flies round the other, flat, like a rotor
            let want: Float = deepHand > 0.62 && highHand < 0.52 && deepHand - highHand > 0.28 ? (brakeL > brakeR ? -1 : 1) : 0
            if want != spin { spin = want; around = 0; helicos = 0 }
        } else if spin == 0 {
            slow = hang != 0 && speed < 7.7 && abs(bank) < 0.6 && low > 40 && rolling == 0 && stall < 0.1 && fold < 0.1 ? slow + dt : 0
            if slow > 0.35 { spin = hang; slow = 0; ev.append(.spun(hang < 0 ? -1 : 1)) }
        } else if (spin < 0 ? brakeL : brakeR) < 0.35 || rolling != 0 || low < 8 {
            pitchRate += 1.1; rollRate += spin * 0.5; spin = 0; calm = 0                       // it catches the air again and shoots ahead
        }
        half += (spin - half) * min(1, dt * (mushing ? 1.6 : 3))
        if shut <= 0, fold < 0.2, !stalled, mush < 0.35, calm > 0.4,
           (inp.front && abs(inp.lean ?? inp.turn) <= 0.5) || (pitch > (perks.mini ? 0.82 : 0.6 * sqrt(perks.firm)) && pitchRate > 0 && brake < 0.2 && spiral < 0.5 && rolling == 0) || (bar > 0.85 && gust > 1.25 * perks.firm * max(speed / 14, 1) && low > 25 && spiral < 0.1 && calm > 6 && tucked < 0.05) {
            // By hand it goes all the way; a surge or a hole in the air takes as much of the nose as it is strong
            deep = inp.front ? 1 : clamp(0.55 + max(pitch - 0.64, 0) * 1.6 + max(gust - 1.25, 0) * 0.2, 0.55, 1)
            shut = 0.5 + 0.4 * deep; calm = 0; pitchRate -= 1.6 * deep; folding = true; ev.append(.frontal)
        }
        shut = inp.front && shut > 0 && abs(inp.lean ?? inp.turn) <= 0.5 ? max(shut, 0.25) : max(0, shut - dt * (brake > 0.15 && brake < 0.7 ? 1.6 : 1))
        if shut > 0 { fold = min(fold + 4.5 * dt, max(deep, fold)) } else { fold = max(0, fold - (1.3 + 1.2 * min(brake, 0.5)) * dt) }
        if folding, shut <= 0 {
            // It snaps open and shoots ahead, one side a moment before the other if the air or the bank is uneven
            folding = false
            pitchRate += 1.1 * deep * (1 - 0.6 * min(brake, 0.6))
            rollRate += clamp(-0.10 * lopsided + 0.5 * bank, -0.6, 0.6) * deep
        }
        boosting = max(0, boosting - dt)
        let push = boosting > 0 ? perks.boostPower * min(1, boosting * 3) : 0

        // Forces, as multiples of the pilot's weight at 10.8 m/s. The wing always seeks the speed its lift can carry:
        // the bar lowers the angle of attack (less lift, so faster), the brakes raise it.
        let g: Float = 9.81, q = pow(speed / 10.8, 2), diff = brakeR - brakeL, one = abs(diff), e = spiral
        let free = min(perks.topSpeed, perks.trim + perks.barSpeed * bar + 4 * push)
        var cl = pow(10.8 / free, 2)
        let glide = lerp(9.7, 6.4 + (perks.barDrag < 1 ? 1.2 : 0), bar) / (perks.mini ? 1 - (1 - perks.sink) * 0.25 : perks.sink) * perks.reach
        var cd = cl / glide
        cl *= 1 + 1.75 * pow(brake, 1.3) + 0.3 * one
        cd += 0.42 * brake * brake + 0.05 * one * one + 0.035 * e
        cl *= lerp(1, 0.62, e)                                          // nose-down in a spiral: fast and flat to the wind
        cd *= pow(clamp(gForce, 1, 1.6), perks.turnLoss - 0.7)          // price of turning tightly
        cl *= 1 - 0.2 * clamp(pitch, -0.4, 0.4) + 1.4 * clamp(-pitch - 0.35, 0, 0.4)      // a wing shooting ahead bites less, one hanging far behind much more
        if perks.mini { cd *= 1 - 0.7 * smooth(1.15, 2, gForce) }
        // Wound up: the wing dives nose down, so drag falls and speed and G build together.
        tight = clamp(tight + (e > 0.5 && one > 0.75 ? 0.22 : -0.6) * dt, 0, 1)
        cl *= lerp(1, 1.12, tight * e)
        cd = lerp(cd, min(cd, perks.mini ? 0.075 : 0.125), tight * e)
        cl = lerp(cl, 0.22, stall); cd = lerp(cd, 1.15, stall)
        cl = lerp(cl, 0.50 + 0.25 * abs(half), mush); cd = lerp(cd, 2.5 - 0.3 * abs(half), mush)
        cl *= 1 - 0.85 * fold; cd += 0.55 * fold
        cl *= 1 - 0.75 * tucked; cd += 0.17 * tucked
        cl *= 1 - 0.30 * abs(half) * (1 - mush); cd += 0.22 * abs(half) * (1 - mush)
        cl *= 1 - 0.22 * ears; cd += 0.075 * ears
        cl *= 1 - clamp(gust, -4, 4) * 0.055 * shaken * (1 - e)                  // a gust from below loads the wing, a hole unloads it
        liftNow += (cl - liftNow) * min(1, dt * 7)                      // the airflow needs a moment to follow the hands
        let lift = min(liftNow * q, lerp(4.6, 5.6, smooth(0.7, 1.2, abs(bank))))

        // Along the path: gravity pulls, drag holds back. Across it: lift bends the path up and around.
        let accel = -g * (cd * q + sin(path))
        let steady = -atan(cd / max(liftNow, 0.1) / max(cos(bank), 0.3))
        // Body and wing are heavy: when the wind along the way changes, the airspeed feels it first.
        speed = clamp(speed + accel * dt - dot(wind - was0, V2(forward.x, forward.z)) * 0.55, 2, perks.mini ? 44 : 36)
        path += (g * (lift * cos(bank) - cos(path)) / max(speed, 4) + (steady - path) * (lerp(1.2, 0.6, smooth(0.15, 0.5, abs(steady - path))) + 2 * max(mush, stall)) * (1 - e) * (rolling != 0 ? 0.2 : 1)) * dt
        path = clamp(path, -1.35, 0.75)
        dive += (nose * (1 - 0.92 * max(stall, fold, mush)) - dive) * min(1, dt * 6)
        gForce += (lift - gForce) * min(1, dt * 12)

        // Roll, one equation from level flight to right over the top. The brakes push with the square of the airspeed, the wing's own
        // width holds back with the airspeed, and the pilot hanging on the lines swings it all like a pendulum. Short lines
        // and a short wing (the mini) make everything quicker. In a settled steep turn the load lies along the lines, so little pulls it level.
        let quick = min(perks.roll / 2.2, 2.2), airflow = clamp(speed / (perks.mini ? perks.trim : 10.8), 0.4, 2.6), over = lerp(1.3, acos(clamp(0.42 / max(lift, 1), 0, 1)) - 0.08, tight * e), before = rollRate
        let settled: Float = rolling != 0 ? 0 : 0.55 * smooth(0.75, 1.25, abs(bank))
        // Calm in gentle turns; free to swing once it leans steeply, rolls fast or a hand is pulled deep
        let damped = lerp(1.2 + 0.8 * (1 - smooth(12, 40, low)), 1.1, max(smooth(0.35, 0.95, abs(bank)), smooth(0.7, 1.3, abs(rollRate) / quick), smooth(0.45, 0.85, one)))
        let hands = (4.7 * (brakeR * canopy.grip(1) - brakeL * canopy.grip(-1)) * (1 - 0.75 * abs(half)) * (1 - 0.85 * mush) + (1.6 * (1 - 0.75 * smooth(0, 0.4, one)) + 0.3 * ears + 0.6 * tucked) * weight) * min(q * perks.bite, 3) * (1 - 0.8 * max(stall, fold))
        // A fold left alone winds itself up: the faster it flies, the harder the open side drives the turn. Lean away and brake the open side.
        let drive = clamp(q / pow(perks.trim / 10.8, 2), 0.5, 2.4)
        var torque = 0.7 * quick * quick * (hands - 5 * (1 - settled) * sin(bank) - 0.42 * lopsided * (1 - 0.7 * e) + 3.6 * canopy.pull * drive + (1.6 - 0.5 * mush) * half) - damped * quick * airflow * (1 - 0.6 * tucked) * rollRate
        let side: Float = bank < 0 ? -1 : 1, beyond = abs(bank) - over
        if rolling == 0, beyond > 0 {
            if rollRate * side > (perks.mini ? 2.0 : 1.6) * quick, tight < 0.2, low > 70, stall < 0.1, fold < 0.1, abs(bank) < 1.6 {
                rolling = side                                          // too much swing to hold: it goes over
                if time - lastRoll > 3 { rolls = 0 }
            } else { torque -= side * min(60 * beyond, 18) * quick * quick + 9 * quick * rollRate }      // the load of the turn catches it: a spiral
        }
        rollRate += torque * dt
        bank += rollRate * dt
        // Leaning in with this much roll, holding on will carry it over
        if rolling == 0, bank * rollRate > 0, abs(rollRate) > 1.95 * quick, one > 0.5, diff * rollRate > 0, low > 90, time - told > 4 { told = time; ev.append(.rollReady) }
        if rolling != 0 {
            let on = rollRate * rolling, at = bank * rolling
            if at >= 2 * .pi {
                bank -= 2 * .pi * rolling; rolling = 0; rolls += 1; lastRoll = time; pitchRate += 0.7; peakSide = 0; overs = 0
                let p = 250 * rolls * (perks.has("p3") ? 2 : 1)
                acroPts += p; ev.append(.barrel(rolls, p))
            } else if at > 1.9, at < 4.2, on < 0.9 * quick || lift + 0.05 * rollRate * rollRate < 0.35 {
                // Not enough swing: it hangs on its back, the lines go slack and the wing drops into them.
                bank = remainder(bank, 2 * .pi); rolling = 0; rollRate *= 0.3; shut = 0.9; calm = 0; pitchRate -= 1.0; peakSide = 0; overs = 0
                ev.append(.rollFailed)
            } else if at < 1.9, on < 0.9 * quick { rolling = 0 }              // too slow: it stays on its side and tips into a spiral
        }
        // The pilot is slower to follow than the wing, then swings through.
        swayRate += (-(rollRate - before) / max(dt, 1e-4) * 0.30 / quick - 14 * sway - 3.0 * swayRate) * dt
        sway = clamp(sway + swayRate * dt, -0.6, 0.6)
        // Pulling a brake first drags that side back; the turn follows.
        // Yaw is a spring too: the wing weathervanes back into its airflow, swings past, and settles.
        let aside = clamp(-0.10 * diff * (1 - smooth(0, 0.5, abs(bank))) + 0.05 * rollRate + 0.30 * canopy.pull + 0.35 * half * (1 - mush) - 0.012 * lopsided, -0.45, 0.45)
        slipRate += (26 * airflow * airflow * (aside - slip) - 5.2 * airflow * slipRate) * dt
        slip = clamp(slip + slipRate * dt, -0.6, 0.6)
        // Weight on the risers: the inside of the turn, the braked side and the side in rising air carry more.
        let tilt = clamp(0.34 * weight + 0.20 * diff + 0.07 * lopsided - 0.45 * canopy.pull, -0.9, 0.9), carried = max(gForce * (1 - max(stall, fold)), 0)
        loadL += (carried * (1 - tilt) * (1 - 0.7 * tuckL) - loadL) * min(1, dt * 9); loadR += (carried * (1 + tilt) * (1 - 0.7 * tuckR) - loadR) * min(1, dt * 9)
        slackL = clamp((0.42 - loadL) * 2.2, 0, 1); slackR = clamp((0.42 - loadR) * 2.2, 0, 1)

        // Pitch: the pilot is a pendulum under the wing. Braking swings the body forward, releasing lets the wing surge.
        pitchRate += (accel / 6.5 * 1.7 - g * gForce / 6.5 * 1.15 * pitch - (1.1 + (pitchRate > 0 ? 9 * brake * smooth(-0.1, 0.2, pitch) : 0)) * pitchRate - 2.5 * max(stall, fold, mush) * pitch - 2.2 * mush * pitchRate + 0.22 * clamp(gust, -4, 4) * shaken * (1 - e)) * dt
        pitch = clamp(pitch + pitchRate * dt, -1.1, 1.1)

        let rate = g * lift * sin(bank) / (max(speed, 5) * max(cos(path), 0.72)) * (e > 0.3 ? 1 : perks.turn)
        let rotor = 3.7 * sqrt(clamp(perks.roll / 2.2, 0.8, 2))
        heading += (rate * (1 - 0.9 * mush) + 0.55 * canopy.pull * drive + lerp(2.5, rotor, mush) * half) * dt
        if mushing, abs(half) > 0.7 {
            around += rotor * abs(half) * dt / (2 * .pi)
            if Int(around) > helicos { helicos = Int(around); acroPts += 80 * (perks.has("p3") ? 2 : 1); ev.append(.helico(helicos)) }
        }
        let flat = speed * cos(path)
        if e > 0.3 {
            spins += abs(rate) * dt / (2 * .pi)
            if !faced, e > 0.93 { faced = true; ev.append(.facePlanet) }
            if Int(spins) > turns { turns = Int(spins); ev.append(.spin(turns)) }
        } else if e < 0.1, turns > 0 || spins > 0 {
            if turns > 0 { let p = turns * (perks.has("p3") ? 120 : 60); acroPts += p; ev.append(.acro(p, turns)) }
            turns = 0; spins = 0; faced = false
        }
        // Wingovers: swing past 60 degrees on one side, then past it on the other.
        if abs(bank) > 1.05, spins < 0.4, stall <= 0, rolling == 0 {
            let side: Float = bank < 0 ? -1 : 1
            if side != peakSide {
                if peakSide != 0, time - peakTime < 5 {
                    overs = min(overs + 1, 4)
                    let p = overs * (perks.has("p3") ? 40 : 20)
                    acroPts += p; ev.append(.wingover(p))
                }
                peakSide = side
            }
            peakTime = time
        } else if time - peakTime > 5 { peakSide = 0; overs = 0 }

        let rising = airNow.total.y * (1 - 0.7 * e) + 9 * push
        rise += (rising - rise) * min(1, dt * 4)
        vy = speed * sin(path) + rise

        let vel = V3(forward.x * flat + wind.x, vy, forward.z * flat + wind.y)
        let was = pos
        pos += vel * dt
        if vy > 0 { climbed += vy * dt }
        maxAlt = max(maxAlt, pos.y)

        for i in gaps.indices where !gaps[i].done && gaps[i].crossed(was, pos, over: perks.over) {
            gaps[i].done = true
            combo = time - lastGap < 40 ? min(combo + 1, 5) : 1
            lastGap = time
            let pts = (gaps[i].gold ? 300 : 120) * combo
            gapPts += pts
            ev.append(.gap(i, pts, combo))
            if perks.has("b3"), passed % 3 == 0, boosts < perks.maxBoosts { boosts += 1; ev.append(.refill) }
            if gaps.allSatisfy({ $0.done && !$0.fallen }) { sweepPts = 1500; ev.append(.allGaps) }
        }

        if let i = touchedPylon {
            // Only air and cloth: it falls over, and the gate is gone.
            if !gaps[i].done { gaps[i].fallen = true; gaps[i].done = true; combo = 0; ev.append(.pylon(i)); rollRate += bank > 0 ? 0.5 : -0.5 }
        }
        // A wing tip that brushes the slope is pushed back out, and swings the pilot away from it.
        if grace <= 0 {
            let right = V3(-forward.z, 0, forward.x), up = V3(0, cos(bank), 0) + right * sin(bank), span = right * cos(bank) - V3(0, sin(bank), 0)
            for s: Float in [-1, 1] {
                let tip = pos + up * (perks.mini ? 5 : 6) + span * s * (perks.mini ? 3.6 : 4.8), deep = world.ground(tip) + 0.4 - tip.y
                if deep > 0 { rollRate -= s * min(deep, 2) * 5 * dt; pos -= right * s * min(deep, 2) * 3 * dt }
            }
        }
        let h = agl
        if h < 20, speed > 9, time > 8 {
            lowRun += dt
        } else if lowRun > 0 {
            endLowPass(&ev)
        }
        if !duskSaid, time > dayLength * 0.78 { duskSaid = true; ev.append(.dusk) }

        if world.hitsTree(pos) {
            touchdown(.tree, &ev)
        } else if h < 60, let top = world.roof(V2(pos.x, pos.z)), pos.y - 1.1 < top {
            // Onto the roof, or into a wall
            touchdown(pos.y > top - 2 ? .roof : .crash, &ev)
        } else if h < 1.2, grace > 0 {
            // Feet still brushing the grass on the way out
            pos.y = world.ground(pos) + 1.2
            path = max(path, -0.05)
        } else if h < 1.2 {
            if world.height(pos.x, pos.z) < 0 {
                touchdown(.splash, &ev)
            } else {
                let vn = dot(vel, world.normal(pos.x, pos.z))
                let s = perks.soft
                if vn < -5 * s || abs(bank) > 0.75 * s || speed > 15.5 * s { touchdown(.crash, &ev) }
                else { beginRun(vn < -2.6 * s || speed > 9.2 * s || abs(bank) > 0.4 * s ? .rough : .perfect, length(V2(vel.x, vel.z)), &ev) }
            }
            pos.y = world.ground(pos) + 1.2
        }
        return ev
    }

    private func endLowPass(_ ev: inout [Event]) {
        if lowRun > 0.6 {
            let p = min(500, Int(lowRun * 35))
            lowPts += p
            ev.append(.lowPass(p))
        }
        lowRun = 0
    }

    private func touchdown(_ hit: Outcome, _ ev: inout [Event]) {
        var o = hit
        if reserve, o == .crash || o == .tree || o == .rock || o == .roof { reserve = false; o = .rough; ev.append(.reserve) }
        endLowPass(&ev)
        outcome = o
        if phase != .land { lzDistance = distance(V2(pos.x, pos.z), V2(world.lz.x, world.lz.z)) }
        if o == .perfect || o == .rough {
            let precision = 1200 * max(0, 1 - lzDistance / 150)
            landingPts = Int((precision + 200) * (o == .perfect ? 1 : 0.5))
        }
        ev.append(.down(o))
    }
}

/// Simple autopilot: flies the title-screen demo and the balance simulation.
struct Bot {
    /// The thermal worth flying to: near, and still alive where the pilot is.
    private func pick(_ f: Flight) -> Int? {
        let p = V2(f.pos.x, f.pos.z)
        return f.world.thermals.indices.map { i -> (Int, Float) in let k = f.world.air.core(i, at: f.pos.y + 20, f.time, f.share); return (i, distance(k.c, p) + (k.power < 0.35 ? 1500 : 0)) }.min { $0.1 < $1.1 }?.0
    }
    private var climbing: Int?, landing = false, upWas: Float = 0
    private var goal: (gap: Int, dir: V2, lined: Bool)?, given: Set<Int> = [], since: Float = 0, patience: Float = 0
    var log: ((String) -> Void)?

    /// A pilot who feels the wing lean leads it: less hand while it is already rolling that way.
    @inline(never) mutating func input(_ f: Flight) -> Input {
        var i = plan(f)
        if f.phase == .air { i.turn = clamp(i.turn - 0.25 * f.rollRate / sqrt(f.perks.roll / 2.2), -1, 1) }
        return i
    }
    private mutating func plan(_ f: Flight) -> Input {
        var i = Input()
        if f.phase == .launch {
            // Pull up, check the wing as it arrives, stay under it, run.
            i.bar = f.layingOut ? 0 : 1
            i.brake = f.wingUp > 0.74 && f.wingUp - upWas > 0.004 ? 1 : 0
            i.turn = abs(f.wingSide) > 0.08 ? (f.wingSide > 0 ? 1 : -1) : 0
            upWas = f.wingUp
            return i
        }
        if f.phase == .land { i.brake = 1; return i }
        let p = V2(f.pos.x, f.pos.z), lz = V2(f.world.lz.x, f.world.lz.z), y = f.pos.y, fall: Float = f.perks.mini ? 0.29 : 0.105
        let toLZ = distance(p, lz)
        /// Turns towards a course over the ground, allowing for the wind.
        func course(_ d: V2) {
            let v = normalize(d) * f.speed - f.wind
            i.turn = clamp(remainder(atan2(v.x, -v.y) - f.heading, 2 * .pi) * 1.8, -1, 1)
        }
        func steer(_ t: V2) { course(t - p) }
        func avoid() -> Bool {
            let right = V3(-f.forward.z, 0, f.forward.x)
            for d: Float in [20, 40, 60, 80, 100] where f.world.hitsRock(f.pos + f.forward * d + V3(0, 3 - d * 0.08, 0), margin: 11) {
                let q = f.pos + f.forward * d
                i.turn = f.world.hitsRock(q + right * 22, margin: 9) ? -1 : 1
                return true
            }
            // Terrain ahead: turn towards the lower side.
            if f.agl > 15, f.world.ground(f.pos + f.forward * 90) > y - 18 {
                i.turn = f.world.ground(f.pos + right * 90) < f.world.ground(f.pos - right * 90) ? 1 : -1
                return true
            }
            return false
        }
        if let g = goal, f.gaps[g.gap].done { goal = nil }
        // On the axis of a gap: hold the line, use the bar when high.
        if let g = goal, g.lined {
            let q = f.gaps[g.gap], c = V2(q.pos.x, q.pos.z), ahead = dot(c - p, g.dir), wide = length(c - p - g.dir * ahead)
            let miss = ahead < 0 || (ahead > 70 && (y - ahead * 0.13 > q.hi || y - ahead * 0.085 < q.lo + 8)) || (ahead > 45 && wide > ahead * 0.3 + 6)
            if miss { log?("missed \(g.gap) ahead \(Int(ahead)) wide \(Int(wide)) high \(Int(y - q.pos.y))"); given.insert(g.gap); goal = nil } else {
                steer(c - g.dir * max(ahead - 45, -30))
                i.bar = (y - q.pos.y) / max(ahead, 1) > 0.13 ? 1 : 0
                return i
            }
        }
        let up = y - f.world.lz.y
        if f.thermalPower < 0.3 || landing || (up < 150 && toLZ / 6 > up - 60) {
            landing = true; goal = nil
            if avoid() { return i }
            if up > 45, toLZ < 170 {
                i.turn = 1; i.brake = up > 110 ? 1 : 0                     // burn height above the field
            } else {
                if f.agl > 14 { steer(lz) }
                if f.agl < 3 { i.brake = 1 }
            }
            return i
        }
        let high = f.world.launch.y - f.world.lz.y
        // Where to join a gap's axis, and how high.
        func entry(_ g: Gap, _ d: V2) -> (at: V2, y: Float) { (V2(g.pos.x, g.pos.z) - d * 150, g.pos.y + 150 * fall) }
        if goal == nil, climbing == nil || up > high * 0.8 {
            var best = Float.infinity
            for (k, g) in f.gaps.enumerated() where !g.done && !given.contains(k) {
                for d in [g.dir, -g.dir] {
                    let e = entry(g, d), r = distance(e.at, p), spare = y - e.y - r * (fall + 0.01)
                    if spare < 0 || f.world.ground(V3(e.at.x, 0, e.at.y)) > e.y - 15 { continue }
                    // The way there has to clear the terrain and any other rock.
                    let way = e.at - p, blocked = (1...12).contains { n in
                        let u = Float(n) / 12, q = V3(p.x + way.x * u, y - r * u * (fall + 0.01), p.y + way.y * u)
                        return f.world.ground(q) > q.y - 14 || f.world.hitsRock(q, margin: 12)
                    }
                    if blocked { continue }
                    let cost = r + spare * 6 + abs(remainder(atan2(e.at.x - p.x, p.y - e.at.y) - f.heading, 2 * .pi)) * 60
                    if cost < best { best = cost; goal = (k, d, false); climbing = nil }
                }
            }
            if let g = goal { since = f.time; patience = 60 + best / 4; log?("go \(g.gap) dist \(Int(best))") }
        }
        if let g = goal {
            let q = f.gaps[g.gap], c = V2(q.pos.x, q.pos.z), ahead = dot(c - p, g.dir), wide = length(c - p - g.dir * ahead), e = entry(q, g.dir)
            let off = abs(remainder(atan2(g.dir.x, -g.dir.y) - f.heading, 2 * .pi)), high = y - ahead * fall, low = y - ahead * fall * 1.4
            if ahead > 60, ahead < 330, wide < ahead * 0.25 + 3, off < 0.6, high > q.lo + 10, low < q.hi - 4 { goal!.lined = true; log?("lined \(g.gap)"); steer(c); return i }
            if avoid() { return i }
            let r = distance(e.at, p), extra = y - e.y - r * fall
            if extra < -(q.pos.y - q.lo) + 12 || f.time - since > patience, r > 25 {
                    if f.time - since > 20 { given.insert(g.gap) }
                    log?("sank below \(g.gap) r \(Int(r))"); goal = nil } else {
// Join a circle that ends on the axis, pointing through the gap. Too high? Then another lap of it.
                let side: Float = dot(p - e.at, q.across) * (g.dir.x * q.dir.x + g.dir.y * q.dir.y) >= 0 ? 1 : -1, R: Float = 42
                let mid = e.at + V2(-g.dir.y, g.dir.x) * side * R, v = mid - p, far = max(length(v), 1)
                func rot(_ a: Float) -> V2 { V2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a)) / far }
                if far > R + 12 { course(rot(-side * asin(R / far))) } else { course(rot(-side * .pi / 2) + v / far * (far - R) / R) }
                return i
            }
        }
        if avoid() { return i }
        if climbing == nil || up > high * 1.15 { climbing = pick(f); if up > high * 1.15 { given = [] } }
        guard let which = climbing else { return i }
        let t = f.world.air.core(which, at: y, f.time, f.share)
        if t.power < 0.25 { climbing = pick(f) }
        if distance(t.c, p) > t.radius * 0.5 { steer(t.c) } else { i.turn = 1 }
        return i
    }
}
