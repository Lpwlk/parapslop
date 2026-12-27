import SpriteKit

/// The skill tree panel. Lays itself out once per change; the game drives the selection.
final class Hangar: SKNode {
    static let size = CGSize(width: 790, height: 690)
    private let cw: CGFloat = 176, ch: CGFloat = 92, gx: CGFloat = 13, gy: CGFloat = 22
    private(set) var selected = 0

    private func center(_ s: Skill) -> CGPoint {
        CGPoint(x: (CGFloat(s.col) - 1.5) * (cw + gx), y: 172 - CGFloat(s.row) * (ch + gy))
    }
    func move(_ dx: Int, _ dy: Int) {
        let s = skills[selected], c = (s.col + dx + 4) % 4, r = min(max(s.row + dy, 0), 3)
        selected = skills.firstIndex { $0.col == c && $0.row == r }!
    }
    /// Returns the skill under a point given in this node's space.
    func hit(_ p: CGPoint) -> Int? {
        skills.firstIndex { let c = center($0); return abs(p.x - c.x) < cw / 2 && abs(p.y - c.y) < ch / 2 }
    }
    func select(_ i: Int) { selected = i }

    private func text(_ t: String, _ size: CGFloat, _ x: CGFloat, _ y: CGFloat, _ hex: Int, _ a: SKLabelHorizontalAlignmentMode = .left, bold: Bool = true) {
        let l = HUD.label(size, a, bold: bold)
        l.text = t; l.fontColor = hexColor(hex); l.position = CGPoint(x: x, y: y); l.zPosition = 3
        addChild(l)
    }
    private static var icons: [String: SKTexture] = [:]
    private func icon(_ name: String) -> SKTexture {
        if let t = Hangar.icons[name] { return t }
        let cfg = NSImage.SymbolConfiguration(pointSize: 44, weight: .semibold).applying(.init(paletteColors: [.white]))
        let img = (NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)!).withSymbolConfiguration(cfg)!
        let t = SKTexture(image: img)
        Hangar.icons[name] = t
        return t
    }

    func refresh(_ p: Progress) {
        removeAllChildren()
        let S = Hangar.size
        let bg = SKShapeNode(rect: CGRect(x: -S.width / 2, y: -S.height / 2, width: S.width, height: S.height), cornerRadius: 24)
        bg.fillColor = NSColor(srgbRed: 0.035, green: 0.06, blue: 0.13, alpha: 0.96)
        bg.strokeColor = NSColor(white: 1, alpha: 0.18)
        addChild(bg)
        text("HANGAR", 32, -S.width / 2 + 28, S.height / 2 - 40, 0xFFFFFF)
        text("\(p.feathers) feathers", 22, S.width / 2 - 28, S.height / 2 - 36, 0xFFE27A, .right)
        text("1 per 10 points flown", 13, S.width / 2 - 28, S.height / 2 - 58, 0x9FB0D0, .right, bold: false)
        let tint = [0x2F8FE0, 0x22A06B, 0xE0662F, 0xB04AD8]
        for (i, b) in branches.enumerated() { text(b, 15, (CGFloat(i) - 1.5) * (cw + gx), 172 + ch / 2 + 20, 0xDDE6F7, .center) }

        for s in skills {
            for n in s.needs {
                let q = skills.first { $0.id == n }!, a = center(q), b = center(s), path = CGMutablePath()
                path.move(to: CGPoint(x: a.x, y: a.y - ch / 2)); path.addLine(to: CGPoint(x: b.x, y: b.y + ch / 2))
                let l = SKShapeNode(path: path)
                l.lineWidth = 5
                l.strokeColor = p.perks.has(n) ? hexColor(0xFFE27A) : NSColor(white: 1, alpha: 0.25)
                l.zPosition = 1
                addChild(l)
            }
        }
        for (i, s) in skills.enumerated() {
            let c = center(s), st = p.status(s), on = st == .owned, open = st != .locked
            let card = SKShapeNode(rect: CGRect(x: -cw / 2, y: -ch / 2, width: cw, height: ch), cornerRadius: 14)
            card.position = c
            card.fillColor = on ? hexColor(tint[s.col]) : hexColor(open ? 0x26355A : 0x151C30)
            card.strokeColor = i == selected ? .white : st == .buyable ? hexColor(0xFFE27A) : NSColor(white: 1, alpha: 0.15)
            card.lineWidth = i == selected ? 4 : 2
            card.zPosition = 2
            addChild(card)
            let tx = icon(s.icon), k = 30 / max(tx.size().width, tx.size().height), sp = SKSpriteNode(texture: tx)
            sp.setScale(k)
            sp.position = CGPoint(x: c.x - cw / 2 + 28, y: c.y + 18)
            sp.alpha = open ? 1 : 0.35
            sp.zPosition = 3
            addChild(sp)
            text(s.name, 14.5, c.x - cw / 2 + 14, c.y - 16, open ? 0xFFFFFF : 0x76829E)
            let note = on ? "Owned" : st == .locked ? "Locked" : "\(s.cost)"
            text(note, on || st == .locked ? 13 : 18, c.x + cw / 2 - 14, c.y + 20, on ? 0xFFFFFF : st == .buyable ? 0xFFE27A : 0x8D9ABA, .right)
        }
        let s = skills[selected], y = -S.height / 2
        text(s.name, 20, -S.width / 2 + 28, y + 76, 0xFFFFFF)
        text(s.desc, 15, -S.width / 2 + 28, y + 50, 0xC9D6EE, bold: false)
        let missing = s.needs.filter { !p.perks.has($0) }.compactMap { n in skills.first { $0.id == n }?.name }
        let act: (String, Int) = {
            switch p.status(s) {
            case .owned: return ("Fitted and ready", 0x7CF29A)
            case .buyable: return ("SPACE to unlock for \(s.cost)", 0xFFE27A)
            case .tooDear: return ("\(s.cost - p.feathers) more feathers needed", 0xFFB067)
            case .locked: return ("Needs " + missing.joined(separator: " and "), 0xFF9A8B)
            }
        }()
        text(act.0, 16, -S.width / 2 + 28, y + 24, act.1)
        text("Arrows or click to browse    T or Esc to leave", 13, S.width / 2 - 28, y + 24, 0x9FB0D0, .right, bold: false)
    }
}
