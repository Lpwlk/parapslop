import AppKit
import SpriteKit
import simd

/// One look for everything on screen: warm dark glass, orange to amber accents, cream text.
/// Green and red are kept for what they mean: good, and dangerous.
enum Theme {
    static let glass = NSColor(srgbRed: 0.085, green: 0.055, blue: 0.035, alpha: 0.90), solid = NSColor(srgbRed: 0.085, green: 0.055, blue: 0.035, alpha: 0.96)
    static let edge = NSColor(srgbRed: 1, green: 0.62, blue: 0.30, alpha: 0.42)
    static let orange = 0xFF7A1A, amber = 0xFFB347, cream = 0xFFF1E0, dim = 0xF0D6BB, faint = 0xBFA184, good = 0x7EDC8A, bad = 0xFF5446, cool = 0x9DB4C8
    /// Winds keep their colour in every instrument: weather in cream, valley breeze in sky blue, their sum in orange.
    static let weather = 0xFFF1E0, valley = 0x5CC8F0
    static let digits = "DINAlternate-Bold", words = "AvenirNext-DemiBold", strong = "AvenirNext-Bold"
    static func font(_ size: CGFloat, _ name: String) -> NSFont { NSFont(name: name, size: size) ?? .monospacedDigitSystemFont(ofSize: size, weight: .semibold) }
}

/// Drawing tools of an instrument.
struct Pen {
    let c: CGContext
    enum Side { case left, center, right }
    @inline(never) func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: Int, _ side: Side = .left, _ name: String = Theme.words, alpha: CGFloat = 1) {
        let a = NSAttributedString(string: s, attributes: [.font: Theme.font(size, name), .foregroundColor: hexColor(color, alpha)]), w = a.size().width
        a.draw(at: NSPoint(x: side == .left ? x : side == .center ? x - w / 2 : x - w, y: y))
    }
    func number(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: Int, _ side: Side = .left) { text(s, x, y, size, color, side, Theme.digits) }
    @inline(never) func panel(_ r: CGRect, _ round: CGFloat = 16, _ fill: NSColor = Theme.glass) {
        let p = CGPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerWidth: round, cornerHeight: round, transform: nil)
        c.addPath(p); c.setFillColor(fill.cgColor); c.fillPath()
        c.addPath(p); c.setStrokeColor(Theme.edge.cgColor); c.setLineWidth(1); c.strokePath()
    }
    @inline(never) func box(_ r: CGRect, _ color: Int, _ alpha: CGFloat = 1, _ round: CGFloat = 2) {
        if r.width <= 0 || r.height <= 0 { return }
        let k = min(round, r.width / 2, r.height / 2)
        c.addPath(CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)); c.setFillColor(hexColor(color, alpha).cgColor); c.fillPath()
    }
    @inline(never) func line(_ p: [CGPoint], _ color: Int, _ width: CGFloat, _ alpha: CGFloat = 1, dash: [CGFloat] = []) {
        guard p.count > 1 else { return }
        c.saveGState(); c.setStrokeColor(hexColor(color, alpha).cgColor); c.setLineWidth(width); c.setLineCap(.round); c.setLineJoin(.round)
        if !dash.isEmpty { c.setLineDash(phase: 0, lengths: dash) }
        c.addLines(between: p); c.strokePath(); c.restoreGState()
    }
    /// Angles in degrees, counted clockwise from the top.
    @inline(never) func arc(_ m: CGPoint, _ r: CGFloat, _ from: CGFloat, _ to: CGFloat, _ color: Int, _ width: CGFloat, _ alpha: CGFloat = 1) {
        if abs(to - from) < 0.4 { return }
        c.setStrokeColor(hexColor(color, alpha).cgColor); c.setLineWidth(width); c.setLineCap(.round)
        c.addArc(center: m, radius: r, startAngle: (90 - from) * .pi / 180, endAngle: (90 - to) * .pi / 180, clockwise: to > from); c.strokePath()
    }
    /// An arrow that points the way the air goes; `d` is (east, south).
    @inline(never) func arrow(_ m: CGPoint, _ d: V2, _ size: CGFloat, _ color: Int, _ alpha: CGFloat = 1) {
        let l = max(length(d), 1e-4), u = CGPoint(x: CGFloat(d.x / l), y: CGFloat(-d.y / l)), s = CGPoint(x: -u.y, y: u.x)
        func at(_ a: CGFloat, _ b: CGFloat) -> CGPoint { CGPoint(x: m.x + (u.x * a + s.x * b) * size, y: m.y + (u.y * a + s.y * b) * size) }
        c.setFillColor(hexColor(color, alpha).cgColor); c.addLines(between: [at(0.55, 0), at(-0.45, 0.36), at(-0.2, 0), at(-0.45, -0.36)]); c.closePath(); c.fillPath()
    }
    /// Wind barb: the staff points into the wind; half a feather is 2.5 km/h, a whole one 5, a flag 25.
    @inline(never) func barb(_ m: CGPoint, _ d: V2, _ size: CGFloat, _ color: Int, _ alpha: CGFloat) {
        let kmh = length(d) * 3.6
        if kmh < 1.5 { c.setStrokeColor(hexColor(color, alpha).cgColor); c.setLineWidth(1); c.strokeEllipse(in: CGRect(x: m.x - 2, y: m.y - 2, width: 4, height: 4)); return }
        let l = length(d), u = CGPoint(x: CGFloat(-d.x / l), y: CGFloat(d.y / l)), s = CGPoint(x: u.y, y: -u.x)
        func at(_ a: CGFloat, _ b: CGFloat) -> CGPoint { CGPoint(x: m.x + u.x * a + s.x * b, y: m.y + u.y * a + s.y * b) }
        line([at(-size * 0.5, 0), at(size * 0.5, 0)], color, 1.2, alpha)
        var left = Int((kmh / 2.5).rounded()), y = size * 0.5
        while left >= 10 { c.setFillColor(hexColor(color, alpha).cgColor); c.addLines(between: [at(y, 0), at(y - size * 0.1, size * 0.36), at(y - size * 0.2, 0)]); c.closePath(); c.fillPath(); left -= 10; y -= size * 0.24 }
        while left >= 2 { line([at(y, 0), at(y + size * 0.1, size * 0.36)], color, 1.2, alpha); left -= 2; y -= size * 0.15 }
        if left == 1 { line([at(y, 0), at(y + size * 0.05, size * 0.19)], color, 1.2, alpha) }
    }
}

/// An instrument drawn into a picture a few times a second, on a queue of its own.
final class Canvas: SKSpriteNode {
    private static let queue = DispatchQueue(label: "instruments", qos: .userInitiated)
    private let lock = NSLock()
    private var ready: CGImage?, busy = false, due: Float = -100
    /// `draw` runs on another thread: give it plain values only.
    func refresh(_ now: Float, every: Float, _ size: CGSize, scale: CGFloat, _ draw: @escaping (Pen) -> Void) {
        lock.lock(); let img = ready; ready = nil; let wait = busy; lock.unlock()
        if let img { texture = SKTexture(cgImage: img) }
        self.size = CGSize(width: size.width * scale, height: size.height * scale)
        if wait || (now - due < every && now >= due) { return }
        due = now; busy = true
        Canvas.queue.async { [self] in
            let k = scale * 2, w = Int(size.width * k), h = Int(size.height * k)
            var out: CGImage?
            if w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                c.scaleBy(x: k, y: k)
                NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
                draw(Pen(c: c))
                NSGraphicsContext.restoreGraphicsState()
                out = c.makeImage()
            }
            lock.lock(); ready = out; busy = false; lock.unlock()
        }
    }
    func hurry() { due = -100 }
    /// Waits for pictures still being drawn, before the program ends.
    static func finish() { queue.sync {} }
}

private let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
/// Where a wind comes from, in degrees and letters. x is east, y south.
func from(_ d: V2) -> (deg: Int, name: String) {
    let a = (atan2(-d.x, d.y) * 57.29578 + 360).truncatingRemainder(dividingBy: 360)
    return (Int(a.rounded()) % 360, points[Int((a / 45).rounded()) % 8])
}
/// Where it goes to.
func to(_ d: V2) -> (deg: Int, name: String) { from(-d) }
private func signed(_ v: Float) -> String { String(format: "%+.1f", abs(v) < 0.05 ? 0 : v).replacingOccurrences(of: "-", with: "\u{2212}") }

/// Speed, climb, height, hands and risers in one place.
struct Cluster {
    static let size = CGSize(width: 540, height: 158)
    var speed: Float, ground: Float, vy: Float, mean: Float, alt: Float, agl: Float, glide: Float, g: Float
    var brakeL: Float, brakeR: Float, bar: Float, weight: Float, loadL: Float, loadR: Float, slackL: Float, slackR: Float, tuckL: Float, tuckR: Float
    var boosts: Int, maxBoosts: Int, boosting: Bool

    func draw(_ p: Pen) {
        let S = Cluster.size, m = CGPoint(x: S.width / 2, y: 80)
        p.panel(CGRect(x: 0, y: 0, width: S.width, height: S.height), 20)
        // Vario: zero at the top, climb to the right
        func turn(_ v: Float) -> CGFloat { CGFloat(clamp(v, -8, 8)) * 15.5 }
        p.arc(m, 62, -124, 124, Theme.cream, 7, 0.12)
        let up = vy > 0.15, danger = vy < -5
        p.arc(m, 62, 0, turn(vy), up ? Theme.orange : danger ? Theme.bad : Theme.cool, 7)
        if up { p.arc(m, 62, turn(vy) * 0.6, turn(vy), Theme.amber, 7) }
        for v in stride(from: Float(-8), through: 8, by: 2) {
            let a = turn(v) * .pi / 180, s = CGPoint(x: sin(a), y: cos(a)), long: CGFloat = v == 0 ? 11 : 6
            p.line([CGPoint(x: m.x + s.x * 53, y: m.y + s.y * 53), CGPoint(x: m.x + s.x * (53 - long), y: m.y + s.y * (53 - long))], Theme.cream, v == 0 ? 2 : 1, v == 0 ? 0.9 : 0.4)
        }
        let a = turn(mean) * .pi / 180, s = CGPoint(x: sin(a), y: cos(a))          // twenty-second average
        p.line([CGPoint(x: m.x + s.x * 57, y: m.y + s.y * 57), CGPoint(x: m.x + s.x * 71, y: m.y + s.y * 71)], Theme.cream, 3)
        p.number(signed(vy), m.x, m.y - 14, 35, danger ? Theme.bad : Theme.cream, .center)
        p.text("m/s", m.x, m.y - 28, 11, Theme.dim, .center)
        p.text("average \(signed(mean))", m.x, m.y - 45, 12.5, Theme.amber, .center)
        if g > 1.35 { p.number(String(format: "%.1f G", g), m.x, m.y + 21, 14, g > 3 ? Theme.bad : Theme.amber, .center) }

        p.text("Speed", 22, 128, 12, Theme.dim)
        p.number("\(Int(speed * 3.6))", 20, 84, 44, Theme.cream)
        p.text("km/h", 24 + CGFloat("\(Int(speed * 3.6))".count) * 23.5, 91, 12, Theme.dim)
        p.text("ground", 22, 64, 12, Theme.dim); p.number("\(Int(ground * 3.6))", 118, 63, 15, Theme.cream, .right)
        p.text("glide", 22, 46, 12, Theme.dim); p.number(glide > 0 && glide < 99 ? String(format: "%.1f", glide) : "\u{2013}", 118, 45, 15, Theme.cream, .right)

        let r = S.width - 20
        p.text("Altitude", r - 2, 128, 12, Theme.dim, .right)
        p.text("m", r, 91, 12, Theme.dim, .right)
        p.number("\(Int(alt))", r - 14, 84, 44, Theme.cream, .right)
        p.text("above ground", r - 48, 64, 12, Theme.dim, .right); p.number("\(max(0, Int(agl)))", r, 63, 15, agl < 40 ? Theme.amber : Theme.cream, .right)
        if maxBoosts > 0 {
            p.text("boost  E", r - 48, 46, 12, Theme.dim, .right)
            for k in 0..<maxBoosts { p.box(CGRect(x: r - 12 - CGFloat(k) * 16, y: 48, width: 12, height: 10), k < boosts ? (boosting ? Theme.amber : Theme.orange) : Theme.faint, k < boosts ? 1 : 0.35, 3) }
        }

        // Risers: how much weight hangs on each side. An empty one means slack lines.
        for (x, load, slack, tuck) in [(m.x - 92, loadL, slackL, tuckL), (m.x + 92, loadR, slackR, tuckR)] {
            let h: CGFloat = 86, y: CGFloat = 46, v = CGFloat(clamp(load / 3, 0, 1)) * h, hurt = slack > 0.25 || tuck > 0.2
            p.box(CGRect(x: x - 4, y: y, width: 8, height: h), hurt ? Theme.bad : Theme.cream, hurt ? 0.45 : 0.13, 4)
            p.box(CGRect(x: x - 4, y: y, width: 8, height: max(v, 5)), load > 2.4 ? Theme.bad : Theme.orange, 1, 4)
            p.line([CGPoint(x: x - 7, y: y + h / 3), CGPoint(x: x + 7, y: y + h / 3)], Theme.cream, 1.5, 0.8)      // level flight
        }
        // Hands and feet
        func pull(_ x: CGFloat, _ w: CGFloat, _ v: Float, _ name: String, fromRight: Bool, _ color: Int) {
            p.box(CGRect(x: x, y: 14, width: w, height: 7), Theme.cream, 0.13, 3.5)
            let f = CGFloat(v) * w; if f > 1 { p.box(CGRect(x: fromRight ? x + w - f : x, y: 14, width: f, height: 7), color, 1, 3.5) }
            p.text(name, fromRight ? x + w : x, 23, 11, Theme.dim, fromRight ? .right : .left)
        }
        func brake(_ v: Float) -> Int { v > 0.9 ? Theme.bad : v > 0.6 ? Theme.amber : Theme.orange }
        pull(22, 128, brakeL, "left brake", fromRight: false, brake(brakeL)); pull(r - 128, 128, brakeR, "right brake", fromRight: true, brake(brakeR))
        pull(m.x - 58, 116, bar, "", fromRight: false, Theme.amber)
        p.text("speed bar", m.x, 0.5, 10.5, Theme.dim, .center)
        p.box(CGRect(x: m.x - 3 + CGFloat(weight) * 55, y: 10, width: 6, height: 15), Theme.cream, 1, 3)
    }
}

/// The wind here, what it is made of, and how to read it.
struct WindPanel {
    static let size = CGSize(width: 250, height: 404)
    var parts: Air.Parts, heading: Float, air: Float, track: V2
    /// Height above the ground near the landing field, 999 elsewhere.
    var agl: Float

    /// What the air is doing here, and what a pilot does about it.
    var reading: (title: String, a: String, b: String) {
        let t = parts.steady, w = V2(t.x, t.z), kmh = length(w) * 3.6, weather = V2(parts.weather.x, parts.weather.z), valley = V2(parts.valley.x, parts.valley.z)
        if agl < 130, kmh > 4, parts.thermal.y < 0.8 { return ("Low: plan to land facing \(from(w).name)", "Touch down against the wind:", "you arrive slower and softer") }
        if parts.lee.y < -0.45 { return ("Behind a ridge: sinking air", "Rough on this side of the hill.", "Fly out towards \(from(weather).name), into the wind") }
        if parts.thermal.y > 0.6 { return ("In a thermal, \(signed(parts.thermal.y)) m/s", "Circle here. It leans with the wind,", "so drift towards \(to(w).name) as you climb") }
        if parts.thermal.y < -0.2 { return ("Sinking ring of a thermal", "Rising air is very close:", "push through and feel for the lift") }
        if parts.ridge.y > 0.4 { return ("Ridge lift, \(signed(parts.ridge.y)) m/s", "Wind from \(from(w).name) climbs this slope.", "Fly back and forth along it") }
        if parts.slope.y > 0.25 { return ("Sunny slope: air creeps up", "The sun warms this face.", "Stay close along it") }
        if parts.slope.y < -0.25 { return ("Shaded slope: air slides down", "Cold air drains off this face.", "Look for a side in the sun") }
        if length(valley) > max(length(weather), 0.8) { return ("Valley breeze from \(from(valley).name)", "Warm mountains draw air up the", "valley. Strongest low, in the afternoon") }
        if length(weather) > 0.8 { return ("Weather wind from \(from(weather).name)", "Slopes that face \(from(weather).name) lift,", "the far sides sink") }
        return ("Calm air", "Look for birds, growing clouds", "and dark or sunny ground")
    }

    func draw(_ p: Pen) {
        let S = WindPanel.size
        p.panel(CGRect(x: 0, y: 0, width: S.width, height: S.height), 18, Theme.solid)
        let t = parts.steady, w = V2(t.x, t.z), kmh = length(w) * 3.6, m = CGPoint(x: 74, y: S.height - 78), f = from(w), R: CGFloat = 50
        // Wind rose, north up. Every arrow comes in from the side its wind blows from.
        p.arc(m, R, 0, 359.9, Theme.cream, 1.5, 0.25)
        for k in 0..<24 where k % 6 != 0 { let a = CGFloat(k) * .pi / 12; p.line([CGPoint(x: m.x + sin(a) * R, y: m.y + cos(a) * R), CGPoint(x: m.x + sin(a) * (R - 3.5), y: m.y + cos(a) * (R - 3.5))], Theme.cream, 1, 0.35) }
        for (n, x, y) in [("N", 0, 1), ("E", 1, 0), ("S", 0, -1), ("W", -1, 0)] as [(String, CGFloat, CGFloat)] { p.text(n, m.x + x * 61, m.y + y * 61 - 7, 12, n == "N" ? Theme.amber : Theme.dim, .center) }
        func blow(_ v: V2, _ color: Int, _ width: CGFloat, _ aside: CGFloat) {
            let l = length(v); if l < 0.28 { return }
            let u = v / l, d = CGPoint(x: CGFloat(u.x), y: CGFloat(-u.y)), s = CGPoint(x: -d.y * aside, y: d.x * aside)
            func at(_ r: CGFloat) -> CGPoint { CGPoint(x: m.x - d.x * r + s.x, y: m.y - d.y * r + s.y) }
            p.line([at(R - 3), at(26)], color, width); p.arrow(at(22), u, 7 + width * 2.2, color)
        }
        let weather = V2(parts.weather.x, parts.weather.z), valley = V2(parts.valley.x, parts.valley.z)
        // Winds from the same side stand next to each other
        blow(weather, Theme.weather, 2, length(w) > 0.28 && length(weather) > 0.28 && dot(normalize(weather), normalize(w)) > 0.93 ? 9 : 0)
        blow(valley, Theme.valley, 2, length(w) > 0.28 && length(valley) > 0.28 && dot(normalize(valley), normalize(w)) > 0.93 ? -9 : 0)
        blow(w, Theme.orange, 4.5, 0)
        // Where you look
        p.arrow(CGPoint(x: m.x + CGFloat(sin(heading)) * (R + 1), y: m.y + CGFloat(cos(heading)) * (R + 1)), V2(sin(heading), -cos(heading)), 12, Theme.good)
        p.number("\(Int(kmh.rounded()))", m.x, m.y - 8, 22, Theme.cream, .center); p.text("km/h", m.x, m.y - 17, 9, Theme.dim, .center)

        let x: CGFloat = 150, r = S.width - 14
        p.text("Wind", x, S.height - 34, 15, Theme.cream, .left, Theme.strong)
        p.text(kmh > 1 ? "from \(f.name) \(f.deg)°" : "calm", x, S.height - 52, 12, Theme.orange)
        let g = length(track), nose = V2(sin(heading), -cos(heading)), off = g > 1 ? atan2(nose.x * track.y - nose.y * track.x, dot(nose, track)) * 57.3 : 0, head = -dot(w, nose) * 3.6
        for (k, row) in [(head >= 0 ? "against" : "behind", "\(Int(abs(head).rounded()))"), ("ground", "\(Int(g * 3.6))"), ("drift", "\(Int(abs(off).rounded()))°\(abs(off) < 2 ? "" : off > 0 ? " R" : " L")"), ("gusts", String(format: "±%.0f", parts.rough * 1.6 * 3.6))].enumerated() {
            let y = S.height - 76 - CGFloat(k) * 17
            p.text(row.0, x, y, 12, Theme.dim); p.number(row.1, r, y - 1, 14, k == 3 && parts.rough > 1 ? Theme.bad : Theme.cream, .right)
        }
        // The parts, strongest marked
        let rows: [(String, V3, Int)] = [("Weather wind", parts.weather, Theme.weather), ("Valley breeze", parts.valley, Theme.valley), ("Slope breeze", parts.slope, Theme.amber), ("Ridge lift", parts.ridge, Theme.amber), ("Lee side", parts.lee, Theme.cool), ("Thermal", parts.thermal, Theme.orange)]
        let best = rows.indices.max { length(rows[$0].1) < length(rows[$1].1) }!
        p.text("km/h", 188, 237, 10, Theme.faint, .right); p.text("up m/s", r, 237, 10, Theme.faint, .right)
        for (k, row) in rows.enumerated() {
            let y = 215 - CGFloat(k) * 24, v = row.1, level = V2(v.x, v.z), big = length(v), on = big > 0.25
            if k == best, on { p.box(CGRect(x: 8, y: y - 5, width: S.width - 16, height: 23), Theme.orange, 0.24, 7) }
            if length(level) > 0.2 { p.arrow(CGPoint(x: 23, y: y + 7), level, 14, row.2, on ? 1 : 0.5) } else if abs(v.y) > 0.15 { p.arrow(CGPoint(x: 23, y: y + 7), V2(0, v.y > 0 ? -1 : 1), 14, v.y > 0 ? Theme.orange : Theme.cool) } else { p.box(CGRect(x: 21, y: y + 5.5, width: 4, height: 4), row.2, 0.6, 2) }
            p.text(row.0, 38, y, 12.5, on ? Theme.cream : Theme.faint)
            p.number(length(level) > 0.14 ? "\(Int((length(level) * 3.6).rounded()))" : "\u{2013}", 188, y - 1, 14, on ? Theme.cream : Theme.faint, .right)
            p.number(abs(v.y) > 0.05 ? signed(v.y) : "\u{2013}", r, y - 1, 14, v.y > 0.05 ? Theme.amber : v.y < -0.05 ? Theme.cool : Theme.faint, .right)
        }
        // In plain words
        let say = reading
        p.box(CGRect(x: 8, y: 8, width: S.width - 16, height: 66), Theme.cream, 0.08, 10)
        p.text(say.title, 18, 51, 13, Theme.amber, .left, Theme.strong)
        p.text(say.a, 18, 32, 12, Theme.cream); p.text(say.b, 18, 15, 12, Theme.cream)
    }
}

/// The air ahead, cut open from the side along your heading: ground, thermals, sinking air, cloud base and the winds at each height.
/// It asks the same model that moves the wing.
struct AirSlice {
    static let size = CGSize(width: 338, height: 258)
    static let back: Float = 600, front: Float = 2400
    var world: World, pos: V3, heading: Float, time: Float, share: Float

    func draw(_ p: Pen) {
        let S = AirSlice.size, area = CGRect(x: 44, y: 48, width: S.width - 58, height: S.height - 84), air = world.air!, nose = V2(sin(heading), -cos(heading)), side = V2(-nose.y, nose.x)
        let here = V2(pos.x, pos.z), long = AirSlice.back + AirSlice.front, hour = Air.hour(share), base = air.base(hour)
        func place(_ d: Float) -> V2 { here + nose * d }
        let steps = 66, ground = (0...steps).map { k -> Float in let q = place(Float(k) / Float(steps) * long - AirSlice.back); return max(world.raw(q), 0) }
        // From the lowest ground, or from well below you over deep valleys, up to the clouds
        let low = max(ground.min()! - 40, pos.y - 1500), high = max(min(base + 120, pos.y + 1500), pos.y + 260, low + 700)
        func X(_ d: Float) -> CGFloat { area.minX + CGFloat((d + AirSlice.back) / long) * area.width }
        func Y(_ y: Float) -> CGFloat { area.minY + CGFloat((y - low) / (high - low)) * area.height }
        p.panel(CGRect(origin: .zero, size: S), 18, Theme.solid)
        p.c.saveGState(); p.c.clip(to: area)
        // Rising and sinking air, live
        let cols = 38, rows = 15, cw = area.width / CGFloat(cols), ch = area.height / CGFloat(rows)
        for i in 0..<cols {
            let d = (Float(i) + 0.5) / Float(cols) * long - AirSlice.back, q = place(d), g = max(world.raw(q), 0)
            for j in 0..<rows {
                let y = low + (Float(j) + 0.5) / Float(rows) * (high - low)
                if y < g + 4 || y > base + 60 { continue }
                let v = air.sample(V3(q.x, y, q.y), time, share).steady.y
                if abs(v) < 0.25 { continue }
                let t = CGFloat(clamp(abs(v) / 4.5, 0, 1)), col = v > 0 ? NSColor(srgbRed: 0.80 + 0.20 * t, green: 0.26 + 0.46 * t, blue: 0.06 + 0.20 * t * t, alpha: 0.32 + 0.60 * t) : NSColor(srgbRed: 0.24, green: 0.36, blue: 0.72, alpha: 0.22 + 0.60 * t)
                p.c.setFillColor(col.cgColor); p.c.fill(CGRect(x: area.minX + CGFloat(i) * cw, y: area.minY + CGFloat(j) * ch, width: cw + 0.4, height: ch + 0.4))
            }
        }
        // Heart of each thermal this cut passes through, and the cloud it feeds
        for k in world.thermals.indices {
            let foot = world.thermals[k].c - here, d = dot(foot, nose)
            if d < -1200 || d > AirSlice.front + 700 || abs(dot(foot, side)) > 900 { continue }
            var line: [CGPoint] = []
            for s in 0...9 {
                let y = max(low, world.height(world.thermals[k].c.x, world.thermals[k].c.y)) + (base - max(low, 0)) * Float(s) / 9, c = air.core(k, at: y, time, share), o = c.c - here
                if c.power > 0.12, y < base, abs(dot(o, side)) < c.radius * 1.5 { line.append(CGPoint(x: X(dot(o, nose)), y: Y(y))) }
            }
            if line.count > 1 { p.line(line, Theme.cream, 1.4, 0.75, dash: [2, 4]) }
            let top = air.core(k, at: base - 110, time, share), o = top.c - here
            if top.power > 0.1, abs(dot(o, side)) < 420 {
                let x = X(dot(o, nose)), y = Y(base), r = CGFloat(8 + 9 * min(top.power, 1))
                p.c.setFillColor(hexColor(Theme.cream, 0.88).cgColor)
                for (a, b, s) in [(-0.9, 0.35, 0.62), (0, 0.6, 0.9), (0.95, 0.35, 0.6)] as [(CGFloat, CGFloat, CGFloat)] { p.c.fillEllipse(in: CGRect(x: x + a * r - s * r, y: y + b * r - s * r * 0.7, width: 2 * s * r, height: 1.4 * s * r)) }
            }
        }
        p.line([CGPoint(x: area.minX, y: Y(base)), CGPoint(x: area.maxX, y: Y(base))], Theme.cream, 1.2, 0.7, dash: [1, 5])
        // Ground
        let hill = ground.enumerated().map { CGPoint(x: X(Float($0.offset) / Float(steps) * long - AirSlice.back), y: Y($0.element)) }
        p.c.setFillColor(hexColor(0x2E2013, 0.97).cgColor); p.c.addLines(between: [CGPoint(x: area.minX, y: area.minY - 2)] + hill + [CGPoint(x: area.maxX, y: area.minY - 2)]); p.c.closePath(); p.c.fillPath()
        p.line(hill, Theme.amber, 1.6, 0.9)
        // Winds at each height, seen from the side: longer is stronger
        for d in [Float(-300), 900, 2050] {
            let q = place(d), g = max(world.raw(q), 0)
            for j in 0..<5 {
                let y = low + (Float(j) + 0.5) / 5 * (high - low)
                if y < g + 25 { continue }
                let a = air.sample(V3(q.x, y, q.y), time, share)
                for (v, color, up) in [(a.weather, Theme.weather, CGFloat(3.5)), (a.valley, Theme.valley, -3.5)] {
                    let along = dot(V2(v.x, v.z), nose), l = CGFloat(clamp(along * 3.6 * 1.7, -40, 40)), m = CGPoint(x: X(d), y: Y(y) + up)
                    if abs(l) < 3 { continue }
                    p.line([CGPoint(x: m.x - l / 2, y: m.y), CGPoint(x: m.x + l / 2, y: m.y)], 0x1A0F08, 4, 0.55); p.line([CGPoint(x: m.x - l / 2, y: m.y), CGPoint(x: m.x + l / 2, y: m.y)], color, 1.9)
                    p.arrow(CGPoint(x: m.x + l / 2, y: m.y), V2(along, 0), 9, color)
                }
            }
        }
        // You
        p.c.setFillColor(hexColor(Theme.good).cgColor); p.c.setStrokeColor(hexColor(0x1A0F08).cgColor); p.c.setLineWidth(1.5)
        let me = CGPoint(x: X(0), y: Y(clamp(pos.y, low, high)))
        p.c.addArc(center: CGPoint(x: me.x, y: me.y - 2), radius: 9, startAngle: 0.25, endAngle: .pi - 0.25, clockwise: false); p.c.closePath(); p.c.drawPath(using: .fillStroke)
        p.c.fillEllipse(in: CGRect(x: me.x - 2.5, y: me.y - 6, width: 5, height: 5))
        p.c.restoreGState()

        // Scales
        let step: Float = high - low > 1600 ? 500 : 250
        var a = ceil((low + world.seaLevel) / step) * step
        while a - world.seaLevel < high { p.number("\(Int(a))", area.minX - 6, Y(a - world.seaLevel) - 6, 11, Theme.dim, .right); a += step }
        for (d, name) in [(Float(0), "you"), (1000, "1 km"), (2000, "2 km")] { p.text(name, X(d), 32, 11, d == 0 ? Theme.good : Theme.dim, .center) }
        p.text("Air ahead", 16, S.height - 27, 15, Theme.cream, .left, Theme.strong)
        p.text("looking \(to(nose).name)", 94, S.height - 26, 12, Theme.dim)
        p.text("B  whole day", S.width - 16, S.height - 26, 12, Theme.amber, .right)
        // Key
        var x: CGFloat = 16
        for (name, color, arrow) in [("weather", Theme.weather, true), ("valley", Theme.valley, true), ("rising", Theme.orange, false), ("sinking", 0x4A66C0, false)] {
            if arrow { p.line([CGPoint(x: x, y: 18), CGPoint(x: x + 10, y: 18)], color, 2); p.arrow(CGPoint(x: x + 12, y: 18), V2(1, 0), 9, color) } else { p.box(CGRect(x: x + 3, y: 13, width: 11, height: 11), color, 1, 2.5) }
            p.text(name, x + 20, 11, 11.5, Theme.dim)
            x += 20 + CGFloat(name.count) * 6.1 + 15
        }
    }
}

/// The day's air over this place: hours across, altitude up.
struct Windgram {
    var air: Air, sea: Float, hour: Float, y: Float, ground: Float, launch: Float, trace: [V2], full: Bool
    /// Pointer inside the picture, 0 to 1.
    var at: CGPoint?
    static let small = CGSize(width: 330, height: 196), large = CGSize(width: 980, height: 560)
    static let first: Float = 9, last: Float = 21

    func draw(_ p: Pen) {
        let S = full ? Windgram.large : Windgram.small, low = air.w.lz.y, high = air.base(15) * 1.10 + 60, k: CGFloat = full ? 1.45 : 1
        p.panel(CGRect(origin: .zero, size: S), 18, full ? Theme.solid.withAlphaComponent(0.985) : Theme.glass)
        let area = CGRect(x: 46 * k, y: 24 * k, width: S.width - 46 * k - 16, height: S.height - (full ? 128 : 58))
        func X(_ h: Float) -> CGFloat { area.minX + CGFloat((h - Windgram.first) / (Windgram.last - Windgram.first)) * area.width }
        func Y(_ y: Float) -> CGFloat { area.minY + CGFloat((y - low) / (high - low)) * area.height }
        // Climb: from ember to amber
        let cols = full ? 72 : 36, rows = full ? 40 : 20, cw = area.width / CGFloat(cols), ch = area.height / CGFloat(rows)
        for i in 0..<cols { for j in 0..<rows {
            let h = Windgram.first + (Float(i) + 0.5) / Float(cols) * (Windgram.last - Windgram.first), y = low + (Float(j) + 0.5) / Float(rows) * (high - low), c = air.forecast(h, y).climb
            if c <= 0.1 { continue }
            let t = CGFloat(clamp(c / 4.2, 0, 1)), col = NSColor(srgbRed: 0.62 + 0.38 * min(t * 1.6, 1), green: 0.16 + 0.60 * t * t + 0.06 * t, blue: 0.05 + 0.24 * t * t * t, alpha: 0.30 + 0.62 * t)
            p.c.setFillColor(col.cgColor); p.c.fill(CGRect(x: area.minX + CGFloat(i) * cw, y: area.minY + CGFloat(j) * ch, width: cw + 0.3, height: ch + 0.3))
        } }
        for h in stride(from: Windgram.first, through: Windgram.last, by: full ? 1 : 3) {
            p.line([CGPoint(x: X(h), y: area.minY), CGPoint(x: X(h), y: area.maxY)], Theme.cream, 0.7, 0.10)
            p.number("\(Int(h))", X(h), area.minY - 15 * k, 11 * k, Theme.dim, .center)
        }
        let step: Float = high - low > 2400 ? 1000 : full ? 200 : 400
        var a = (ceil((low + sea) / step) * step)
        while a - sea < high { p.line([CGPoint(x: area.minX, y: Y(a - sea)), CGPoint(x: area.maxX, y: Y(a - sea))], Theme.cream, 0.7, 0.10); p.number("\(Int(a))", area.minX - 6, Y(a - sea) - 6 * k, 10.5 * k, Theme.dim, .right); a += step }
        // Wind at each height
        for h in stride(from: Windgram.first + (full ? 0.75 : 1.2), to: Windgram.last, by: full ? 1.5 : 2.4) { for j in 0..<(full ? 9 : 5) {
            let y = low + (Float(j) + 0.6) / Float(full ? 9 : 5) * (high - low)
            p.barb(CGPoint(x: X(h), y: Y(y)), air.forecast(h, y).wind, full ? 25 : 15, Theme.cream, 0.88)
        } }
        // Cloud base, launch, ground below, and now
        p.line((0...40).map { let h = Windgram.first + Float($0) / 40 * (Windgram.last - Windgram.first); return CGPoint(x: X(h), y: Y(air.base(h))) }, Theme.cream, 1.6 * k, 0.9, dash: [1, 5])
        p.text("cloud base", area.maxX - 4, min(Y(air.base(20.5)) + 3, area.maxY - 2), 10.5 * k, Theme.cream, .right)
        p.line([CGPoint(x: area.minX, y: Y(launch)), CGPoint(x: area.maxX, y: Y(launch))], Theme.amber, 1, 0.5, dash: [5, 5])
        if full { p.text("launch", area.minX + 6, Y(launch) + 3, 13, Theme.amber) }
        p.box(CGRect(x: area.minX, y: area.minY, width: area.width, height: max(Y(ground) - area.minY, 2)), 0x2A1B10, 0.62, 0)
        p.line([CGPoint(x: area.minX, y: max(Y(ground), area.minY + 1)), CGPoint(x: area.maxX, y: max(Y(ground), area.minY + 1))], Theme.faint, 1.5)
        p.line([CGPoint(x: X(hour), y: area.minY), CGPoint(x: X(hour), y: area.maxY)], Theme.orange, 1.8 * k)
        p.line(trace.map { CGPoint(x: X($0.x), y: Y(clamp($0.y, low, high))) }, 0x1A0F08, 4 * k, 0.8); p.line(trace.map { CGPoint(x: X($0.x), y: Y(clamp($0.y, low, high))) }, Theme.cream, 2 * k)
        p.c.setFillColor(hexColor(Theme.cream).cgColor); p.c.fillEllipse(in: CGRect(x: X(hour) - 4 * k, y: Y(clamp(y, low, high)) - 4 * k, width: 8 * k, height: 8 * k))

        func clock(_ h: Float) -> String { String(format: "%d:%02d", Int(h), Int((h - floor(h)) * 60)) }
        let here = air.forecast(hour, y), top = S.height - (full ? 42 : 25)
        p.text("Windgram", 16, top, full ? 22 : 14, Theme.cream, .left, Theme.strong)
        p.number(clock(hour), S.width - 16, top, full ? 22 : 15, Theme.orange, .right)
        if !full { p.text("climb \(String(format: "%.1f", here.climb)) m/s up here", 90, top + 1, 11.5, Theme.dim); return }
        p.text("Orange cells: how fast you can climb.  Barbs: wind, one feather is 5 km/h.  White: your flight.", 16, top - 24, 13, Theme.dim)
        p.text("B to go back to flying", S.width - 16, top - 24, 13, Theme.amber, .right)
        // Exact values under the pointer
        let q = at.map { CGPoint(x: $0.x * S.width, y: $0.y * S.height) }.flatMap { area.contains($0) ? $0 : nil }
        let h1 = q.map { Windgram.first + Float(($0.x - area.minX) / area.width) * (Windgram.last - Windgram.first) } ?? hour, y1 = q.map { low + Float(($0.y - area.minY) / area.height) * (high - low) } ?? y
        let v = air.forecast(h1, y1), d = from(v.wind)
        if let q { p.line([CGPoint(x: q.x, y: area.minY), CGPoint(x: q.x, y: area.maxY)], Theme.cream, 1, 0.5); p.line([CGPoint(x: area.minX, y: q.y), CGPoint(x: area.maxX, y: q.y)], Theme.cream, 1, 0.5) }
        let line = "\(q == nil ? "Here, now" : "At the pointer"):  \(clock(h1))   \(Int(y1 + sea)) m   wind \(Int((length(v.wind) * 3.6).rounded())) km/h from \(d.name) (\(d.deg)°)   climb \(String(format: "%.1f", v.climb)) m/s   cloud base \(Int(air.base(h1) + sea)) m"
        p.box(CGRect(x: 14, y: top - 60, width: S.width - 28, height: 28), Theme.orange, 0.22, 8)
        p.text(line, 24, top - 54, 14.5, Theme.cream)
    }
}
