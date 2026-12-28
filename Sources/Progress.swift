import Foundation

struct Skill {
    let id: String, name: String, desc: String, icon: String, cost: Int, col: Int, row: Int, needs: [String]
}

let branches = ["WING", "GEAR", "PILOT", "BOOST"]
let skills: [Skill] = [
    Skill(id: "w1", name: "Crisp Profile", desc: "Cleaner airfoil: you sink 10% slower.", icon: "wind", cost: 60, col: 0, row: 0, needs: []),
    Skill(id: "w2", name: "Race Bar", desc: "Bar reaches the full 60 km/h and wastes less height.", icon: "gauge.with.needle", cost: 140, col: 0, row: 1, needs: ["w1"]),
    Skill(id: "w3", name: "Carving Tips", desc: "Tighter circles that lose less height.", icon: "arrow.triangle.2.circlepath", cost: 260, col: 0, row: 2, needs: ["w2"]),
    Skill(id: "w4", name: "Comp Wing", desc: "A long, slender race wing: another 20% less sink.", icon: "trophy.fill", cost: 480, col: 0, row: 3, needs: ["w3", "g3"]),
    Skill(id: "g1", name: "Pod Harness", desc: "Tuck your legs into a cocoon: cruise 10% faster.", icon: "figure.seated.side", cost: 60, col: 1, row: 0, needs: []),
    Skill(id: "g2", name: "Thermal Sniffer", desc: "Thermals feel 20% wider and stronger.", icon: "tornado", cost: 140, col: 1, row: 1, needs: ["g1"]),
    Skill(id: "g3", name: "Gap Reader", desc: "Passing up to 15 m above a gap counts too.", icon: "scope", cost: 260, col: 1, row: 2, needs: ["g2"]),
    Skill(id: "g4", name: "Golden Hour", desc: "Sunset comes 90 seconds later.", icon: "sunset.fill", cost: 480, col: 1, row: 3, needs: ["g3"]),
    Skill(id: "p1", name: "Quick Hands", desc: "Turns and 360s engage 45% faster.", icon: "hand.raised.fill", cost: 60, col: 2, row: 0, needs: []),
    Skill(id: "p2", name: "Cat Landing", desc: "Forgiving touchdowns, and deep brakes stall much later.", icon: "pawprint.fill", cost: 140, col: 2, row: 1, needs: ["p1"]),
    Skill(id: "p3", name: "Acro Licence", desc: "Every 360 scores double.", icon: "hurricane", cost: 260, col: 2, row: 2, needs: ["p2"]),
    Skill(id: "p4", name: "Reserve Chute", desc: "Once per flight, a crash or tree becomes a bumpy landing.", icon: "umbrella.fill", cost: 480, col: 2, row: 3, needs: ["p3"]),
    Skill(id: "b1", name: "Air Bottle", desc: "Press E or Shift for one blast of speed and height.", icon: "flame.fill", cost: 60, col: 3, row: 0, needs: []),
    Skill(id: "b2", name: "Twin Bottles", desc: "Carry one more boost.", icon: "plus", cost: 140, col: 3, row: 1, needs: ["b1"]),
    Skill(id: "b3", name: "Refill", desc: "Every third gap tops up one boost.", icon: "arrow.clockwise", cost: 260, col: 3, row: 2, needs: ["b2"]),
    Skill(id: "b4", name: "Afterburner", desc: "Boosts last longer and push 40% harder.", icon: "bolt.fill", cost: 480, col: 3, row: 3, needs: ["b3", "p3"]),
]

/// What the owned skills do to a flight.
struct Perks {
    var owned: Set<String> = []
    var wing = Wing.white
    init(owned: Set<String> = [], mini: Bool = false, wing: Wing = .white) { self.owned = owned; self.wing = mini ? .mini : wing }
    /// The mini wing: small, fast and lively, and it sinks more.
    var mini: Bool { get { wing == .mini } set { if newValue { wing = .mini } else if wing == .mini { wing = .white } } }
    private var manner: Wing.Manner { wing.manner }
    func has(_ s: String) -> Bool { owned.contains(s) }
    static let all = Perks(owned: Set(skills.map(\.id)))

    var sink: Float { (has("w1") ? 0.9 : 1) * (has("w4") ? 0.8 : 1) }
    var barSpeed: Float { mini ? (has("w2") ? 10.2 : 8.7) : has("w2") ? 5.6 : 3.8 }
    var barDrag: Float { has("w2") ? 0.6 : 1 }
    var turn: Float { (has("w3") ? 1.35 : 1.1) * (has("g1") ? 1.2 : 1) * manner.turn }
    var turnLoss: Float { has("w3") ? 0.7 : 1.3 }
    var trim: Float { (has("g1") ? 11.8 : 10.8) * manner.speed }
    var topSpeed: Float { (mini ? 120 : 60) / 3.6 }
    /// Tames the brakes of the faster mini, so that holding a turn circles instead of diving.
    var bite: Float { mini ? 1.30 * (10.8 / trim) * (10.8 / trim) : 1 }
    /// Glide compared with the big wing at the same settings.
    var reach: Float { mini ? manner.glide : trim / 10.8 * manner.glide }
    /// How well it resists folding.
    var firm: Float { manner.firm }
    var thermal: Float { has("g2") ? 1.2 : 1 }
    /// How far above the opening a pass still counts.
    var over: Float { has("g3") ? 15 : 3 }
    var day: Float { has("g4") ? 630 : 540 }
    var roll: Float { (has("p1") ? 3.2 : 2.2) * manner.roll }
    var soft: Float { (has("p2") ? 1.4 : 1) * manner.soft }
    var stallTime: Float { has("p2") ? 5 : 2.6 }
    var maxBoosts: Int { (has("b1") ? 1 : 0) + (has("b2") ? 1 : 0) }
    var boostTime: Float { has("b4") ? 2.6 : 1.8 }
    var boostPower: Float { has("b4") ? 1.4 : 1 }
}

/// Feathers (the currency) and owned skills. One feather per 10 points scored.
final class Progress {
    private(set) var feathers = 0
    private(set) var perks = Perks()
    private let save: Bool

    init(save: Bool) {
        self.save = save
        guard save else { return }
        let d = UserDefaults.standard
        if d.object(forKey: "feathers") == nil {
            d.set(d.integer(forKey: "best") / 10, forKey: "feathers")     // credit for flights before the hangar opened
        }
        feathers = d.integer(forKey: "feathers")
        perks.owned = Set(d.stringArray(forKey: "skills") ?? []).intersection(skills.map(\.id))
        // Earlier versions knew three wings, kept as two switches
        perks.wing = (d.object(forKey: "wing") as? Int).flatMap(Wing.init) ?? (d.bool(forKey: "mini") ? .mini : d.bool(forKey: "spectra") ? .spectra : .white)
    }
    /// For screenshots and simulations.
    convenience init(feathers: Int, perks: Perks) {
        self.init(save: false)
        self.feathers = feathers
        self.perks = perks
    }
    private func store() {
        guard save else { return }
        UserDefaults.standard.set(feathers, forKey: "feathers")
        UserDefaults.standard.set(perks.owned.sorted(), forKey: "skills")
        UserDefaults.standard.set(perks.wing.rawValue, forKey: "wing")
    }
    /// The next wing on the rack.
    func swapWing() { perks.wing = perks.wing.next; store() }
    func earn(_ n: Int) { feathers += n; store() }

    enum Status { case owned, buyable, tooDear, locked }
    func status(_ s: Skill) -> Status {
        if perks.has(s.id) { return .owned }
        if !s.needs.allSatisfy(perks.has) { return .locked }
        return feathers >= s.cost ? .buyable : .tooDear
    }
    func buy(_ s: Skill) -> Bool {
        guard status(s) == .buyable else { return false }
        feathers -= s.cost
        perks.owned.insert(s.id)
        store()
        return true
    }
}
