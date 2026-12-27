import SpriteKit

/// The map menu: one card per place.
final class Atlas: SKNode {
    static let size = CGSize(width: 940, height: 560)
    struct Entry {
        var id: String?
        var name: String
        var place: String
        var facts: String
        var best: Int
    }
    private(set) var selected = 0
    var entries: [Entry] = []
    private static var pictures: [String: SKTexture] = [:]
    private let cw: CGFloat = 282, ch: CGFloat = 196, gap: CGFloat = 16

    /// Facts are read from the map files once, without loading the terrain.
    static func list(_ best: (String?) -> Int) -> [Entry] {
        var e = [Entry(id: nil, name: "Invented valley", place: "A new one every time", facts: "Lake, glaciers, short flights", best: best(nil))]
        for id in RealMap.available {
            guard let d = RealMap.folder(id), let j = try? JSONSerialization.jsonObject(with: Data(contentsOf: d.appendingPathComponent("card.json"))) as? [String: Any] else { continue }
            e.append(Entry(id: id, name: j["name"] as? String ?? id, place: j["place"] as? String ?? "", facts: "Launch \(j["launch"] ?? 0) m, landing \(j["landing"] ?? 0) m", best: best(id)))
        }
        return e
    }
    func select(_ i: Int) { selected = min(max(i, 0), max(entries.count - 1, 0)) }
    func move(_ dx: Int, _ dy: Int) {
        let i = selected + dx + dy * 3
        if entries.indices.contains(i) { selected = i } else if dy > 0 { selected = entries.count - 1 }
    }
    private func center(_ i: Int) -> CGPoint { CGPoint(x: CGFloat(i % 3 - 1) * (cw + gap), y: 104 - CGFloat(i / 3) * (ch + gap)) }
    func hit(_ p: CGPoint) -> Int? { entries.indices.first { let c = center($0); return abs(p.x - c.x) < cw / 2 && abs(p.y - c.y) < ch / 2 } }

    private func text(_ t: String, _ size: CGFloat, _ x: CGFloat, _ y: CGFloat, _ hex: Int, _ a: SKLabelHorizontalAlignmentMode = .left, bold: Bool = true) {
        let l = HUD.label(size, a, bold: bold)
        l.text = t; l.fontColor = hexColor(hex); l.position = CGPoint(x: x, y: y); l.zPosition = 5
        addChild(l)
    }
    func refresh(current: String?) {
        removeAllChildren()
        let S = Atlas.size
        let bg = SKShapeNode(rect: CGRect(x: -S.width / 2, y: -S.height / 2, width: S.width, height: S.height), cornerRadius: 24)
        bg.fillColor = NSColor(srgbRed: 0.035, green: 0.06, blue: 0.13, alpha: 0.96)
        bg.strokeColor = NSColor(white: 1, alpha: 0.18)
        addChild(bg)
        text("MAPS", 32, -S.width / 2 + 32, S.height / 2 - 40, 0xFFFFFF)
        text("Haute-Savoie at true scale", 15, S.width / 2 - 32, S.height / 2 - 40, 0x9FB0D0, .right, bold: false)
        for (i, e) in entries.enumerated() {
            let c = center(i), r = CGRect(x: -cw / 2, y: -ch / 2, width: cw, height: ch)
            let crop = SKCropNode(), mask = SKShapeNode(rect: r, cornerRadius: 14)
            mask.fillColor = .white
            crop.maskNode = mask; crop.position = c; crop.zPosition = 1
            let key = e.id ?? "valley"
            if Atlas.pictures[key] == nil {
                let u = e.id.flatMap { RealMap.folder($0) }?.appendingPathComponent("card.jpg") ?? RealMap.folder("midi")?.deletingLastPathComponent().appendingPathComponent("valley.jpg")
                if let u, let im = NSImage(contentsOf: u) { Atlas.pictures[key] = SKTexture(image: im) }
            }
            if let t = Atlas.pictures[key] {
                let s = SKSpriteNode(texture: t); s.setScale(max(cw / t.size().width, ch / t.size().height)); crop.addChild(s)
            } else { crop.addChild(SKSpriteNode(color: hexColor(0x2B4A78), size: r.size)) }
            let shade = SKSpriteNode(color: NSColor(srgbRed: 0.02, green: 0.04, blue: 0.09, alpha: 0.72), size: CGSize(width: cw, height: 66))
            shade.position = CGPoint(x: 0, y: -ch / 2 + 33); shade.zPosition = 2
            crop.addChild(shade)
            addChild(crop)
            let edge = SKShapeNode(rect: r, cornerRadius: 14)
            edge.position = c; edge.zPosition = 4; edge.fillColor = .clear
            edge.strokeColor = i == selected ? .white : NSColor(white: 1, alpha: 0.2); edge.lineWidth = i == selected ? 4 : 1.5
            addChild(edge)
            text(e.name, 18, c.x - cw / 2 + 14, c.y - ch / 2 + 46, 0xFFFFFF)
            text(e.id == nil ? e.place : e.facts, 12.5, c.x - cw / 2 + 14, c.y - ch / 2 + 20, 0xC9D6EE, bold: false)
            if e.best > 0 { text("\(e.best)", 15, c.x + cw / 2 - 14, c.y - ch / 2 + 46, 0xFFE27A, .right) }
            if e.id == current { text("Here now", 13, c.x + cw / 2 - 14, c.y + ch / 2 - 18, 0x7CF29A, .right) }
        }
        if entries.indices.contains(selected) {
            let e = entries[selected]
            text("SPACE to fly at \(e.id == nil ? "a new valley" : e.name)", 16, -S.width / 2 + 32, -S.height / 2 + 46, 0xFFE27A)
        }
        text("Arrows or click to choose    V or Esc to leave", 13, S.width / 2 - 32, -S.height / 2 + 46, 0x9FB0D0, .right, bold: false)
        text("Terrain, photos and buildings: © IGN, open data (Licence Ouverte 2.0)", 11, -S.width / 2 + 32, -S.height / 2 + 20, 0x7F8FAF, bold: false)
    }
}
