import Foundation
import SpriteKit

/// Everything the player can tune. The defaults are the "High" look.
struct Settings: Equatable {
    // Display
    var resolution = 0, upscale = true, adaptive = true, edges = 2, rate = 1, fov: Float = 62, counter = false
    // World
    var shadows = 3, occlusion = false, trees = 2, grass = 2, clouds = 2, ground = 2, volume3D = 2, haze: Float = 1, mist: Float = 1
    // Picture
    var brightness: Float = 0, contrast: Float = 1, colour: Float = 1, bloom: Float = 1, vignette: Float = 1, glare = true, shake: Float = 1
    // Instruments
    var hud: Float = 1, opacity: Float = 1, cluster = true, map = true, wind = true, gram = true, names = true, marker = true, air = true
    // Controls
    var keyboard = 1, pace: Float = 1, pad = 0, dead: Float = 0.10, curve: Float = 1.6
    // Sound
    var volume: Float = 1, music = true

    // MARK: What the choices stand for
    /// Share of the screen's own pixels, or nil to let the game decide.
    var share: CGFloat? { resolution == 0 ? nil : CGFloat(40 + resolution * 10) / 100 }
    var frames: Int { [30, 60, 120][rate] }
    /// Cascades, map size, reach in metres, samples.
    var shadow: (cascades: Int, size: Int, reach: Float, samples: Int) { [(1, 512, 1, 1), (2, 1024, 500, 1), (2, 2048, 800, 2), (3, 2048, 1100, 2), (4, 4096, 1500, 4)][shadows] }
    var treeReach: Float { [0.45, 0.70, 1][trees] }
    var blades: Int { [0, 45_000, 90_000, Settings.mostBlades][grass] }
    static let mostBlades = 150_000
    var cloudSteps: Float { [11, 18, 26, 40][clouds] }
    var crisp: Float { [0.30, 0.60, 1, 1.6][ground] }

    // MARK: Pages
    enum Kind {
        case preset
        case choice(WritableKeyPath<Settings, Int>, [String])
        case toggle(WritableKeyPath<Settings, Bool>)
        case slide(WritableKeyPath<Settings, Float>, ClosedRange<Float>, Float, (Float) -> String)
    }
    struct Option { var key: String, name: String, note: String, kind: Kind }
    struct Page { var name: String, options: [Option] }

    private static func percent(_ v: Float) -> String { "\(Int((v * 100).rounded())) %" }
    static let pages: [Page] = [
        Page(name: "Display", options: [
            Option(key: "preset", name: "Quality", note: "Sets resolution, edges, shadows, trees, grass, clouds and ground together", kind: .preset),
            Option(key: "resolution", name: "World resolution", note: "The instruments always stay sharp. The strongest lever if the game is slow", kind: .choice(\.resolution, ["Automatic", "50 %", "60 %", "70 %", "80 %", "90 %", "100 %"])),
            Option(key: "upscale", name: "MetalFX upscaling", note: "Draws fewer pixels and rebuilds the full picture from them. Much faster, nearly as sharp", kind: .toggle(\.upscale)),
            Option(key: "adaptive", name: "Steady frame rate", note: "Follows the GPU: a little less resolution when it is late, back up when there is time", kind: .toggle(\.adaptive)),
            Option(key: "edges", name: "Smooth edges", note: "Antialiasing: cleaner lines, trees and ridges", kind: .choice(\.edges, ["Off", "2x", "4x"])),
            Option(key: "rate", name: "Frame rate limit", note: "30 saves battery. 120 only helps on a screen that can show it", kind: .choice(\.rate, ["30", "60", "120"])),
            Option(key: "fov", name: "Field of view", note: "Wider shows more and feels faster", kind: .slide(\.fov, 48...84, 2, { "\(Int($0))°" })),
            Option(key: "counter", name: "Show frame rate", note: "Frames per second, at the top of the screen", kind: .toggle(\.counter)),
        ]),
        Page(name: "World", options: [
            Option(key: "shadows", name: "Shadows", note: "Sharpness and reach of the shadows of trees, houses and wing", kind: .choice(\.shadows, ["Off", "Low", "Medium", "High", "Ultra"])),
            Option(key: "occlusion", name: "Live ambient occlusion", note: "Extra shade in every corner. Heavy: a frame can take 70 % longer", kind: .toggle(\.occlusion)),
            Option(key: "trees", name: "Tree distance", note: "How far trees are drawn, and how soon they get simpler", kind: .choice(\.trees, ["Near", "Medium", "Far"])),
            Option(key: "grass", name: "Grass", note: "Blades around you when you are low", kind: .choice(\.grass, ["Off", "Sparse", "Normal", "Dense"])),
            Option(key: "clouds", name: "Cloud quality", note: "Finer steps through each cloud", kind: .choice(\.clouds, ["Low", "Medium", "High", "Ultra"])),
            Option(key: "ground", name: "Ground detail", note: "How far away grass, gravel and rock keep their texture", kind: .choice(\.ground, ["Low", "Medium", "High", "Ultra"])),
            Option(key: "volumetric", name: "Volumetric light", note: "Shafts of sun past mountains and clouds, and haze that glows", kind: .choice(\.volume3D, ["Simple", "Medium", "High", "Ultra"])),
            Option(key: "mist", name: "Valley mist", note: "Banks of mist on the valley floor, mostly at dusk and under cloud", kind: .slide(\.mist, 0...2, 0.1, percent)),
            Option(key: "haze", name: "Haze", note: "From crystal clear to a milky summer day", kind: .slide(\.haze, 0...2, 0.1, percent)),
        ]),
        Page(name: "Picture", options: [
            Option(key: "brightness", name: "Brightness", note: "Exposure of the whole picture", kind: .slide(\.brightness, -1...1, 0.1, { String(format: "%+.1f", abs($0) < 0.05 ? 0 : $0) })),
            Option(key: "contrast", name: "Contrast", note: "Deeper shadows and brighter lights", kind: .slide(\.contrast, 0...3, 0.1, percent)),
            Option(key: "colour", name: "Colour", note: "0 is black and white", kind: .slide(\.colour, 0...1.6, 0.1, percent)),
            Option(key: "bloom", name: "Glow", note: "Light spilling from sun and snow", kind: .slide(\.bloom, 0...2, 0.1, percent)),
            Option(key: "vignette", name: "Dark corners", note: "Like a camera lens", kind: .slide(\.vignette, 0...2, 0.1, percent)),
            Option(key: "glare", name: "Sun glare", note: "Lens flare when you look towards the sun", kind: .toggle(\.glare)),
            Option(key: "shake", name: "Camera shake", note: "On hard landings, collapses and boosts", kind: .slide(\.shake, 0...1.5, 0.1, percent)),
        ]),
        Page(name: "HUD", options: [
            Option(key: "hud", name: "HUD size", note: "Scales every instrument and label in flight", kind: .slide(\.hud, 0.6...1.6, 0.05, percent)),
            Option(key: "opacity", name: "Opacity", note: "Lower lets the landscape through", kind: .slide(\.opacity, 0.3...1, 0.05, percent)),
            Option(key: "cluster", name: "Speed, climb, altitude", note: "The main instrument at the bottom", kind: .toggle(\.cluster)),
            Option(key: "map", name: "Map", note: "Round map with gaps, thermals and the landing field", kind: .toggle(\.map)),
            Option(key: "wind", name: "Wind panel", note: "Wind rose, the parts of the wind and how to read them", kind: .toggle(\.wind)),
            Option(key: "gram", name: "Air ahead", note: "Live cut through the air in front of you. B in flight", kind: .toggle(\.gram)),
            Option(key: "air", name: "Air threads", note: "Orange threads rise, blue ones sink. H in flight", kind: .toggle(\.air)),
            Option(key: "names", name: "Peak names", note: "Names and heights of real summits. L in flight", kind: .toggle(\.names)),
            Option(key: "marker", name: "Next gap marker", note: "Arrow and distance to the nearest gap", kind: .toggle(\.marker)),
        ]),
        Page(name: "Controls", options: [
            Option(key: "keyboard", name: "Keyboard", note: "Progressive: hold longer, brake deeper. Pilot: arrows lean, A and D are your hands. Simple: on or off", kind: .choice(\.keyboard, ["Simple", "Progressive", "Pilot"])),
            Option(key: "pace", name: "Speed of the hands", note: "How fast a held key pulls the brakes and leans, for Progressive and Pilot", kind: .slide(\.pace, 0.5...2, 0.1, percent)),
            Option(key: "pad", name: "Gamepad or joystick", note: "Stick steers: it leans and brakes. Triggers brake: stick leans, each trigger is one hand", kind: .choice(\.pad, ["Stick steers", "Triggers brake"])),
            Option(key: "dead", name: "Dead zone", note: "How far the stick moves before anything happens", kind: .slide(\.dead, 0...0.4, 0.02, percent)),
            Option(key: "curve", name: "Fine middle", note: "Higher makes small stick movements gentler", kind: .slide(\.curve, 1...3, 0.1, { String(format: "%.1f", $0) })),
        ]),
        Page(name: "Sound", options: [
            Option(key: "volume", name: "Volume", note: "Everything you hear", kind: .slide(\.volume, 0...1.5, 0.1, percent)),
            Option(key: "music", name: "Music", note: "It lifts when you climb. J in flight", kind: .toggle(\.music)),
        ]),
    ]

    // MARK: Presets
    static let presets: [(name: String, set: (inout Settings) -> Void)] = [
        ("Low", { $0.resolution = 2; $0.edges = 1; $0.shadows = 1; $0.occlusion = false; $0.trees = 0; $0.grass = 0; $0.clouds = 0; $0.ground = 0; $0.volume3D = 0 }),
        ("Medium", { $0.resolution = 4; $0.edges = 1; $0.shadows = 2; $0.occlusion = false; $0.trees = 1; $0.grass = 1; $0.clouds = 1; $0.ground = 1; $0.volume3D = 1 }),
        ("High", { $0.resolution = 0; $0.edges = 2; $0.shadows = 3; $0.occlusion = false; $0.trees = 2; $0.grass = 2; $0.clouds = 2; $0.ground = 2; $0.volume3D = 2 }),
        ("Ultra", { $0.resolution = 6; $0.edges = 2; $0.shadows = 4; $0.occlusion = true; $0.trees = 2; $0.grass = 3; $0.clouds = 3; $0.ground = 3; $0.volume3D = 3 }),
    ]
    /// Which preset these settings are, or nil once something was changed by hand.
    var preset: Int? { Settings.presets.firstIndex { var s = self; $0.set(&s); return s == self } }

    // MARK: Changing
    mutating func change(_ o: Option, by d: Int) {
        switch o.kind {
        case .preset: Settings.presets[min(max((preset ?? (d > 0 ? 1 : 3)) + d, 0), Settings.presets.count - 1)].set(&self)
        case .choice(let k, let names): self[keyPath: k] = min(max(self[keyPath: k] + d, 0), names.count - 1)
        case .toggle(let k): self[keyPath: k].toggle()
        case .slide(let k, let r, let step, _): put(k, self[keyPath: k] + step * Float(d), r, step)
        }
    }
    /// Straight to a place on a slider, 0 to 1.
    mutating func slide(_ o: Option, to u: Float) { if case .slide(let k, let r, let step, _) = o.kind { put(k, r.lowerBound + u * (r.upperBound - r.lowerBound), r, step) } }
    private mutating func put(_ k: WritableKeyPath<Settings, Float>, _ v: Float, _ r: ClosedRange<Float>, _ step: Float) {
        let steps = (Double(v) / Double(step)).rounded()                 // to three decimals, so 1.6 stays 1.6 and 0.1 stays 0.1
        self[keyPath: k] = min(max(Float((steps * Double(step) * 1000).rounded() / 1000), r.lowerBound), r.upperBound)
    }

    // MARK: Keeping
    /// By name, so settings added later simply start at their default.
    var stored: [String: Double] {
        get {
            var d: [String: Double] = [:]
            for o in Settings.pages.flatMap(\.options) {
                switch o.kind {
                case .preset: break
                case .choice(let k, _): d[o.key] = Double(self[keyPath: k])
                case .toggle(let k): d[o.key] = self[keyPath: k] ? 1 : 0
                case .slide(let k, _, _, _): d[o.key] = Double(self[keyPath: k])
                }
            }
            return d
        }
        set {
            for o in Settings.pages.flatMap(\.options) {
                guard let v = newValue[o.key], v.isFinite else { continue }
                switch o.kind {
                case .preset: Settings.presets[min(max(Int(v), 0), Settings.presets.count - 1)].set(&self)
                case .choice(let k, let names): self[keyPath: k] = min(max(Int(max(min(v, 99), -99)), 0), names.count - 1)
                case .toggle(let k): self[keyPath: k] = v != 0
                case .slide(let k, let r, let step, _): put(k, Float(v), r, step)
                }
            }
        }
    }
    /// What there is to set and between which limits. Kept next to the values: as long as it is the same, an update of the game keeps them.
    static let shape: String = pages.flatMap(\.options).map { o in
        switch o.kind {
        case .preset: return o.key
        case .choice(_, let names): return "\(o.key):\(names.joined(separator: "/"))"
        case .toggle: return "\(o.key):on/off"
        case .slide(_, let r, let step, _): return "\(o.key):\(r.lowerBound)...\(r.upperBound)/\(step)"
        }
    }.joined(separator: ";")
    /// The saved settings, or the defaults when they were saved for another set of settings or cannot be read. The old ones stay under another name.
    static func load(_ u: UserDefaults = .standard) -> (settings: Settings, reset: Bool) {
        var s = Settings()
        guard let old = u.object(forKey: "settings") else {
            // Choices made before there was a settings screen
            s.music = u.object(forKey: "music") as? Bool ?? true
            s.air = u.object(forKey: "air") as? Bool ?? true
            s.gram = !u.bool(forKey: "noGram")
            return (s, false)
        }
        guard let d = old as? [String: Double], u.string(forKey: "settings.shape") == shape else { return (s, true) }
        s.stored = d
        return (s, false)
    }
    func save(_ u: UserDefaults = .standard) {
        if let old = u.object(forKey: "settings"), u.string(forKey: "settings.shape") != Settings.shape { u.set(old, forKey: "settings.before") }
        u.set(stored, forKey: "settings"); u.set(Settings.shape, forKey: "settings.shape")
        u.synchronize()                             // on disk now, whatever happens next
    }
}

/// The settings screen: tabs across the top, one line per setting.
final class SettingsPanel: SKNode {
    static let size = CGSize(width: 620, height: 640)
    private(set) var page = 0
    /// Which line is chosen; -1 is the row of tabs.
    private(set) var row = 0
    private var options: [Settings.Option] { Settings.pages[page].options }
    var option: Settings.Option? { options.indices.contains(row) ? options[row] : nil }
    var showsHUD: Bool { Settings.pages[page].name == "HUD" }

    func open(_ p: Int, _ r: Int = 0) { page = (p + Settings.pages.count) % Settings.pages.count; row = min(max(r, -1), options.count - 1) }
    func move(_ d: Int) { row = min(max(row + d, -1), options.count - 1) }

    // MARK: Layout
    private let line: CGFloat = 45, zone: CGFloat = 262, bar: CGFloat = 172
    private var left: CGFloat { -SettingsPanel.size.width / 2 + 28 }
    private var right: CGFloat { SettingsPanel.size.width / 2 - 28 }
    private var tab: CGFloat { (right - left) / CGFloat(Settings.pages.count) }
    private let tabY: CGFloat = SettingsPanel.size.height / 2 - 98
    private func y(_ i: Int) -> CGFloat { tabY - 58 - CGFloat(i) * line }

    enum Hit { case tab(Int), row(Int), step(Int, Int), slide(Int, Float) }
    /// What is under a point of this panel.
    func hit(_ p: CGPoint) -> Hit? {
        guard p.x > left, p.x < right else { return nil }
        if abs(p.y - tabY) < 20 { return .tab(min(Int((p.x - left) / tab), Settings.pages.count - 1)) }
        guard let i = options.indices.first(where: { abs(p.y - y($0)) < line / 2 }) else { return nil }
        if p.x < right - zone { return .row(i) }
        switch options[i].kind {
        case .toggle: return .step(i, 1)
        case .slide: return p.x < right - zone + bar + 14 ? .slide(i, Float(min(max((p.x - (right - zone + 6)) / bar, 0), 1))) : .row(i)
        case .choice, .preset: return .step(i, p.x < right - zone / 2 ? -1 : 1)
        }
    }

    private func text(_ t: String, _ size: CGFloat, _ x: CGFloat, _ y: CGFloat, _ hex: Int, _ a: SKLabelHorizontalAlignmentMode = .left, bold: Bool = true) {
        let l = HUD.label(size, a, bold: bold)
        l.text = t; l.fontColor = hexColor(hex); l.position = CGPoint(x: x, y: y); l.zPosition = 3
        addChild(l)
    }
    private func box(_ r: CGRect, _ round: CGFloat, _ c: NSColor, edge: NSColor = .clear, _ width: CGFloat = 0, z: CGFloat = 1) {
        let s = SKShapeNode(rect: r, cornerRadius: min(round, r.width / 2, r.height / 2))
        s.fillColor = c; s.strokeColor = edge; s.lineWidth = width; s.zPosition = z
        addChild(s)
    }

    func refresh(_ s: Settings) {
        removeAllChildren()
        let S = SettingsPanel.size
        box(CGRect(x: -S.width / 2, y: -S.height / 2, width: S.width, height: S.height), 24, Theme.solid, edge: Theme.edge, 1, z: 0)
        text("SETTINGS", 32, left, S.height / 2 - 42, Theme.cream)
        text("R  back to defaults", 13, right, S.height / 2 - 42, Theme.faint, .right, bold: false)
        for (i, p) in Settings.pages.enumerated() {
            let r = CGRect(x: left + CGFloat(i) * tab + 3, y: tabY - 18, width: tab - 6, height: 36), on = i == page
            box(r, 10, on ? hexColor(Theme.orange) : NSColor(white: 1, alpha: 0.08), edge: on && row == -1 ? .white : .clear, 2)
            text(p.name, 15, r.midX, tabY, on ? Theme.cream : Theme.dim, .center)
        }
        for (i, o) in options.enumerated() {
            let m = y(i), on = i == row, x = right - zone
            if on { box(CGRect(x: left - 8, y: m - 20, width: right - left + 16, height: 40), 10, hexColor(Theme.orange, 0.22), edge: hexColor(Theme.amber, 0.8), 1.5) }
            text(o.name, 16, left + 6, m, on ? Theme.cream : Theme.dim)
            switch o.kind {
            case .toggle(let k):
                let yes = s[keyPath: k], r = CGRect(x: right - 56, y: m - 12, width: 48, height: 24)
                box(r, 12, yes ? hexColor(Theme.orange) : NSColor(white: 1, alpha: 0.16))
                box(CGRect(x: yes ? r.maxX - 22 : r.minX + 2, y: m - 10, width: 20, height: 20), 10, hexColor(Theme.cream), z: 2)
                text(yes ? "On" : "Off", 14, right - 68, m, yes ? Theme.amber : Theme.faint, .right)
            case .slide(let k, let r, _, let show):
                let u = CGFloat((s[keyPath: k] - r.lowerBound) / (r.upperBound - r.lowerBound))
                box(CGRect(x: x + 6, y: m - 3, width: bar, height: 6), 3, NSColor(white: 1, alpha: 0.16))
                if u > 0.02 { box(CGRect(x: x + 6, y: m - 3, width: bar * u, height: 6), 3, hexColor(Theme.orange), z: 2) }
                box(CGRect(x: x + 6 + bar * u - 8, y: m - 8, width: 16, height: 16), 8, hexColor(Theme.cream), z: 3)
                text(show(s[keyPath: k]), 15, right - 8, m, Theme.amber, .right)
            case .choice, .preset:
                var at = 0, count = 1, name = ""
                if case .choice(let k, let names) = o.kind { at = s[keyPath: k]; count = names.count; name = names[at] } else { at = s.preset ?? -1; count = Settings.presets.count; name = s.preset.map { Settings.presets[$0].name } ?? "Custom" }
                text("◀", 14, x + 12, m, at == 0 ? 0x5A4836 : Theme.amber, .center); text("▶", 14, right - 14, m, at == count - 1 ? 0x5A4836 : Theme.amber, .center)
                text(name, 15, (x + right) / 2, m + 4, Theme.cream, .center)
                for d in 0..<count { let w: CGFloat = 14; box(CGRect(x: (x + right) / 2 + (CGFloat(d) - CGFloat(count) / 2) * (w + 4) + 2, y: m - 14, width: w, height: 3), 1.5, d == at ? hexColor(Theme.orange) : NSColor(white: 1, alpha: 0.18)) }
            }
        }
        let foot = -S.height / 2
        text(option?.note ?? "◀ ▶ to change page", 14, 0, foot + 52, Theme.cream, .center, bold: false)
        text("Arrows or mouse    TAB next page    O or Esc to close", 13, 0, foot + 24, Theme.amber, .center, bold: false)
    }
}
