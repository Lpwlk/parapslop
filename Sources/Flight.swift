import Foundation
import simd

struct Input { var turn: Float = 0; var brake: Float = 0; var bar: Float = 0; var front = false }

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
    var headwind: Float { max(0, -(world.wind.x * forward.x + world.wind.y * forward.z)) }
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

    /// Pull the wing up, stop it overhead, stay under it, run.
    private func takeoff(_ dt: Float, _ i: Input) -> [Event] {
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
            var f: Float = (1.02 - wingUp) * 1.75 * flow - 1.3 * max(0, 1 - flow * 1.6)
            f -= b * (wingUp < 0.55 ? 3.2 : 0.9)
            swingWing(dt, f, 0.25 + 7 * b * smooth(0.45, 0.75, wingUp))
        }
        let top: Float = go ? (wingUp < 0.75 ? 2.4 : 7.8) * (1 - 0.35 * b) : 0
        run += clamp(top - run, -4 * dt, 1.9 * dt)
        if wingUp > 0.4 {
            // A wing overhead always wants to fall to one side: step under it.
            let puff = 0.5 * sin(footTime * 1.9 + Float(world.seed % 7)) + 0.4 * sin(footTime * 3.1 + Float(tries) * 2)
            sideRate += (2.4 * wingSide + 0.75 * puff - 3.4 * i.turn - 1.1 * sideRate) * dt
            wingSide += sideRate * dt
            heading += i.turn * 0.12 * dt
        }
        walk(dt)
        peak = max(peak, wingUp); bestUp = max(bestUp, wingUp); worst = max(worst, abs(wingSide))
        let gone = distance(V2(pos.x, pos.z), start)
        func fail(_ why: Int) -> [Event] { reset = 1.7; tries += 1; return [.aborted(why)] }
        if wingUp > 1.36 { return fail(0) }
        if abs(wingSide) > 0.95 { return fail(1) }
        if (bestUp > 0.75 && wingUp < 0.35) || gone > 82 { return fail(2) }
        let need: Float = 8.7 / sqrt(1 + 0.8 * min(b, 0.6))
        if wingUp > 0.82, wingUp < 1.22, run + headwind > need || (gone > 55 && run > 5) {
            phase = .air; grace = 4; barLock = true
            speed = max(run + headwind, 9.4); path = 0.02; pos.y += 0.25; bank = wingSide * 0.35; pitch = (wingUp - 1) * 0.6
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
        if headwind > 0.75 * length(world.wind) { award("Into the wind", 75) }
    }
    /// Run off the speed that is left, and drop the wing behind you with the brakes.
    private func rollout(_ dt: Float, _ i: Input) -> [Event] {
        var ev: [Event] = []
        footTime += dt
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
    private var pitchRate: Float = 0, liftNow: Float = 1, air: Float = 0
    private(set) var gForce: Float = 1, turns = 0
    /// How far the flight path points below a normal glide.
    var nose: Float { -path - 0.1 }
    /// How far the glider itself points down. A wing that is not flying drops flat, with the pilot upright below it.
    private(set) var dive: Float = 0
    /// 0 in normal flight, 1 in a fully engaged spiral.
    var spiral: Float { smooth(0.85, 1.3, abs(bank)) * smooth(0.3, 0.75, -path) }
    static let topSpeed: Float = 60 / 3.6
    private var spins: Float = 0, faced = false, peakSide: Float = 0, peakTime: Float = -100, overs = 0
    var time: Float = 0
    /// How far the wing has stalled, and how far its front has folded under: 0 flying, 1 completely.
    private(set) var stall: Float = 0, fold: Float = 0
    private var stalled = false, shut: Float = 0, calm: Float = 0
    /// How hard a spiral has been wound up: grows while the inner brake stays deep.
    private(set) var tight: Float = 0
    /// Height needed to get out of the current dive.
    var pullOut: Float { spiral > 0.4 ? max(0, -vy) * 3 : 0 }
    private var brakeHold: Float = 0
    private var combo = 0, lastGap: Float = -100
    private var lowRun: Float = 0, duskSaid = false

    var gapPts = 0, lowPts = 0, acroPts = 0, landingPts = 0, sweepPts = 0
    var maxAlt: Float = 0, climbed: Float = 0
    var outcome: Outcome?
    var lzDistance: Float = 0

    init(_ w: World, _ perks: Perks = Perks(), onFoot: Bool = false) {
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
        func slew(_ x: Float, _ to: Float, _ up: Float, _ down: Float) -> Float { to > x ? min(to, x + up * dt) : max(to, x - down * dt) }
        let quick: Float = phase == .air ? 1.5 : 3.2
        brakeL = slew(brakeL, l, quick, 2.4)
        brakeR = slew(brakeR, r, quick, 2.4)
        bar = slew(bar, i.bar * (1 - i.brake), 0.8, 1.6)
        weight += (i.turn - weight) * min(1, dt * 5)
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
        for q in [pos] + ([-5, 0, 5] as [Float]).map({ pos + up * 7.5 + span * $0 }) { if let i = world.pylon(at: q, margin: 0.4), !gaps[i].fallen { return i } }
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
        guard boosts > 0, boosting <= 0, stall < 0.2, fold < 0.2, outcome == nil else { return [] }
        boosts -= 1
        boosting = perks.boostTime
        return [.boost]
    }

    func step(_ dt: Float, _ raw: Input) -> [Event] {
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
            inp.turn = clamp(remainder(home - heading, 2 * .pi) * 2, -1, 1)
        }

        moveHands(dt, inp)
        let low = agl

        // Both brakes deep for too long stall the wing, except in a landing flare. It drops behind the pilot and stays
        // stalled, a flapping horseshoe, until the hands go up; then it dives forward to pick up speed again.
        brakeHold = brake > 0.9 && low > 12 ? brakeHold + dt : max(0, brakeHold - dt * 2)
        if brakeHold > perks.stallTime, !stalled, fold < 0.3 { stalled = true; brakeHold = 0; pitchRate -= 2.6; ev.append(.stall) }
        if stalled, brake < 0.55, stall > 0.9 { stalled = false; pitchRate += 2.3; calm = 0 }
        stall = clamp(stall + (stalled ? 3 : -1.1) * dt, 0, 1)

        // The front folds under when the airflow meets it from above: a surge nobody stops with the brakes,
        // sinking air at full speed bar, or the pilot pulling down the A risers. It reopens by itself, sooner with some brake.
        let gust = air - world.lift(pos, day: thermalPower, boost: perks.thermal)
        calm += dt
        if shut <= 0, fold < 0.2, !stalled, calm > 0.5,
           inp.front || (pitch > 0.64 && pitchRate > 0 && brake < 0.2 && spiral < 0.5) || (bar > 0.85 && gust > 0.27 && low > 25 && spiral < 0.1 && calm > 6) {
            shut = 0.9; calm = 0; pitchRate -= 1.6; ev.append(.frontal)
        }
        shut = inp.front && shut > 0 ? max(shut, 0.25) : max(0, shut - dt * (brake > 0.15 && brake < 0.7 ? 1.6 : 1))
        fold = clamp(fold + (shut > 0 ? 4.5 : -1.5) * dt, 0, 1)
        boosting = max(0, boosting - dt)
        let push = boosting > 0 ? perks.boostPower * min(1, boosting * 3) : 0

        // Forces, as multiples of the pilot's weight at 10.8 m/s. The wing always seeks the speed its lift can carry:
        // the bar lowers the angle of attack (less lift, so faster), the brakes raise it.
        let g: Float = 9.81, q = pow(speed / 10.8, 2), diff = brakeR - brakeL, one = abs(diff), e = spiral
        let free = min(Flight.topSpeed, perks.trim + perks.barSpeed * bar + 4 * push)
        var cl = pow(10.8 / free, 2)
        let glide = lerp(9.7, 6.4 + (perks.barDrag < 1 ? 1.2 : 0), bar) / perks.sink * (perks.trim / 10.8)
        var cd = cl / glide
        cl *= 1 + 1.75 * pow(brake, 1.3) + 0.3 * one
        cd += 0.42 * brake * brake + 0.05 * one * one + 0.035 * e
        cl *= lerp(1, 0.62, e)                                          // nose-down in a spiral: fast and flat to the wind
        cd *= pow(clamp(gForce, 1, 1.6), perks.turnLoss - 0.7)          // price of turning tightly
        cl *= 1 - 0.35 * clamp(pitch, -0.4, 0.4)                        // a wing shooting ahead bites less
        // Wound up: the wing dives nose down, so drag falls and speed and G build together.
        tight = clamp(tight + (e > 0.5 && one > 0.75 ? 0.22 : -0.6) * dt, 0, 1)
        cl *= lerp(1, 1.12, tight * e)
        cd = lerp(cd, min(cd, 0.125), tight * e)
        cl = lerp(cl, 0.22, stall); cd = lerp(cd, 1.15, stall)
        cl *= 1 - 0.85 * fold; cd += 0.55 * fold
        liftNow += (cl - liftNow) * min(1, dt * 4)                      // the airflow needs a moment to follow the hands
        let lift = min(liftNow * q, lerp(2.3, 5.6, smooth(0.7, 1.2, abs(bank))))

        // Along the path: gravity pulls, drag holds back. Across it: lift bends the path up and around.
        let accel = -g * (cd * q + sin(path))
        let steady = -atan(cd / max(liftNow, 0.1) / max(cos(bank), 0.3))
        speed = clamp(speed + accel * dt, 2, 36)
        path += (g * (lift * cos(bank) - cos(path)) / max(speed, 4) + (steady - path) * 1.3 * (1 - e)) * dt
        path = clamp(path, -1.35, 0.75)
        dive += (nose * (1 - 0.92 * max(stall, fold)) - dive) * min(1, dt * 6)
        gForce += (lift - gForce) * min(1, dt * 12)

        // Roll: brake and weight shift against the pendulum. Pulling harder and flying faster both add force, so past
        // about 60 degrees a deep inner brake wins and the wing tips over into the spiral by itself.
        let snap = perks.roll / 2.2, hold: Float = 5 * (1 - 0.55 * smooth(0.75, 1.25, abs(bank)))
        // Wound up, it leans over as far as it takes to keep the nose on the planet at that G.
        let over = lerp(1.3, acos(clamp(0.42 / max(lift, 1), 0, 1)) - 0.08, tight * e)
        let torque = (4.7 * diff + 0.4 * weight) * min(q, 2.2) * (1 - 0.8 * max(stall, fold)) - hold * sin(bank) - 90 * (bank - clamp(bank, -over, over))
        rollRate += (torque * snap * snap - 3.1 * snap * rollRate) * dt
        bank += rollRate * dt

        // Pitch: the pilot is a pendulum under the wing. Braking swings the body forward, releasing lets the wing surge.
        pitchRate += (accel / 6.5 * 1.5 - g * gForce / 6.5 * pitch - (1.1 + (pitchRate > 0 ? 9 * brake * smooth(-0.1, 0.2, pitch) : 0)) * pitchRate - 2.5 * max(stall, fold) * pitch) * dt
        pitch = clamp(pitch + pitchRate * dt, -1.1, 1.1)

        let rate = g * lift * sin(bank) / (max(speed, 5) * max(cos(path), 0.72)) * (e > 0.3 ? 1 : perks.turn)
        heading += rate * dt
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
        if abs(bank) > 1.05, spins < 0.4, stall <= 0 {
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

        let rising = world.lift(pos, day: thermalPower, boost: perks.thermal) * (1 - 0.7 * e) + 9 * push
        air += (rising - air) * min(1, dt * 4)
        vy = speed * sin(path) + air

        let vel = V3(forward.x * flat + world.wind.x, vy, forward.z * flat + world.wind.y)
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
        let h = agl
        if h < 20, speed > 9, time > 8 {
            lowRun += dt
        } else if lowRun > 0 {
            endLowPass(&ev)
        }
        if !duskSaid, time > dayLength * 0.78 { duskSaid = true; ev.append(.dusk) }

        if world.hitsTree(pos) {
            touchdown(.tree, &ev)
        } else if let m = world.real, h < 45, h < m.roof(V2(pos.x, pos.z)) {
            touchdown(.roof, &ev)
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
    private var climbing: Int?, landing = false, upWas: Float = 0
    private var goal: (gap: Int, dir: V2, lined: Bool)?, given: Set<Int> = [], since: Float = 0, patience: Float = 0
    var log: ((String) -> Void)?

    mutating func input(_ f: Flight) -> Input {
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
        let p = V2(f.pos.x, f.pos.z), lz = V2(f.world.lz.x, f.world.lz.z), y = f.pos.y
        let toLZ = distance(p, lz)
        /// Turns towards a course over the ground, allowing for the wind.
        func course(_ d: V2) {
            let v = normalize(d) * f.speed - f.world.wind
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
        func entry(_ g: Gap, _ d: V2) -> (at: V2, y: Float) { (V2(g.pos.x, g.pos.z) - d * 150, g.pos.y + 150 * 0.105) }
        if goal == nil, climbing == nil || up > high * 0.8 {
            var best = Float.infinity
            for (k, g) in f.gaps.enumerated() where !g.done && !given.contains(k) {
                for d in [g.dir, -g.dir] {
                    let e = entry(g, d), r = distance(e.at, p), spare = y - e.y - r * 0.115
                    if spare < 0 || f.world.ground(V3(e.at.x, 0, e.at.y)) > e.y - 15 { continue }
                    // The way there has to clear the terrain and any other rock.
                    let way = e.at - p, blocked = (1...12).contains { n in
                        let u = Float(n) / 12, q = V3(p.x + way.x * u, y - r * u * 0.115, p.y + way.y * u)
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
            let off = abs(remainder(atan2(g.dir.x, -g.dir.y) - f.heading, 2 * .pi)), high = y - ahead * 0.105, low = y - ahead * 0.15
            if ahead > 60, ahead < 330, wide < ahead * 0.25 + 3, off < 0.6, high > q.lo + 10, low < q.hi - 4 { goal!.lined = true; log?("lined \(g.gap)"); steer(c); return i }
            if avoid() { return i }
            let r = distance(e.at, p), extra = y - e.y - r * 0.105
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
        if climbing == nil || up > high * 1.15 { climbing = f.world.thermals.indices.min { distance(f.world.thermals[$0].c, p) < distance(f.world.thermals[$1].c, p) }; if up > high * 1.15 { given = [] } }
        let t = f.world.thermals[climbing!]
        if distance(t.c, p) > t.radius * 0.5 { steer(t.c) } else { i.turn = 1 }
        return i
    }
}
