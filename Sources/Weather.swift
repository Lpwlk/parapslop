/// The day you choose to fly in. It sets the light and, just as much, the air.
enum Weather: Int, CaseIterable {
    case fine, dusk, windy, overcast

    var name: String { ["Fine day", "Dusk", "Windy", "Overcast"][rawValue] }
    var note: String { ["Thermals and valley breeze", "Golden light, soft evening lift", "Ridge lift, rough lee sides", "Grey and calm, weak thermals"][rawValue] }
    /// How much of the flying day has gone at take-off. A flight lasts as long either way; the sun just moves less.
    var start: Float { self == .dusk ? 0.84 : 0 }
    /// Strength of the weather's own wind.
    var wind: Float { [1, 0.7, 1.75, 0.6][rawValue] }
    /// Strength of the sun on the ground, and the warmth the ground still gives back in the evening.
    var warmth: Float { self == .overcast ? 0.5 : 1 }
    var evening: Float { self == .dusk ? 0.5 : 0 }
    /// How closed the cloud cover is.
    var grey: Float { self == .overcast ? 1 : 0 }
    /// How hazy the air is against a clear midday.
    var haze: Float { [1, 1.9, 0.75, 1.3][rawValue] }
    /// Mist on the valley floor.
    var mist: Float { [0.10, 0.85, 0, 0.75][rawValue] }
    var next: Weather { Weather(rawValue: (rawValue + 1) % Weather.allCases.count)! }
    var previous: Weather { Weather(rawValue: (rawValue + Weather.allCases.count - 1) % Weather.allCases.count)! }
}
