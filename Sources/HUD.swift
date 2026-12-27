import SpriteKit

final class HUD: SKScene {
    private let score = HUD.label(34, .left), sub = HUD.label(15, .left), time = HUD.label(20, .center)
    private let alt = HUD.label(30, .left), spd = HUD.label(30, .left), altC = HUD.label(12, .left), spdC = HUD.label(12, .left)
    private let toastL = HUD.label(34, .center), toastS = HUD.label(17, .center), low = HUD.label(20, .center)
    private let varioT = HUD.label(18, .center), varioBar = SKSpriteNode(color: .white, size: CGSize(width: 18, height: 1))
    private let varioBG = SKShapeNode(rectOf: CGSize(width: 26, height: 208), cornerRadius: 13)
    private let varioMid = SKSpriteNode(color: NSColor(white: 1, alpha: 0.8), size: CGSize(width: 26, height: 2))
    private let map = SKNode(), mapCrop = SKCropNode(), mapInner = SKNode()
    private let me = SKShapeNode()
    private var dots: [SKShapeNode] = [], rings: [SKShapeNode] = []
    private let panel = SKNode(), panelBG = SKShapeNode()
    private let flying = SKNode(), backA = HUD.card(190, 66), backB = HUD.card(170, 116), backC = HUD.card(72, 32)
    private var lzDot = SKShapeNode()
    private let boostL = HUD.label(18, .left), backD = HUD.card(170, 34)
    let hangar = Hangar(), atlas = Atlas(), coach = Coach()
    private let controls = Controls(), gL = HUD.label(20, .center)
    private let tunnel = SKSpriteNode(texture: SKTexture(image: HUD.tunnelImage))
    private var gray: CGFloat = 0
    // MARK: Peak names and lens glare
    private var names: [SKLabelNode] = []
    private let flare = SKNode()
    private static let glow = SKTexture(image: NSImage(size: NSSize(width: 128, height: 128), flipped: false) { r in
        NSGradient(colorsAndLocations: (NSColor(srgbRed: 1, green: 0.95, blue: 0.84, alpha: 0.9), 0), (NSColor(srgbRed: 1, green: 0.85, blue: 0.62, alpha: 0.28), 0.25), (NSColor(srgbRed: 1, green: 0.7, blue: 0.45, alpha: 0), 1))!
            .draw(in: NSBezierPath(rect: r), relativeCenterPosition: .zero)
        return true
    })
    func label(_ list: [(name: String, at: V2, alpha: Float)]) {
        var used: [CGPoint] = []
        for (i, l) in names.enumerated() {
            guard i < list.count else { l.isHidden = true; continue }
            let p = CGPoint(x: size.width * CGFloat(list[i].at.x), y: size.height * CGFloat(list[i].at.y) + 26)
            let clash = used.contains { abs($0.x - p.x) < 165 && abs($0.y - p.y) < 22 } || p.y > size.height - 60 || (p.x > size.width - 230 && p.y > size.height - 230)
            l.isHidden = clash
            if clash { continue }
            used.append(p)
            l.position = p; l.alpha = CGFloat(list[i].alpha)
            if l.text != list[i].name { l.text = list[i].name }
        }
    }
    /// Glare around the sun, and ghosts across the middle of the picture.
    func glare(at s: V2?, _ strength: Float) {
        let want = s == nil ? 0 : CGFloat(strength)
        flare.alpha += (want - flare.alpha) * 0.15
        guard let s else { return }
        let c = CGPoint(x: size.width / 2, y: size.height / 2), d = CGPoint(x: size.width * CGFloat(s.x) - c.x, y: size.height * CGFloat(s.y) - c.y)
        for (n, k) in zip(flare.children, [1, 1, 0.45, -0.35, -0.7, -1.15] as [CGFloat]) { n.position = CGPoint(x: c.x + d.x * k, y: c.y + d.y * k) }
    }
    private let guide = SKNode(), guideL = HUD.label(15, .center), guideMark = SKShapeNode()
    /// Points at a gap: where it is on screen (0...1, y up) and how far.
    func point(at s: V2?, _ dist: Float, gold: Bool) {
        guide.isHidden = s == nil
        guard let s else { return }
        // Clear of the score, map and instruments
        guide.position = CGPoint(x: size.width * CGFloat(clamp(s.x, 0.14, 0.86)), y: size.height * CGFloat(clamp(s.y, 0.36, 0.86)))
        guideL.text = "\(Int(dist / 10) * 10) m"
        for l in [guideL] { l.fontColor = hexColor(gold ? 0xFFD35A : 0xFFFFFF) }
        guideMark.fillColor = hexColor(gold ? 0xFFC21A : 0xFF5A1F)
        guide.alpha = CGFloat(smooth(35, 90, dist))
    }
    private var toastUntil: Float = 0
    private let mapR: CGFloat = 92
    private var mapScale: CGFloat = 0.075

    static let tunnelImage: NSImage = NSImage(size: NSSize(width: 256, height: 256), flipped: false) { r in
        NSGradient(colorsAndLocations: (NSColor(white: 0, alpha: 0), 0), (NSColor(white: 0, alpha: 0), 0.42), (NSColor(white: 0, alpha: 1), 1))!
            .draw(in: NSBezierPath(rect: r), relativeCenterPosition: .zero)
        return true
    }
    static func card(_ w: CGFloat, _ h: CGFloat) -> SKShapeNode {
        let c = SKShapeNode(rect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: 14)
        c.fillColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.16, alpha: 0.8)
        c.strokeColor = .clear
        c.zPosition = -1
        return c
    }
    static func label(_ s: CGFloat, _ a: SKLabelHorizontalAlignmentMode, bold: Bool = true) -> SKLabelNode {
        let l = SKLabelNode(fontNamed: bold ? "AvenirNext-Bold" : "AvenirNext-DemiBold")
        l.fontSize = s
        l.horizontalAlignmentMode = a
        l.verticalAlignmentMode = .center
        l.fontColor = .white
        return l
    }

    override init(size: CGSize) {
        super.init(size: size)
        scaleMode = .resizeFill
        backgroundColor = .clear
        addChild(flying)
        varioBG.fillColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.16, alpha: 0.8)
        varioBG.strokeColor = .clear
        altC.text = "ALTITUDE"; spdC.text = "SPEED"
        for l in [altC, spdC] { l.fontColor = NSColor(white: 1, alpha: 0.75) }
        let disc = SKShapeNode(circleOfRadius: mapR)
        disc.fillColor = .white
        mapCrop.maskNode = disc
        mapCrop.addChild(SKSpriteNode(color: hexColor(0x5B6270), size: CGSize(width: 200, height: 200)))
        mapInner.zPosition = 1
        mapCrop.addChild(mapInner)
        let rim = SKShapeNode(circleOfRadius: mapR)
        rim.strokeColor = NSColor(white: 1, alpha: 0.85)
        rim.lineWidth = 3
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: 0, y: 11), CGPoint(x: 8, y: -8), CGPoint(x: 0, y: -4), CGPoint(x: -8, y: -8)])
        p.closeSubpath()
        me.path = p
        me.fillColor = .white
        me.strokeColor = .black
        me.zPosition = 10
        [mapCrop, rim, me].forEach(map.addChild)
        [tunnel, controls, gL, boostL, backD, backA, backB, backC, score, sub, time, alt, spd, altC, spdC, low, varioBG, varioBar, varioMid, varioT, map].forEach(flying.addChild)
        varioBar.zPosition = 1; varioMid.zPosition = 2
        low.fontColor = hexColor(0xFFE27A)
        let mp = CGMutablePath()
        mp.addLines(between: [CGPoint(x: -9, y: 10), CGPoint(x: 9, y: 10), CGPoint(x: 0, y: 0)]); mp.closeSubpath()
        guideMark.path = mp; guideMark.strokeColor = NSColor(white: 0, alpha: 0.5)
        guideL.position = CGPoint(x: 0, y: 22)
        guide.addChild(guideMark); guide.addChild(guideL); flying.addChild(guide)
        addChild(toastL); addChild(toastS)
        panelBG.fillColor = NSColor(srgbRed: 0.05, green: 0.09, blue: 0.18, alpha: 0.94)
        panelBG.strokeColor = NSColor(white: 1, alpha: 0.2)
        panel.zPosition = 20
        hangar.zPosition = 30
        hangar.isHidden = true
        addChild(hangar)
        atlas.zPosition = 30; atlas.isHidden = true
        addChild(atlas)
        for (r, a) in [(CGFloat(520), CGFloat(0.55)), (90, 0.5), (46, 0.22), (150, 0.10), (70, 0.16), (230, 0.07)] {
            let s = SKSpriteNode(texture: HUD.glow, size: CGSize(width: r, height: r))
            s.blendMode = .add; s.alpha = a; s.zPosition = -8
            flare.addChild(s)
        }
        flare.zPosition = -8; flare.alpha = 0
        addChild(flare)
        flying.addChild(coach)
        for _ in 0..<9 {
            let l = HUD.label(12, .center, bold: false), k = SKShapeNode(rectOf: CGSize(width: 1, height: 14))
            k.strokeColor = NSColor(white: 1, alpha: 0.5); k.position = CGPoint(x: 0, y: -16)
            l.addChild(k); l.isHidden = true; l.zPosition = -4
            names.append(l); flying.addChild(l)
        }
        addChild(panel)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setWorld(_ w: World, _ img: CGImage) {
        mapInner.removeAllChildren()
        mapScale = w.real == nil ? 0.075 : 0.05
        let side = CGFloat(w.half * 2) * mapScale
        let s = SKSpriteNode(texture: SKTexture(cgImage: img), size: CGSize(width: side, height: side))
        mapInner.addChild(s)
        func dot(_ r: CGFloat, _ c: NSColor, _ x: Float, _ z: Float) -> SKShapeNode {
            let d = SKShapeNode(circleOfRadius: r)
            d.fillColor = c
            d.strokeColor = NSColor(white: 0, alpha: 0.35)
            d.position = CGPoint(x: CGFloat(x) * mapScale, y: -CGFloat(z) * mapScale)
            d.zPosition = 2
            mapInner.addChild(d)
            return d
        }
        rings = w.thermals.map {
            let d = dot(CGFloat($0.radius) * mapScale, NSColor(white: 1, alpha: 0.35), $0.c.x, $0.c.y)
            d.strokeColor = .white
            d.zPosition = 1
            return d
        }
        // Two posts and the opening between them, turned the way the gap stands
        dots = w.gaps.map { g in
            let d = dot(1, .clear, g.pos.x, g.pos.z), p = CGMutablePath(), a = CGPoint(x: CGFloat(g.across.x) * 5, y: -CGFloat(g.across.y) * 5)
            for s: CGFloat in [-1, 1] { p.addEllipse(in: CGRect(x: a.x * s - 2.6, y: a.y * s - 2.6, width: 5.2, height: 5.2)) }
            d.path = p
            d.fillColor = hexColor(g.gold ? 0xFFC21A : 0xFF5A1F)
            return d
        }
        let lz = dot(6, .white, w.lz.x, w.lz.z)
        lz.strokeColor = hexColor(0xE8413C)
        lz.lineWidth = 3
        lz.zPosition = 4
        lzDot = lz
    }

    func toast(_ big: String, _ small: String = "", _ color: Int = 0xFFFFFF, now: Float, for d: Float = 2.2) {
        toastL.text = big; toastS.text = small
        toastL.fontColor = hexColor(color)
        toastUntil = now + d
        toastL.setScale(1.25)
    }

    func update(_ f: Flight, now: Float, showFlight: Bool) {
        let W = size.width, H = size.height
        flying.isHidden = !showFlight
        backA.position = CGPoint(x: 14, y: H - 82); backB.position = CGPoint(x: 14, y: 8)
        score.position = CGPoint(x: 28, y: H - 40); score.text = "\(f.subtotal)"
        sub.position = CGPoint(x: 28, y: H - 68); sub.text = "Gaps \(f.passed)/\(f.gaps.count)"
        time.position = CGPoint(x: W / 2, y: H - 34)
        let s = Int(f.dayLeft)
        time.text = s > 0 ? String(format: "Sunset in %d:%02d", s / 60, s % 60) : "Sun is down, go land!"
        time.fontColor = s < 60 ? hexColor(0xFFB067) : .white
        altC.position = CGPoint(x: 28, y: 100); alt.position = CGPoint(x: 28, y: 78); alt.text = "\(Int(f.pos.y + f.world.seaLevel)) m"
        spdC.position = CGPoint(x: 28, y: 50); spd.position = CGPoint(x: 28, y: 28); spd.text = "\(Int(f.speed * 3.6)) km/h"
        low.position = CGPoint(x: W / 2, y: 158)
        controls.position = CGPoint(x: W / 2, y: 70)
        controls.show(f)
        coach.position = CGPoint(x: max(170, W * 0.2), y: H * 0.42)
        coach.show(f, visible: showFlight)
        gL.position = CGPoint(x: W / 2, y: 186)
        gL.text = f.gForce > 1.35 ? String(format: "%.1f G", f.gForce) : ""
        gL.fontColor = f.gForce > 3 ? hexColor(0xFF7A6B) : .white
        // Long hard spirals narrow your vision.
        gray += (CGFloat(clamp((f.gForce - 3.3) * 0.45, 0, 0.75)) - gray) * 0.006
        tunnel.alpha = gray
        tunnel.zPosition = -5
        tunnel.position = CGPoint(x: W / 2, y: H / 2)
        tunnel.size = CGSize(width: W * 1.05, height: H * 1.05)
        low.text = f.phase != .air ? "" : f.pullOut > 0 && f.agl < f.pullOut + 60 ? "LET GO, PULL OUT!" : f.lowPassing ? "LOW PASS!" : f.agl < 60 && f.agl > 12 && f.time > 5 && f.phase == .air ? "\(Int(f.agl)) m above ground" : ""

        backD.position = CGPoint(x: 14, y: 132); boostL.position = CGPoint(x: 28, y: 149)
        let mb = f.perks.maxBoosts
        backD.isHidden = mb == 0; boostL.isHidden = mb == 0
        boostL.text = "BOOST " + String(repeating: "●", count: f.boosts) + String(repeating: "○", count: mb - f.boosts) + "  E"
        boostL.fontColor = f.boosting > 0 ? hexColor(0xFFB067) : f.boosts > 0 ? hexColor(0x8FE3FF) : NSColor(white: 1, alpha: 0.6)
        let hs = Hangar.size, hk = min(1, (H - 24) / hs.height, (W - 24) / hs.width)
        hangar.setScale(hk)
        hangar.position = CGPoint(x: min(W / 2, 20 + hs.width * hk / 2), y: H / 2)

        let ak = min(1, (H - 24) / Atlas.size.height, (W - 24) / Atlas.size.width)
        atlas.setScale(ak)
        atlas.position = CGPoint(x: W / 2, y: H / 2)

        let vx = W - 46, vyy: CGFloat = 150
        varioBG.position = CGPoint(x: vx, y: vyy); varioMid.position = varioBG.position
        let h = CGFloat(clamp(f.vy / 8, -1, 1)) * 94
        varioBar.size.height = max(abs(h), 1)
        varioBar.position = CGPoint(x: vx, y: vyy + h / 2)
        varioBar.color = f.vy > 0.2 ? hexColor(0x5BE37D) : f.vy < -4 ? hexColor(0xFF5D52) : hexColor(0xFFD166)
        backC.position = CGPoint(x: vx - 42, y: 12)
        varioT.position = CGPoint(x: vx - 6, y: 28); varioT.text = String(format: "%+.1f", f.vy)

        map.position = CGPoint(x: W - mapR - 22, y: H - mapR - 22)
        mapInner.position = CGPoint(x: -CGFloat(f.pos.x) * mapScale, y: CGFloat(f.pos.z) * mapScale)
        // Off the map? Pin the target to the rim, so there is always a way home.
        let lx = CGFloat(f.world.lz.x - f.pos.x) * mapScale, ly = -CGFloat(f.world.lz.z - f.pos.z) * mapScale
        let k = min(1, (mapR - 9) / max(hypot(lx, ly), 1))
        lzDot.position = CGPoint(x: lx * k - mapInner.position.x, y: ly * k - mapInner.position.y)
        me.zRotation = -CGFloat(f.heading)
        for (i, d) in dots.enumerated() { d.isHidden = f.gaps[i].done }
        for r in rings { r.alpha = CGFloat(f.thermalPower) }

        toastL.position = CGPoint(x: W / 2, y: H * 0.74); toastS.position = CGPoint(x: W / 2, y: H * 0.74 - 32)
        let a = CGFloat(clamp((toastUntil - now) * 3, 0, 1))
        toastL.alpha = a; toastS.alpha = a
        toastL.setScale(max(1, toastL.xScale * 0.97))
        panel.position = CGPoint(x: showFlight ? W / 2 : 290, y: H / 2)
    }

    func hidePanel() { panel.isHidden = true }

    enum Row { case text(String, Int), pair(String, String), button(String, String, Bool) }
    private var buttons: [CGRect] = []
    /// Which menu button is under a point of the screen.
    func button(at p: CGPoint) -> Int? { let q = panel.convert(p, from: self); return buttons.firstIndex { $0.contains(q) } }
    func showPanel(_ title: String, _ subtitle: String, _ rows: [Row], _ footer: String, color: Int = 0xFFFFFF) {
        panel.removeAllChildren()
        panel.isHidden = false
        let w: CGFloat = 520, h = 176 + rows.reduce(CGFloat(0)) { if case .button = $1 { return $0 + 58 }; return $0 + 28 }
        buttons = []
        panelBG.path = CGPath(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerWidth: 22, cornerHeight: 22, transform: nil)
        panel.addChild(panelBG)
        func put(_ l: SKLabelNode, _ t: String, _ x: CGFloat, _ y: CGFloat, _ c: Int = 0xFFFFFF) {
            l.text = t; l.fontColor = hexColor(c); l.position = CGPoint(x: x, y: y); l.zPosition = 1
            panel.addChild(l)
        }
        var y = h / 2 - 48
        put(HUD.label(44, .center), title, 0, y, color)
        y -= 38
        put(HUD.label(17, .center, bold: false), subtitle, 0, y, 0xC9D6EE)
        y -= 40
        for r in rows {
            switch r {
            case .button(let a, let b, let on):
                let box = CGRect(x: -w / 2 + 34, y: y - 33, width: w - 68, height: 50), s = SKShapeNode(rect: box, cornerRadius: 12)
                s.fillColor = on ? hexColor(0xE8307F) : NSColor(white: 1, alpha: 0.10); s.strokeColor = on ? .white : .clear; s.lineWidth = 2
                panel.addChild(s); buttons.append(box)
                put(HUD.label(20, .left), a, -w / 2 + 54, y - 8)
                put(HUD.label(14, .right, bold: false), b, w / 2 - 54, y - 8, on ? 0xFFFFFF : 0xC9D6EE)
                y -= 30
            case .text(let t, let c): put(HUD.label(16, .center, bold: false), t, 0, y, c)
            case .pair(let a, let b):
                put(HUD.label(17, .left, bold: false), a, -w / 2 + 50, y, 0xC9D6EE)
                put(HUD.label(17, .right), b, w / 2 - 50, y)
            }
            y -= 28
        }
        put(HUD.label(18, .center), footer, 0, -h / 2 + 30, 0xFFE27A)
    }
}

/// What to do next on foot and just above the ground: an arc that shows where the wing is, and the flare height.
final class Coach: SKNode {
    private let needle = SKShapeNode(), wing = SKShapeNode(ellipseOf: CGSize(width: 34, height: 12)), say = HUD.label(24, .center), tip = HUD.label(14, .center, bold: false)
    private let dial = SKNode(), flare = SKNode(), mark = SKShapeNode(rectOf: CGSize(width: 46, height: 5), cornerRadius: 2.5)
    private let lean = SKShapeNode(circleOfRadius: 8)
    private let R: CGFloat = 92

    override init() {
        super.init()
        func arc(_ a: CGFloat, _ b: CGFloat, _ w: CGFloat, _ c: NSColor) {
            let p = CGMutablePath(); p.addArc(center: .zero, radius: R, startAngle: angle(a), endAngle: angle(b), clockwise: true)
            let s = SKShapeNode(path: p); s.strokeColor = c; s.lineWidth = w; s.lineCap = .round; dial.addChild(s)
        }
        arc(0, 1.36, 16, NSColor(srgbRed: 0.04, green: 0.08, blue: 0.16, alpha: 0.72))
        arc(0.02, 0.72, 6, NSColor(white: 1, alpha: 0.35)); arc(0.72, 0.86, 6, hexColor(0xFFD166)); arc(0.88, 1.14, 8, hexColor(0x5BE37D)); arc(1.17, 1.36, 6, hexColor(0xFF6A5C))
        wing.fillColor = hexColor(0xE8307F); wing.strokeColor = .white; wing.lineWidth = 2
        needle.strokeColor = NSColor(white: 1, alpha: 0.6); needle.lineWidth = 2
        dial.addChild(needle); dial.addChild(wing)
        // Balance: keep the dot in the middle
        let rail = SKShapeNode(rect: CGRect(x: -80, y: -24, width: 160, height: 8), cornerRadius: 4)
        rail.fillColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.16, alpha: 0.72); rail.strokeColor = .clear
        let ok = SKShapeNode(rect: CGRect(x: -26, y: -24, width: 52, height: 8), cornerRadius: 4)
        ok.fillColor = hexColor(0x5BE37D); ok.strokeColor = .clear
        lean.fillColor = .white; lean.strokeColor = NSColor(white: 0, alpha: 0.4)
        dial.addChild(rail); dial.addChild(ok); dial.addChild(lean)
        addChild(dial)
        // Flare: height above the grass, green where braking pays off
        let bar = SKShapeNode(rect: CGRect(x: -9, y: 0, width: 18, height: 150), cornerRadius: 9)
        bar.fillColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.16, alpha: 0.72); bar.strokeColor = .clear
        let zone = SKShapeNode(rect: CGRect(x: -5, y: 150 * 1.0 / 12, width: 10, height: 150 * 3.0 / 12), cornerRadius: 5)
        zone.fillColor = hexColor(0x5BE37D); zone.strokeColor = .clear
        mark.fillColor = .white; mark.strokeColor = .clear
        flare.addChild(bar); flare.addChild(zone); flare.addChild(mark)
        addChild(flare)
        addChild(say); addChild(tip)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// 0 lies to the left (behind the pilot), 1 is straight up.
    private func angle(_ u: CGFloat) -> CGFloat { .pi - u * .pi / 2 }

    func show(_ f: Flight, visible: Bool) {
        let foot = f.phase != .air, low = f.phase == .air && f.time > 8 && f.vy < 0.5 && f.agl < 12
        isHidden = !visible || f.outcome != nil || !(foot || low)
        if isHidden { return }
        dial.isHidden = !foot; flare.isHidden = foot
        let u = CGFloat(f.wingUp), at = CGPoint(x: cos(angle(u)) * R, y: sin(angle(u)) * R)
        let p = CGMutablePath(); p.move(to: .zero); p.addLine(to: at); needle.path = p
        wing.position = at; wing.zRotation = angle(u) - .pi / 2
        lean.position = CGPoint(x: CGFloat(clamp(f.wingSide, -1, 1)) * 76, y: -20)
        lean.fillColor = abs(f.wingSide) < 0.34 ? .white : hexColor(0xFFB067)
        mark.position.y = CGFloat(clamp(f.agl - 1.2, 0, 12)) / 12 * 150
        var a = "", b = "", c = 0xFFFFFF
        if f.phase == .launch {
            if f.layingOut { a = "Laying the wing out again"; b = "Attempt \(f.tries + 1)" }
            else if f.wingUp < 0.05 { a = "Hold ▲ to pull the wing up"; b = "Then a touch of ▼ as it arrives above you" }
            else if abs(f.wingSide) > 0.34 { a = f.wingSide > 0 ? "Step right  ▶" : "◀  Step left"; b = "Get back under the wing"; c = 0xFFB067 }
            else if f.wingUp > 1.14 { a = "BRAKE ▼"; b = "It is shooting over you"; c = 0xFF7A6B }
            else if f.wingUp > 0.70 && f.wingUp < 0.90 && f.brake < 0.2 { a = "Brake ▼ now"; b = "Stop the wing above your head"; c = 0xFFD166 }
            else if f.wingUp > 0.86 { a = "RUN!  ▲"; b = "Hands up, all the way down the slope"; c = 0x5BE37D }
            else { a = "Keep pulling  ▲"; b = "The wing is filling" }
        } else if f.phase == .land {
            a = f.wingUp > 0.6 ? "Hold ▼ to bring the wing down" : "Nicely done"; b = f.run > 3 && f.brake < 0.3 ? "or run it out with ▲" : ""; c = 0x8FE3FF
        } else {
            let h = f.agl - 1.2
            if h > 4 { a = "Hands up, straight ahead"; b = "Flare when the marker reaches green" } else { a = "FLARE  ▼"; c = 0x5BE37D }
        }
        say.text = a; say.fontColor = hexColor(c); tip.text = b
        say.position = CGPoint(x: 0, y: foot ? 128 : 176); tip.position = CGPoint(x: 0, y: foot ? 106 : 160)
    }
}

/// Live position of both brakes, the speed bar and the pilot's weight.
final class Controls: SKNode {
    private let trackH: CGFloat = 70
    private var fills: [SKSpriteNode] = [], knobs: [SKShapeNode] = [], pct: [SKLabelNode] = []
    private let body = SKShapeNode(circleOfRadius: 7)

    override init() {
        super.init()
        let card = SKShapeNode(rect: CGRect(x: -150, y: -62, width: 300, height: 128), cornerRadius: 18)
        card.fillColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.16, alpha: 0.8)
        card.strokeColor = .clear
        addChild(card)
        for (i, name) in ["LEFT", "BAR", "RIGHT"].enumerated() {
            let x = CGFloat(i - 1) * 100
            let track = SKShapeNode(rect: CGRect(x: x - 5, y: -30, width: 10, height: trackH), cornerRadius: 5)
            track.fillColor = NSColor(white: 1, alpha: 0.18); track.strokeColor = .clear
            addChild(track)
            let f = SKSpriteNode(color: .white, size: CGSize(width: 10, height: 1))
            f.anchorPoint = CGPoint(x: 0.5, y: i == 1 ? 0 : 1)
            f.position = CGPoint(x: x, y: i == 1 ? -30 : trackH - 30)
            addChild(f); fills.append(f)
            // Brakes are handles you pull down, the bar is a plate you push up.
            let k = SKShapeNode(rect: CGRect(x: -17, y: -5, width: 34, height: 10), cornerRadius: 5)
            k.fillColor = .white; k.strokeColor = NSColor(white: 0, alpha: 0.4)
            k.position.x = x; k.zPosition = 2
            addChild(k); knobs.append(k)
            let l = HUD.label(11, .center)
            l.text = name; l.position = CGPoint(x: x, y: 53); l.fontColor = NSColor(white: 1, alpha: 0.75)
            addChild(l)
            let p = HUD.label(13, .left)
            p.position = CGPoint(x: x + 21, y: 5)
            addChild(p); pct.append(p)
        }
        let rail = SKShapeNode(rect: CGRect(x: -100, y: -50, width: 200, height: 4), cornerRadius: 2)
        rail.fillColor = NSColor(white: 1, alpha: 0.18); rail.strokeColor = .clear
        addChild(rail)
        body.fillColor = hexColor(0x8FE3FF); body.strokeColor = .clear
        body.zPosition = 2
        addChild(body)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ f: Flight) {
        for (i, v) in [f.brakeL, f.bar, f.brakeR].enumerated() {
            let h = CGFloat(v) * trackH
            fills[i].size.height = max(h, 0.5)
            fills[i].color = i == 1 ? hexColor(0x8FE3FF) : v > 0.9 ? hexColor(0xFF7A6B) : v > 0.6 ? hexColor(0xFFB067) : hexColor(0x5BE37D)
            knobs[i].position.y = i == 1 ? -30 + h : trackH - 30 - h
            pct[i].text = "\(Int((v * 100).rounded()))"
        }
        body.position = CGPoint(x: CGFloat(f.weight) * 90, y: -48)
    }
}
