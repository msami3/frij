import Foundation

/// One dish the AI suggests cooking from what's in the user's fridges.
/// Codable so Gemini's JSON reply decodes straight into it.
struct RecipeSuggestion: Codable, Equatable {
    var name: String
    /// Why this dish, e.g. "Uses up your spinach before it goes off."
    var reason: String
    var minutes: Int
    /// Items from the user's fridges that the dish uses, by name.
    var fromFridge: [String]
    /// Anything else to buy. Staples like salt, oil and spices are assumed.
    var extras: [String]
    var steps: [String]
}
