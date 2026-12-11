import Foundation

/// A language model that turns a description of the user's food into one dish.
@MainActor
protocol RecipeMaker {
    /// `itemNames` are the user's items, for models that can be restricted to them.
    func suggest(instructions: String, prompt: String, itemNames: [String]) async throws -> RecipeSuggestion
}

/// Suggests dishes to cook from what's in the user's fridges, favouring food that
/// expires soonest.
///
/// Gemini only: in testing, Apple's on-device model listed ingredients that didn't
/// match its own steps and ignored what expired soonest, so there's no fallback to it.
@MainActor
@Observable
final class RecipeSuggester {
    enum State: Equatable {
        case idle
        case thinking
        case suggestion(RecipeSuggestion)
        case failed(String)
    }

    private(set) var state: State = .idle
    /// True when the assistant has changed the recipe since it was suggested.
    private(set) var wasAdjustedInChat = false

    /// The recipe on the Food tab, if one is showing.
    var currentRecipe: RecipeSuggestion? {
        if case .suggestion(let recipe) = state { return recipe }
        return nil
    }

    private let cloud: RecipeMaker = CloudRecipeMaker()
    /// Dishes already suggested, so "Another idea" doesn't repeat itself.
    private var previousDishes: [String] = []

    func suggest(from items: [FoodItem]) async {
        guard !items.isEmpty else { return }
        state = .thinking
        let prompt = Self.prompt(items: items, avoiding: previousDishes)
        let names = Self.ownedNames(items)
        do {
            var recipe = try await cloud.suggest(instructions: Self.instructions, prompt: prompt, itemNames: names)
            recipe = Self.checked(recipe, against: names)
            if let problem = Self.impracticality(of: recipe) {
                throw RecipeProblem(message: problem)
            }
            previousDishes.append(recipe.name)
            wasAdjustedInChat = false
            state = .suggestion(recipe)
        } catch {
            state = .failed("Couldn't come up with a dish right now. Check your connection and try again?")
        }
    }

    /// Shows a recipe the assistant changed (or made) in a conversation, after the
    /// same ingredient checks as a fresh suggestion. Returns what's now shown.
    @discardableResult
    func adjust(to recipe: RecipeSuggestion, items: [FoodItem]) -> RecipeSuggestion {
        let shown = Self.checked(recipe, against: Self.ownedNames(items))
        if !previousDishes.contains(shown.name) { previousDishes.append(shown.name) }
        wasAdjustedInChat = true
        state = .suggestion(shown)
        return shown
    }

    /// The longest a recipe on the Food tab may take, overnight marinades and slow
    /// braises included. Anything longer isn't a practical home recipe.
    static let maxMinutes = 48 * 60

    /// Why a recipe can't be shown, or nil if it's fine. Only covers what code can
    /// check for sure; food safety in the steps is left to the model's rules.
    static func impracticality(of recipe: RecipeSuggestion) -> String? {
        guard recipe.minutes >= 1 else { return "a recipe needs some cooking or prep time" }
        guard recipe.minutes <= maxMinutes else {
            return "\(recipe.minutes) minutes is longer than any practical home recipe (the most allowed is 48 hours)"
        }
        return nil
    }

    struct RecipeProblem: Error { let message: String }

    /// Keeps the two ingredient lists honest:
    /// - "From your fridge" may only name the user's items; anything else moves to
    ///   the shopping list, so the card never claims they have food they don't.
    /// - The shopping list mustn't ask them to buy what they have. In testing the
    ///   model listed "Yogurt for marinade" next to their own yogurt, so extras that
    ///   are one of their items once qualifiers are stripped move to their side.
    static func checked(_ recipe: RecipeSuggestion, against names: [String]) -> RecipeSuggestion {
        var result = recipe
        let owned = Dictionary(names.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var fromFridge: [String] = []
        var extras: [String] = []

        func addOwned(_ name: String) {
            if !fromFridge.contains(where: { $0.lowercased() == name.lowercased() }) { fromFridge.append(name) }
        }
        func addExtra(_ name: String) {
            if !extras.contains(where: { $0.lowercased() == name.lowercased() }) { extras.append(name) }
        }

        for name in recipe.fromFridge {
            // The assistant sees frozen items as "Chicken breast (frozen)" and may
            // copy the label, so fall back to the name without its notes.
            if let mine = owned[name.lowercased()] ?? owned[coreIngredient(name)] { addOwned(mine) } else { addExtra(name) }
        }
        for extra in recipe.extras {
            if let mine = owned[coreIngredient(extra)] { addOwned(mine) } else { addExtra(extra) }
        }
        result.fromFridge = fromFridge
        result.extras = extras
        return result
    }

    /// "Yogurt for marinade" → "yogurt", "Butter (optional)" → "butter". Only strips
    /// trailing notes, so "Peanut butter" stays "peanut butter" and never matches butter.
    static func coreIngredient(_ text: String) -> String {
        var core = text.lowercased()
        if let paren = core.firstIndex(of: "(") { core = String(core[..<paren]) }
        for separator in [" for ", ", ", " to "] {
            if let range = core.range(of: separator) { core = String(core[..<range.lowerBound]) }
        }
        return core.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Item names without repeats (two cartons of milk are one ingredient).
    /// The item names a recipe may list as "From your fridge": soonest-expiring
    /// first, capped, without repeats. Gemini is restricted to exactly these names.
    static func ownedNames(_ items: [FoodItem]) -> [String] {
        uniqueNames(items.prefix(itemLimit))
    }

    private static func uniqueNames(_ items: ArraySlice<FoodItem>) -> [String] {
        var seen = Set<String>()
        return items.map(\.name).filter { seen.insert($0.lowercased()).inserted }
    }

    private static let itemLimit = 40

    static let instructions = """
        You suggest one dish to cook using food the user already has.
        - Suggest a real, well-known dish that people actually cook, the kind found in cookbooks or on restaurant menus, called by its usual name. Never invent a dish or a mash-up name.
        - First look for the classic dish their food naturally points to. For example, eggs, cheese and spinach point to an omelette or frittata. Pick the one that uses the most of their food in the way it's normally used.
        - Prefer the food that expires soonest, so nothing goes to waste.
        - Whenever the dish uses something they have, use theirs: put it in the step's fromFridge, never in toBuy. For example, if they have fresh tomatoes, don't tell them to buy canned ones; if they have bread, don't add rolls.
        - Use every item of theirs that the dish traditionally includes, including what it's normally served with: like parmesan and eggs in a carbonara, or tortillas to serve with fajitas.
        - Build the dish mostly from their food. Keep extra ingredients to a few common things they might need to buy.
        - Assume they have salt, pepper, cooking oil, water and common dried spices. Don't list those in toBuy.
        - For each step, list every ingredient that step uses: their food in fromFridge, by its name on their list, and anything else, like butter or soy sauce they don't have, in toBuy. Only list what that step's text uses.
        - Only use food from their list if it belongs in the dish. Never add an item just because it expires soon, and never mention food that isn't in the dish.
        - Only if one of the fridge ingredients you chose is marked frozen, make the first step thawing it. Otherwise never mention thawing.
        - Keep the steps short and clear, like a friend explaining it: 3 to 8 steps.
        - Every recipe must be safe and practical for a home cook: cook meat, poultry, fish and eggs to safe temperatures, never leave perishable food out for hours, use only real food, and give a realistic total time.
        - The reason is one friendly sentence saying which of their food it uses up.
        """

    /// The user's food in plain words, soonest expiration first, with relative
    /// dates so the model never does date math. Capped to keep the prompt small.
    private static func prompt(items: [FoodItem], avoiding previous: [String], limit: Int = itemLimit) -> String {
        let food = items.prefix(limit).map { item -> String in
            // "Other" items (spices, formula…) don't expire; useful for seasoning a dish.
            guard let days = item.daysUntilExpiration() else {
                return "- \(item.name), in the pantry"
            }
            let when = switch days {
            case ..<0: "already past its date"
            case 0: "expires today"
            case 1: "expires tomorrow"
            default: "expires in \(days) days"
            }
            return "- \(item.name)\(item.isFrozen ? " (frozen)" : ""), \(when)"
        }
        .joined(separator: "\n")

        var prompt = "Here's the food I have:\n\(food)\n\nWhat should I cook?"
        if !previous.isEmpty {
            prompt += " Suggest something different from: \(previous.joined(separator: ", "))."
        }
        return prompt
    }
}
