/// The wings to choose from. Sizes, cells and shape are the makers' published figures; how each one flies is our reading of its class.
/// Unofficial: the names belong to ADVANCE, SUPAIR and NIVIUK.
enum Wing: Int, CaseIterable {
    case white, spectra, eiko, koyot, hiko, mini

    var name: String { ["PI ULS White", "PI ULS Spectra", "Eiko 2  21", "Koyot 5 P  24", "Hiko P  20", "Mini"][rawValue] }
    var note: String {
        ["White and pink. Light, all-round", "Green and black. Light, all-round", "White, orange, red. Easy, playful", "Red and white. Calm, hard to fold", "Magenta and white. Glides far, sharp", "Fast: 70 to 100 km/h, down in 3 min"][rawValue]
    }
    var next: Wing { Wing(rawValue: (rawValue + 1) % Wing.allCases.count)! }

    /// Against the PI ULS: cruising speed, glide, how quickly it rolls and turns, how kindly it lands, and how well it resists folding.
    struct Manner { var speed: Float = 1, glide: Float = 1, roll: Float = 1, turn: Float = 1, soft: Float = 1, firm: Float = 1 }
    var manner: Manner {
        switch self {
        case .white, .spectra: return Manner()
        case .eiko: return Manner(speed: 0.94, glide: 0.98, roll: 1.1, turn: 1.05, soft: 1.05, firm: 1.10)      // EN A, small and handy
        case .koyot: return Manner(speed: 0.96, glide: 0.94, roll: 0.95, turn: 0.96, soft: 1.20, firm: 1.40)     // EN A school wing
        case .hiko: return Manner(speed: 1.00, glide: 1.09, roll: 1.2, turn: 1.04, soft: 0.95, firm: 0.88)      // EN B, more cells, longer and thinner
        case .mini: return Manner(speed: 1.8, glide: 0.40, roll: 1.9, turn: 1.15, soft: 1.5, firm: 1)
        }
    }
    /// Pattern drawn by the panel shader: 0 PI, 1 mini, 2 Eiko, 3 Niviuk.
    var pattern: Int { [0, 0, 2, 3, 3, 1][rawValue] }
    /// Main cloth, first and second accent.
    var colors: [Int] {
        [[0xE6E7EA, 0xDB1F66, 0x27445F], [0x0E8F80, 0x0F1922, 0xE4E8E8], [0xE8E9EA, 0xF07A1E, 0xD42A1E], [0xD8262B, 0xE9EAEC, 0x4C7896], [0xC2185F, 0xE9EAEC, 0x69BE4B], [0xE9EAEA, 0xEC8D62, 0x74A6DA]][rawValue]
    }
    var suit: Int { [0x1F5FCB, 0x2B7FC4, 0x2A3A4A, 0x27425E, 0x2C3038, 0x1F5FCB][rawValue] }
}
