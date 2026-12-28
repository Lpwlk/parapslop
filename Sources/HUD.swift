import SpriteKit

final class HUD: SKScene {
    private let score = HUD.label(34, .left), sub = HUD.label(14, .left, bold: false), time = HUD.label(16, .center, bold: false)
    // Instruments
    private let cluster = Canvas(), windPanel = Canvas(), gram = Canvas()
    enum GramMode: Int { case small, full, off }
    private(set) var gramMode = GramMode.small
    private var mean: Float = 0, glideNow: Float = 0, lastTime: Float = 0, trace: [V2] = [], arrows: [SKShapeNode] = [], arrowsDue: Float = -10, shownWorld: World?
    /// Where the pointer is on the screen.
    var pointer = CGPoint(x: -1, y: -1)
    func cycleGram(_ m: GramMode? = nil) { gramMode = m ?? GramMode(rawValue: (gramMode.rawValue + 1) % 3)!; gram.hurry() }
    private let toastL = HUD.label(34, .center), toastS = HUD.label(17, .center), low = HUD.label(20, .center)
    private let map = SKNode(), mapCrop = SKCropNode(), mapInner = SKNode()
    private let me = SKShapeNode()
    private var dots: [SKShapeNode] = [], rings: [SKShapeNode] = []
    private let keysHint = HUD.label(13, .right, bold: false)
    private let panel = SKNode(), panelBG = SKShapeNode()
    private let flying = SKNode(), backA = HUD.card(190, 66)
    private var lzDot = SKShapeNode()
    let hangar = Hangar(), atlas = Atlas(), coach = Coach(), options = SettingsPanel(), report = Canvas()
    /// The report of the last flight, while it is shown.
    var board: Board? { didSet { report.isHidden = board == nil; report.hurry() } }
    var settings = Settings(), fps = 0
    /// The instruments show behind their own page of the settings.
    var panelShowsHUD: Bool { !options.isHidden && options.showsHUD }
    private let rate = HUD.label(13, .center, bold: false)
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
            let clash = used.contains { abs($0.x - p.x) < 165 && abs($0.y - p.y) < 22 } || p.y > size.height - 60 || (p.x < 300 * CGFloat(settings.hud) && p.y > size.height - 110 * CGFloat(settings.hud)) || p.x > size.width * 0.79
            l.isHidden = clash
            if clash { continue }
            used.append(p)
            l.fontSize = 12 * CGFloat(settings.hud); l.position = p; l.alpha = CGFloat(list[i].alpha)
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
        guide.position = CGPoint(x: size.width * CGFloat(clamp(s.x, 0.16, 0.78)), y: size.height * CGFloat(clamp(s.y, 0.36, 0.86)))
        guideL.text = "\(Int(dist / 10) * 10) m"
        for l in [guideL] { l.fontColor = hexColor(gold ? 0xFFD35A : 0xFFF1E0) }
        guideMark.fillColor = hexColor(gold ? 0xFFC21A : Theme.orange)
        guide.setScale(CGFloat(settings.hud)); guide.alpha = CGFloat(smooth(35, 90, dist))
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
        c.fillColor = Theme.solid
        c.strokeColor = Theme.edge
        c.zPosition = -1
        return c
    }
    static func label(_ s: CGFloat, _ a: SKLabelHorizontalAlignmentMode, bold: Bool = true) -> SKLabelNode {
        let l = SKLabelNode(fontNamed: bold ? "AvenirNext-Bold" : "AvenirNext-DemiBold")
        l.fontSize = s
        l.horizontalAlignmentMode = a
        l.verticalAlignmentMode = .center
        l.fontColor = hexColor(Theme.cream)
        return l
    }

    override init(size: CGSize) {
        super.init(size: size)
        scaleMode = .resizeFill
        backgroundColor = .clear
        addChild(flying)
        score.fontName = Theme.digits; sub.fontColor = hexColor(Theme.dim); toastS.fontColor = hexColor(Theme.cream)
        let disc = SKShapeNode(circleOfRadius: mapR)
        disc.fillColor = .white
        mapCrop.maskNode = disc
        mapCrop.addChild(SKSpriteNode(color: hexColor(0x5B6270), size: CGSize(width: 200, height: 200)))
        mapInner.zPosition = 1
        mapCrop.addChild(mapInner)
        let rim = SKShapeNode(circleOfRadius: mapR)
        rim.strokeColor = hexColor(Theme.orange, 0.9)
        rim.lineWidth = 2.5
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: 0, y: 11), CGPoint(x: 8, y: -8), CGPoint(x: 0, y: -4), CGPoint(x: -8, y: -8)])
        p.closeSubpath()
        me.path = p
        me.fillColor = .white
        me.strokeColor = .black
        me.zPosition = 10
        [mapCrop, rim, me].forEach(map.addChild)
        keysHint.text = "K  all controls"; keysHint.fontColor = hexColor(Theme.amber)
        [tunnel, cluster, windPanel, backA, score, sub, time, low, map, keysHint].forEach(flying.addChild)
        gram.zPosition = 15; flying.addChild(gram)
        cluster.anchorPoint = CGPoint(x: 0.5, y: 0); windPanel.anchorPoint = CGPoint(x: 1, y: 1)
        low.fontColor = hexColor(0xFFB347)
        let mp = CGMutablePath()
        mp.addLines(between: [CGPoint(x: -9, y: 10), CGPoint(x: 9, y: 10), CGPoint(x: 0, y: 0)]); mp.closeSubpath()
        guideMark.path = mp; guideMark.strokeColor = NSColor(white: 0, alpha: 0.5)
        guideL.position = CGPoint(x: 0, y: 22)
        guide.addChild(guideMark); guide.addChild(guideL); flying.addChild(guide)
        addChild(toastL); addChild(toastS)
        panelBG.fillColor = Theme.solid
        panelBG.strokeColor = Theme.edge
        panel.zPosition = 20
        hangar.zPosition = 30
        hangar.isHidden = true
        addChild(hangar)
        atlas.zPosition = 30; atlas.isHidden = true
        addChild(atlas)
        report.zPosition = 26; report.isHidden = true; report.anchorPoint = CGPoint(x: 0.5, y: 0.5); addChild(report)
        options.zPosition = 30; options.isHidden = true
        addChild(options)
        rate.fontColor = hexColor(Theme.amber); rate.isHidden = true; addChild(rate)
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
            let d = dot(CGFloat($0.radius) * mapScale * 1.2, hexColor(Theme.orange, 0.55), $0.c.x, $0.c.y)
            d.strokeColor = hexColor(Theme.amber)
            d.zPosition = 1
            return d
        }
        // Two posts and the opening between them, turned the way the gap stands
        dots = w.gaps.map { g in
            let d = dot(1, .clear, g.pos.x, g.pos.z), p = CGMutablePath(), a = CGPoint(x: CGFloat(g.across.x) * 5, y: -CGFloat(g.across.y) * 5)
            for s: CGFloat in [-1, 1] { p.addEllipse(in: CGRect(x: a.x * s - 2.6, y: a.y * s - 2.6, width: 5.2, height: 5.2)) }
            d.path = p
            d.fillColor = hexColor(g.gold ? 0xFFC21A : Theme.orange)
            return d
        }
        let lz = dot(6, .white, w.lz.x, w.lz.z)
        lz.strokeColor = hexColor(0xE8413C)
        lz.lineWidth = 3
        lz.zPosition = 4
        lzDot = lz
        shownWorld = w; trace = []; mean = 0
        // Wind over the map, at the pilot's height
        arrows = (0..<25).map { _ in
            let a = SKShapeNode(), p = CGMutablePath()
            p.addLines(between: [CGPoint(x: 0, y: 7), CGPoint(x: 4, y: -5), CGPoint(x: 0, y: -2), CGPoint(x: -4, y: -5)]); p.closeSubpath()
            a.path = p; a.fillColor = hexColor(Theme.cream, 0.85); a.strokeColor = NSColor(white: 0, alpha: 0.35); a.lineWidth = 0.8; a.zPosition = 3
            mapInner.addChild(a)
            return a
        }
        arrowsDue = -10
    }

    func toast(_ big: String, _ small: String = "", _ color: Int = 0xFFF1E0, now: Float, for d: Float = 2.2) {
        toastL.text = big; toastS.text = small
        toastL.fontColor = hexColor(color)
        toastUntil = now + d
        toastL.setScale(1.25)
    }

    private(set) var clock: Float = 0
    func update(_ f: Flight, now: Float, showFlight: Bool) {
        clock = now
        let W = size.width, H = size.height
        flying.isHidden = !showFlight
        // Everything grows with the window, and stays clear of its neighbours on a small one
        let seen = CGFloat(settings.opacity)
        let u = CGFloat(settings.hud), z = min(CGFloat(clamp(Float(min(W / 1280, H / 760)), 0.62, 1.45)) * u, (W - 28) / Cluster.size.width)
        backA.setScale(u); backA.position = CGPoint(x: 14, y: H - 16 - 66 * u)
        score.fontSize = 34 * u; score.position = CGPoint(x: 14 + 14 * u, y: H - 16 - 24 * u); score.text = "\(f.subtotal)"
        sub.fontSize = 14 * u; sub.position = CGPoint(x: 14 + 14 * u, y: H - 16 - 52 * u); sub.text = "Gaps \(f.passed) of \(f.gaps.count)"
        time.fontSize = 16 * u; time.position = CGPoint(x: W / 2, y: H - 14 - 14 * u)
        rate.isHidden = !settings.counter; rate.fontSize = 13 * u; rate.text = "\(fps) fps"; rate.position = CGPoint(x: W / 2, y: H - 14 - 36 * u)
        keysHint.fontSize = 13 * u; keysHint.position = CGPoint(x: W - 18, y: 20)
        cluster.isHidden = !settings.cluster; map.isHidden = !settings.map; windPanel.isHidden = !settings.wind
        let s = Int(f.dayLeft)
        time.text = s > 0 ? String(format: "Sunset in %d:%02d", s / 60, s % 60) : "Sun is down, go land!"
        time.fontColor = hexColor(s < 60 ? Theme.orange : Theme.cream)

        let dt = clamp(now - lastTime, 0, 0.1), track = V2(f.forward.x, f.forward.z) * f.speed + f.wind, over = f.phase == .air ? length(track) : f.run
        lastTime = now
        if f.phase == .air, f.outcome == nil { mean += (f.vy - mean) * min(1, dt / 8); let g = over / max(-f.vy, 0.05); glideNow += (min(g, 120) - glideNow) * min(1, dt * 0.8) } else { mean = 0; glideNow = 0 }
        let c = Cluster(speed: f.speed, ground: over, vy: f.vy, mean: mean, alt: f.pos.y + f.world.seaLevel, agl: f.agl - 1.2, glide: f.vy < -0.1 ? glideNow : -1, g: f.gForce, brakeL: f.brakeL, brakeR: f.brakeR, bar: f.bar, weight: f.weight,
                        loadL: f.phase == .air ? f.loadL : 0, loadR: f.phase == .air ? f.loadR : 0, slackL: f.phase == .air ? f.slackL : 0, slackR: f.phase == .air ? f.slackR : 0, tuckL: min(f.canopy.lostL * 1.5, 1), tuckR: min(f.canopy.lostR * 1.5, 1), boosts: f.boosts, maxBoosts: f.perks.maxBoosts, boosting: f.boosting > 0)
        // When both are large the main instrument steps aside for the wind panel
        let under = settings.map ? 2 * mapR * z + 26 : 14, wz = min(z, (H - under - 36) / WindPanel.size.height), half = Cluster.size.width / 2 * z
        let crowded = settings.wind && H - under - WindPanel.size.height * wz < 24 + Cluster.size.height * z
        let cx = crowded ? max(14 + half, min(W / 2, W - 28 - WindPanel.size.width * wz - half)) : W / 2
        keysHint.isHidden = settings.cluster && cx + half > W - 24 - 118 * u
        cluster.position = CGPoint(x: cx, y: 12)
        cluster.refresh(now, every: 0.05, Cluster.size, scale: z) { c.draw($0) }
        low.fontSize = 20 * u; low.position = CGPoint(x: W / 2, y: 12 + (settings.cluster ? Cluster.size.height * z : 0) + 18 * u)
        coach.setScale(z)
        coach.position = CGPoint(x: max(150 * z + 20, W * 0.2), y: H * 0.46)
        coach.show(f, visible: showFlight)

        let wp = WindPanel(parts: f.airNow, heading: f.heading, air: f.speed, track: f.phase == .air ? track : V2(f.forward.x, f.forward.z) * f.run, agl: f.phase == .air && f.pos.y < f.world.lz.y + 220 ? f.agl : 999)
        windPanel.position = CGPoint(x: W - 14, y: H - under)
        for n in [windPanel, cluster, map, backA, score, sub, time, low, coach, keysHint] as [SKNode] { n.alpha = gramMode == .full ? 0 : seen }
        windPanel.refresh(now, every: 0.12, WindPanel.size, scale: wz) { wp.draw($0) }

        let hour = Air.hour(f.share)
        if f.phase == .air, trace.last.map({ hour - $0.x > 0.02 || hour < $0.x }) ?? true { if let l = trace.last, hour < l.x { trace = [] }; trace.append(V2(hour, f.pos.y)) }
        gram.isHidden = gramMode == .off
        if gramMode != .off {
            // In flight the small picture is the air ahead, live; on the ground it is the day's forecast
            let full = gramMode == .full, live = !full && f.phase == .air, size = full ? Windgram.large : live ? AirSlice.size : Windgram.small, lift = settings.cluster && 28 + size.width * z > cx - half, floor = lift ? 24 + Cluster.size.height * z : 12
            // Large instruments no longer fit side by side: then this one moves up, and makes way for the take-off coach
            let gz = full ? min((W - 40) / size.width, (H - 40) / size.height, 1.5) : min(z, (H - floor - 30 - 66 * u) / size.height)
            gram.alpha = full ? 1 : seen; gram.isHidden = !full && lift && !coach.isHidden
            gram.anchorPoint = full ? CGPoint(x: 0.5, y: 0.5) : .zero
            gram.position = full ? CGPoint(x: W / 2, y: H / 2) : CGPoint(x: 14, y: floor)
            let at = CGPoint(x: (pointer.x - W / 2) / (size.width * gz) + 0.5, y: (pointer.y - H / 2) / (size.height * gz) + 0.5)
            let slice = AirSlice(world: f.world, pos: f.pos, heading: f.heading, time: f.time, share: f.share)
            if live { gram.refresh(now, every: 0.5, size, scale: gz) { slice.draw($0) } } else {
            let gm = Windgram(air: f.world.air, sea: f.world.seaLevel, hour: hour, y: f.pos.y, ground: f.world.ground(f.pos), launch: f.world.launch.y, trace: trace, full: full, at: full ? at : nil)
            gram.refresh(now, every: full ? 0.06 : 0.7, size, scale: gz) { gm.draw($0) }
            }
        }
        // Long hard spirals narrow your vision.
        gray += (CGFloat(clamp((f.gForce - 3.3) * 0.45, 0, 0.75)) - gray) * 0.006
        tunnel.alpha = gray
        tunnel.zPosition = -5
        tunnel.position = CGPoint(x: W / 2, y: H / 2)
        tunnel.size = CGSize(width: W * 1.05, height: H * 1.05)
        low.text = f.phase != .air ? "" : f.pullOut > 0 && f.agl < f.pullOut + 60 ? "LET GO, PULL OUT!" : f.lowPassing ? "LOW PASS!" : f.agl < 60 && f.agl > 12 && f.time > 5 && f.phase == .air ? "\(Int(f.agl)) m above ground" : ""

        let hs = Hangar.size, hk = min(1, (H - 24) / hs.height, (W - 24) / hs.width)
        hangar.setScale(hk)
        hangar.position = CGPoint(x: min(W / 2, 20 + hs.width * hk / 2), y: H / 2)

        let ak = min(1, (H - 24) / Atlas.size.height, (W - 24) / Atlas.size.width)
        atlas.setScale(ak)
        atlas.position = CGPoint(x: W / 2, y: H / 2)

        if var b = board {
            // Runs on a clock of its own: the flight behind it stands still
            let k = min((W - 40) / Board.size.width, (H - 40) / Board.size.height, 1.35), tick = Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 10_000))
            report.position = CGPoint(x: W / 2, y: H / 2)
            b.at = CGPoint(x: (pointer.x - W / 2) / (Board.size.width * k) + 0.5, y: (pointer.y - H / 2) / (Board.size.height * k) + 0.5)
            report.refresh(tick, every: 0.05, Board.size, scale: k) { b.draw($0) }
        }
        let ok = min(1.15, (H - 24) / SettingsPanel.size.height, (W - 24) / SettingsPanel.size.width)
        options.setScale(ok)
        options.position = CGPoint(x: min(W / 2, 20 + SettingsPanel.size.width * ok / 2), y: H / 2)

        map.setScale(z); map.position = CGPoint(x: W - mapR * z - 14, y: H - mapR * z - 14)
        mapInner.position = CGPoint(x: -CGFloat(f.pos.x) * mapScale, y: CGFloat(f.pos.z) * mapScale)
        // Off the map? Pin the target to the rim, so there is always a way home.
        let lx = CGFloat(f.world.lz.x - f.pos.x) * mapScale, ly = -CGFloat(f.world.lz.z - f.pos.z) * mapScale
        let pin = min(1, (mapR - 9) / max(hypot(lx, ly), 1))
        lzDot.position = CGPoint(x: lx * pin - mapInner.position.x, y: ly * pin - mapInner.position.y)
        me.zRotation = -CGFloat(f.heading)
        for (i, d) in dots.enumerated() { d.isHidden = f.gaps[i].done }
        // Thermals where they really are at this height, and the wind around them
        if now - arrowsDue > 0.5 || now < arrowsDue {
            arrowsDue = now
            for (i, r) in rings.enumerated() {
                let c = f.world.air.core(i, at: max(f.pos.y, f.world.ground(V3(f.world.thermals[i].c.x, 0, f.world.thermals[i].c.y)) + 80), f.time, f.share)
                r.position = CGPoint(x: CGFloat(c.c.x) * mapScale, y: -CGFloat(c.c.y) * mapScale); r.alpha = CGFloat(clamp(c.power * 1.3, 0.06, 1))
            }
            let gap = Float(38 / mapScale), base = (V2(f.pos.x, f.pos.z) / gap).rounded(.toNearestOrEven)
            for (i, a) in arrows.enumerated() {
                let p = (base + V2(Float(i % 5) - 2, Float(i / 5) - 2)) * gap, g = f.world.ground(V3(p.x, 0, p.y)), v = f.world.air.sample(V3(p.x, max(f.pos.y, g + 20), p.y), f.time, f.share).steady, w = V2(v.x, v.z)
                a.position = CGPoint(x: CGFloat(p.x) * mapScale, y: -CGFloat(p.y) * mapScale); a.zRotation = -CGFloat(atan2(w.x, -w.y)); a.setScale(CGFloat(clamp(length(w) / 3.2, 0.45, 1.5)))
            }
        }

        toastL.fontSize = 34 * u; toastS.fontSize = 17 * u
        toastL.position = CGPoint(x: W / 2, y: H * 0.74); toastS.position = CGPoint(x: W / 2, y: H * 0.74 - 32 * u)
        let a = CGFloat(clamp((toastUntil - now) * 3, 0, 1))
        toastL.alpha = a; toastS.alpha = a
        toastL.setScale(max(1, toastL.xScale * 0.97))
        panel.setScale(min(1, (H - 20) / max(panelH, 640)))
        panel.position = CGPoint(x: showFlight ? W / 2 : 290, y: H / 2)
    }

    func hidePanel() { panel.isHidden = true; board = nil }

    enum Row { case text(String, Int), pair(String, String), button(String, String, Bool) }
    private var buttons: [CGRect] = [], panelH: CGFloat = 640
    /// Which menu button is under a point of the screen.
    func button(at p: CGPoint) -> Int? { let q = panel.convert(p, from: self); return buttons.firstIndex { $0.contains(q) } }
    func showPanel(_ title: String, _ subtitle: String, _ rows: [Row], _ footer: String, color: Int = 0xFFF1E0) {
        panel.removeAllChildren()
        panel.isHidden = false; board = nil
        let w: CGFloat = 520, h = 176 + rows.reduce(CGFloat(0)) { if case .button = $1 { return $0 + 58 }; return $0 + 28 }
        buttons = []; panelH = h
        panelBG.path = CGPath(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerWidth: 22, cornerHeight: 22, transform: nil)
        panel.addChild(panelBG)
        func put(_ l: SKLabelNode, _ t: String, _ x: CGFloat, _ y: CGFloat, _ c: Int = 0xFFF1E0) {
            l.text = t; l.fontColor = hexColor(c); l.position = CGPoint(x: x, y: y); l.zPosition = 1
            panel.addChild(l)
        }
        var y = h / 2 - 48
        put(HUD.label(44, .center), title, 0, y, color)
        y -= 38
        put(HUD.label(17, .center, bold: false), subtitle, 0, y, 0xE8D3BC)
        y -= 40
        for r in rows {
            switch r {
            case .button(let a, let b, let on):
                let box = CGRect(x: -w / 2 + 34, y: y - 33, width: w - 68, height: 50), s = SKShapeNode(rect: box, cornerRadius: 12)
                s.fillColor = on ? hexColor(0xFF7A1A) : NSColor(white: 1, alpha: 0.10); s.strokeColor = on ? .white : .clear; s.lineWidth = 2
                panel.addChild(s); buttons.append(box)
                put(HUD.label(20, .left), a, -w / 2 + 54, y - 8)
                put(HUD.label(14, .right, bold: false), b, w / 2 - 54, y - 8, on ? 0xFFF1E0 : 0xE8D3BC)
                y -= 30
            case .text(let t, let c): put(HUD.label(16, .center, bold: false), t, 0, y, c)
            case .pair(let a, let b):
                put(HUD.label(17, .left, bold: false), a, -w / 2 + 50, y, 0xE8D3BC)
                put(HUD.label(17, .right), b, w / 2 - 50, y)
            }
            y -= 28
        }
        put(HUD.label(18, .center), footer, 0, -h / 2 + 30, 0xFFB347)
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
        arc(0, 1.36, 16, Theme.glass)
        arc(0.02, 0.72, 6, NSColor(white: 1, alpha: 0.35)); arc(0.72, 0.86, 6, hexColor(0xFFD166)); arc(0.88, 1.14, 8, hexColor(0x5BE37D)); arc(1.17, 1.36, 6, hexColor(0xFF6A5C))
        wing.fillColor = hexColor(0xFF7A1A); wing.strokeColor = .white; wing.lineWidth = 2
        needle.strokeColor = NSColor(white: 1, alpha: 0.6); needle.lineWidth = 2
        dial.addChild(needle); dial.addChild(wing)
        // Balance: keep the dot in the middle
        let rail = SKShapeNode(rect: CGRect(x: -80, y: -24, width: 160, height: 8), cornerRadius: 4)
        rail.fillColor = Theme.glass; rail.strokeColor = .clear
        let ok = SKShapeNode(rect: CGRect(x: -26, y: -24, width: 52, height: 8), cornerRadius: 4)
        ok.fillColor = hexColor(0x5BE37D); ok.strokeColor = .clear
        lean.fillColor = .white; lean.strokeColor = NSColor(white: 0, alpha: 0.4)
        dial.addChild(rail); dial.addChild(ok); dial.addChild(lean)
        addChild(dial)
        // Flare: height above the grass, green where braking pays off
        let bar = SKShapeNode(rect: CGRect(x: -9, y: 0, width: 18, height: 150), cornerRadius: 9)
        bar.fillColor = Theme.glass; bar.strokeColor = .clear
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
        var a = "", b = "", c = 0xFFF1E0
        if f.phase == .launch {
            if f.layingOut { a = "Laying the wing out again"; b = "Attempt \(f.tries + 1)" }
            else if f.wingUp < 0.05 { a = "Hold ▲ to pull the wing up"; b = "Keep holding: you will run and take off" }
            else if abs(f.wingSide) > 0.34 { a = f.wingSide > 0 ? "▲ and step right  ▶" : "◀  ▲ and step left"; b = "Get back under the wing"; c = 0xFFB067 }
                        else if f.wingUp > 0.50 && f.wingUp < 0.90 && f.brake < 0.2 { a = "Tap ▼ for a clean take-off"; b = "Keep holding ▲"; c = 0xFFD166 }
            else if f.wingUp > 0.86 { a = "RUN!  Hold ▲"; b = "All the way down the slope"; c = 0x5BE37D }
            else { a = "Keep pulling  ▲"; b = "The wing is filling" }
        } else if f.phase == .land {
            a = f.wingUp > 0.6 ? "Hold ▼ to bring the wing down" : "Nicely done"; b = f.run > 3 && f.brake < 0.3 ? "or run it out with ▲" : ""; c = 0xFFC98A
        } else {
            let h = f.agl - 1.2
            if h > 4 { a = "Hands up, straight ahead"; b = "Flare when the marker reaches green" } else { a = "FLARE  ▼"; c = 0x5BE37D }
        }
        say.text = a; say.fontColor = hexColor(c); tip.text = b
        say.position = CGPoint(x: 0, y: foot ? 128 : 176); tip.position = CGPoint(x: 0, y: foot ? 106 : 160)
    }
}
