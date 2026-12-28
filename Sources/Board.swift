import AppKit
import simd

/// What happened during one flight, written down as it goes.
struct FlightLog {
    struct Dot { var t: Float, alt: Float, ground: Float, speed: Float, climb: Float, at: V2 }
    private(set) var dots: [Dot] = []
    private(set) var start = V3(), time: Float = 0, distance: Float = 0, farthest: Float = 0
    private(set) var top: Float = 0, best: Float = 0, worst: Float = 0, load: Float = 1, high: Float = 0, low: Float = .infinity
    private(set) var folds = 0, stalls = 0, spins = 0, loops = 0, rolls = 0, wingovers = 0, boosts = 0, helicos = 0
    private var steady: Float = 0, due: Float = 0

    var lost: Float { max(start.y - (low == .infinity ? start.y : low), 0) }
    var mean: Float { time > 1 ? distance / time : 0 }
    /// Metres flown for each metre lost, from start to finish.
    var glide: Float? { lost > 20 ? distance / lost : nil }

    /// Only the time in the air counts.
    mutating func note(_ f: Flight, _ ev: [Event], _ dt: Float) {
        for e in ev {
            switch e {
            case .liftoff: start = f.pos
            case .tuck, .frontal: folds += 1
            case .stall: stalls += 1
            case .spun: spins += 1
            case .spin: loops += 1
            case .barrel: rolls += 1
            case .wingover: wingovers += 1
            case .helico: helicos += 1
            case .boost: boosts += 1
            default: break
            }
        }
        guard f.phase == .air, f.outcome == nil else { return }
        if time == 0 { start = f.pos; high = f.pos.y }
        time += dt
        let over = V2(f.forward.x, f.forward.z) * f.speed * cos(f.nose + 0.1) + f.wind
        distance += length(over) * dt
        farthest = max(farthest, simd.distance(V2(f.pos.x, f.pos.z), V2(start.x, start.z)))
        steady += (f.vy - steady) * min(1, dt)                            // one-second average, like an instrument
        top = max(top, f.speed); load = max(load, f.gForce); high = max(high, f.pos.y); low = min(low, f.pos.y)
        if time > 2 { best = max(best, steady); worst = min(worst, steady) }
        if time >= due { due = time + 0.5; dots.append(Dot(t: time, alt: f.pos.y, ground: f.world.ground(f.pos), speed: f.speed, climb: steady, at: V2(f.pos.x, f.pos.z))) }
    }
}

/// The report after a flight, also one that was stopped: figures, height and speed over time, the way flown, and the points.
struct Board {
    static let size = CGSize(width: 1040, height: 664)
    var log: FlightLog, title: String, line: String, color: Int, place: String, sea: Float, lz: V2
    var points: [(String, String)], total: String, totalNote: String, keys: String
    /// Pointer inside the picture, 0 to 1.
    var at: CGPoint?

    /// Rising and sinking keep these two colours in both charts; the middle is grey.
    private static let up = 0xEC6A14, down = 0x6C8CF0, level = 0x8F857A
    private static func shade(_ c: Float) -> NSColor {
        let t = CGFloat(clamp(abs(c) / 3.5, 0, 1)), a = hexColor(level), b = hexColor(c > 0 ? up : down)
        return a.blended(withFraction: min(1, t * 1.5), of: b) ?? b
    }
    private static func clock(_ s: Float) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
    private static func signed(_ v: Float) -> String { String(format: "%+.1f", abs(v) < 0.05 ? 0 : v).replacingOccurrences(of: "-", with: "\u{2212}") }

    func draw(_ p: Pen) {
        let S = Board.size, L: CGFloat = 32, R = S.width - 32
        p.panel(CGRect(origin: .zero, size: S), 22, Theme.solid.withAlphaComponent(0.985))
        p.text(title, L, S.height - 58, 32, color, .left, Theme.strong)
        p.text(line, L, S.height - 80, 14.5, Theme.dim)
        p.number(total, R, S.height - 62, 40, Theme.cream, .right)
        p.text(totalNote, R, S.height - 80, 13, Theme.amber, .right)
        p.text(place, S.width / 2 + 40, S.height - 54, 14, Theme.cream, .center)

        // Figures
        let k = log
        var tiles: [(String, String, String)] = []
        func tile(_ name: String, _ value: String, _ unit: String = "") { tiles.append((name, value, unit)) }
        func whole(_ v: Float) -> String { "\(Int(v.rounded()))" }
        tile("Time in the air", Board.clock(k.time))
        if k.distance < 1000 { tile("Distance", whole(k.distance), "m") } else { tile("Distance", String(format: "%.1f", k.distance / 1000), "km") }
        tile("Height lost", whole(k.lost), "m")
        tile("Average speed", whole(k.mean * 3.6), "km/h")
        tile("Top speed", whole(k.top * 3.6), "km/h")
        if let g = k.glide { tile("Glide", String(format: "%.1f", g)) } else { tile("Glide", "\u{2013}") }
        tile("Best climb", Board.signed(k.best), "m/s")
        tile("Worst sink", Board.signed(k.worst), "m/s")
        tile("Highest", whole(k.high + sea), "m")
        tile("Most G", String(format: "%.1f", k.load), "G")
        if k.helicos > 0 { tile("360s / rolls / heli", "\(k.loops) / \(k.rolls) / \(k.helicos)") } else { tile("360s / rolls", "\(k.loops) / \(k.rolls)") }
        tile("Folds / stalls", "\(k.folds) / \(k.stalls + k.spins)")
        let gap: CGFloat = 10, w = (R - L - gap * 5) / 6, h: CGFloat = 60
        for (i, t) in tiles.enumerated() {
            let x = L + CGFloat(i % 6) * (w + gap), y = S.height - 160 - CGFloat(i / 6) * (h + gap)
            p.box(CGRect(x: x, y: y, width: w, height: h), Theme.cream, 0.06, 10)
            p.text(t.0, x + 12, y + 38, 12, Theme.dim)
            p.number(t.1, x + 12, y + 7, 26, Theme.cream)
            let wide = NSAttributedString(string: t.1, attributes: [.font: Theme.font(26, Theme.digits)]).size().width
            p.text(t.2, x + 17 + wide, y + 11, 12, Theme.dim)
        }

        // Height, then speed, over the same time
        let left = L + 44, right: CGFloat = 684, alt = CGRect(x: left, y: 222, width: right - left, height: 168), spd = CGRect(x: left, y: 92, width: right - left, height: 82)
        let d = k.dots, end = max(d.last?.t ?? 1, 10)
        func X(_ t: Float) -> CGFloat { left + CGFloat(t / end) * (right - left) }
        p.text("Height", L, alt.maxY + 12, 13, Theme.cream, .left, Theme.strong); p.text("m, with the ground below you", L + 48, alt.maxY + 12, 12, Theme.faint)
        p.text("Speed", L, spd.maxY + 12, 13, Theme.cream, .left, Theme.strong); p.text("km/h", L + 44, spd.maxY + 12, 12, Theme.faint)
        guard d.count > 3 else {
            p.text("Too short to draw", alt.midX, alt.midY, 15, Theme.faint, .center)
            table(p, 716, R); p.text(keys, S.width / 2, 22, 14, Theme.amber, .center); return
        }
        func grid(_ r: CGRect, _ lo: Float, _ hi: Float, _ step: Float, _ add: Float) -> (Float) -> CGFloat {
            let Y = { (v: Float) in r.minY + CGFloat((v - lo) / (hi - lo)) * r.height }
            var v = (lo / step).rounded(.up) * step
            while v <= hi + 0.01 { p.line([CGPoint(x: r.minX, y: Y(v)), CGPoint(x: r.maxX, y: Y(v))], Theme.cream, 1, 0.09); p.number("\(Int(v + add))", r.minX - 8, Y(v) - 6, 11.5, Theme.dim, .right); v += step }
            return Y
        }
        func nice(_ span: Float, _ n: Float) -> Float { let raw = span / n, m = pow(10, floor(log10(raw))), f = raw / m; return m * (f < 1.5 ? 1 : f < 3.5 ? 2 : f < 7.5 ? 5 : 10) }
        let aLo = d.map { min($0.ground, $0.alt) }.min()! + sea, aHi = d.map(\.alt).max()! + sea, aStep = nice(max(aHi - aLo, 40), 3.5)
        let YA = grid(alt, (aLo / aStep).rounded(.down) * aStep, (aHi / aStep).rounded(.up) * aStep, aStep, 0)
        let sHi = max(d.map(\.speed).max()! * 3.6, 40), sStep = nice(sHi, 3), YS = grid(spd, 0, (sHi / sStep).rounded(.up) * sStep, sStep, 0)
        let tStep: Float = end < 90 ? 15 : end < 240 ? 30 : end < 600 ? 60 : 180
        for t in stride(from: Float(0), through: end, by: tStep) { p.number(Board.clock(t), X(t), spd.minY - 18, 11.5, Theme.dim, .center) }
        let land = d.map { CGPoint(x: X($0.t), y: YA($0.ground + sea)) }
        p.c.setFillColor(hexColor(0x4A3420, 0.75).cgColor); p.c.addLines(between: [CGPoint(x: land[0].x, y: alt.minY)] + land + [CGPoint(x: land.last!.x, y: alt.minY)]); p.c.closePath(); p.c.fillPath()
        p.line(land, Theme.faint, 1)
        p.line(d.map { CGPoint(x: X($0.t), y: YA($0.alt + sea)) }, Theme.cream, 2)
        p.line(d.map { CGPoint(x: X($0.t), y: YS($0.speed * 3.6)) }, Theme.amber, 2)
        // The fastest moment is worth a name
        let fast = d.max { $0.speed < $1.speed }!, fx = X(fast.t), fy = YS(fast.speed * 3.6)
        ring(p, CGPoint(x: fx, y: fy), Theme.amber)

        // The way flown, seen from above
        let m = CGRect(x: 716, y: 222, width: R - 716, height: 168)
        p.text("Your way", m.minX, m.maxY + 12, 13, Theme.cream, .left, Theme.strong)
        p.box(m, Theme.cream, 0.05, 10)
        let all = d.map(\.at) + [lz], lo = all.reduce(all[0]) { simd_min($0, $1) }, hi = all.reduce(all[0]) { simd_max($0, $1) }, mid = (lo + hi) / 2
        let zoom = min(Float(m.width - 36) / max(hi.x - lo.x, 80), Float(m.height - 36) / max(hi.y - lo.y, 80))
        func M(_ q: V2) -> CGPoint { CGPoint(x: m.midX + CGFloat((q.x - mid.x) * zoom), y: m.midY - CGFloat((q.y - mid.y) * zoom)) }
        for (a, b) in zip(d, d.dropFirst()) { p.c.setStrokeColor(Board.shade(b.climb).cgColor); p.c.setLineWidth(2.4); p.c.setLineCap(.round); p.c.move(to: M(a.at)); p.c.addLine(to: M(b.at)); p.c.strokePath() }
        ring(p, M(lz), 0xFF5446); ring(p, M(d[0].at), Theme.cream)
        p.text("start", M(d[0].at).x + 9, M(d[0].at).y - 5, 11, Theme.cream); p.text("target", M(lz).x + 9, M(lz).y - 5, 11, Theme.cream)
        p.arrow(CGPoint(x: m.maxX - 16, y: m.maxY - 18), V2(0, -1), 13, Theme.dim); p.text("N", m.maxX - 16, m.maxY - 40, 11, Theme.dim, .center)
        // Key to the colours
        let bar = CGRect(x: m.maxX - 118, y: m.maxY + 15, width: 62, height: 6)
        for i in 0..<31 { p.c.setFillColor(Board.shade((Float(i) / 15 - 1) * 3.5).cgColor); p.c.fill(CGRect(x: bar.minX + CGFloat(i) * 2, y: bar.minY, width: 2.1, height: 6)) }
        p.text("sink", bar.minX - 6, bar.minY - 5, 11, Theme.dim, .right); p.text("climb", bar.maxX + 6, bar.minY - 5, 11, Theme.dim)

        // Under the pointer: the same moment in every chart
        if let q = at.map({ CGPoint(x: $0.x * S.width, y: $0.y * S.height) }), q.x > left, q.x < right, q.y > spd.minY - 20, q.y < alt.maxY + 10 {
            let t = Float((q.x - left) / (right - left)) * end, e = d.min { abs($0.t - t) < abs($1.t - t) }!, x = X(e.t)
            p.line([CGPoint(x: x, y: spd.minY), CGPoint(x: x, y: alt.maxY)], Theme.cream, 1, 0.5)
            ring(p, CGPoint(x: x, y: YA(e.alt + sea)), Theme.cream); ring(p, CGPoint(x: x, y: YS(e.speed * 3.6)), Theme.amber); ring(p, M(e.at), Theme.cream)
            let above = Int(max(e.alt - e.ground, 0)), pace = Int(e.speed * 3.6), bx: CGFloat = x > right - 220 ? x - 212 : x + 12
            let words: [String] = [Board.clock(e.t), "\(Int(e.alt + sea)) m, \(above) above ground", "\(pace) km/h, \(Board.signed(e.climb)) m/s"]
            p.panel(CGRect(x: bx, y: alt.maxY - 66, width: 200, height: 62), 9, Theme.solid)
            for (i, s) in words.enumerated() { p.text(s, bx + 12, alt.maxY - 24 - CGFloat(i) * 18, 12.5, i == 0 ? Theme.amber : Theme.cream) }
        } else { p.text("\(Int((fast.speed * 3.6).rounded())) km/h", fx > right - 80 ? fx - 10 : fx + 10, min(fy + 1, spd.maxY - 2), 12, Theme.cream, fx > right - 80 ? .right : .left) }
        table(p, 716, R)
        p.text(keys, S.width / 2, 22, 14, Theme.amber, .center)
    }
    private func ring(_ p: Pen, _ m: CGPoint, _ color: Int) {
        p.c.setFillColor(hexColor(0x160E09).cgColor); p.c.fillEllipse(in: CGRect(x: m.x - 6, y: m.y - 6, width: 12, height: 12))
        p.c.setFillColor(hexColor(color).cgColor); p.c.fillEllipse(in: CGRect(x: m.x - 4, y: m.y - 4, width: 8, height: 8))
    }
    private func table(_ p: Pen, _ x: CGFloat, _ r: CGFloat) {
        p.text("Points", x, 186, 13, Theme.cream, .left, Theme.strong)
        for (i, q) in points.prefix(7).enumerated() { let y = 164 - CGFloat(i) * 18; p.text(q.0, x, y, 12.5, Theme.dim); p.number(q.1, r, y - 1, 14, Theme.cream, .right) }
    }
}
