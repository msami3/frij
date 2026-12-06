import Foundation

/// A language model that turns a description of the user's food into one dish.
@MainActor
protocol RecipeMaker {
    func suggest(instructions: String, prompt: String) async throws -> RecipeSuggestion
}

/// Suggests dishes to cook from what's in the user's fridges, favouring food that
/// expires soonest.
///
/// Gemini goes first: in testing, Apple's on-device model listed ingredients that
/// didn't match its own steps and ignored what expired soonest. The on-device model
/// is the fallback when Gemini can't be reached (offline, quota, outage).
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
    /// Whether the current suggestion came from this device rather than Gemini.
    private(set) var lastSuggestionWasOnDevice = false

    private let cloud: RecipeMaker = CloudRecipeMaker()
    private let onDevice: RecipeMaker?
    /// Dishes already suggested, so "Another idea" doesn't repeat itself.
    private var previousDishes: [String] = []

    init() {
        if #available(iOS 26.0, *), AIModelChoice.usesOnDevice {
            onDevice = OnDeviceRecipeMaker()
        } else {
            onDevice = nil
        }
    }

    func suggest(from items: [FoodItem]) async {
        guard !items.isEmpty else { return }
        state = .thinking
        let prompt = Self.prompt(items: items, avoiding: previousDishes)
        do {
            let recipe: RecipeSuggestion
            do {
                recipe = try await cloud.suggest(instructions: Self.instructions, prompt: prompt)
                lastSuggestionWasOnDevice = false
            } catch {
                guard let onDevice else { throw error }
                recipe = try await onDevice.suggest(instructions: Self.instructions, prompt: prompt)
                lastSuggestionWasOnDevice = true
            }
            previousDishes.append(recipe.name)
            state = .suggestion(recipe)
        } catch {
            state = .failed("Couldn't come up with a dish right now. Check your connection and try again?")
        }
    }

    static let instructions = """
        You suggest one realistic, home-cooked dish using food the user already has.
        - Prefer the food that expires soonest, so nothing goes to waste.
        - Build the dish mostly from their food. Keep extra ingredients to a few common things they might need to buy.
        - Assume they have salt, pepper, cooking oil, water and common dried spices. Don't list those as extras.
        - Only list fridge ingredients that appear in their list and that the dish actually uses, with the same names.
        - The steps must only mention ingredients the dish uses. Never mention food from their list that isn't in the dish.
        - Only if one of the fridge ingredients you chose is marked frozen, make the first step thawing it. Otherwise never mention thawing.
        - Keep the steps short and clear, like a friend explaining it: 3 to 8 steps.
        - The reason is one friendly sentence saying which of their food it uses up.
        """

    /// The user's food in plain words, soonest expiration first, with relative
    /// dates so the model never does date math. Capped to keep the prompt small.
    private static func prompt(items: [FoodItem], avoiding previous: [String], limit: Int = 40) -> String {
        let food = items.prefix(limit).map { item -> String in
            let days = item.daysUntilExpiration()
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
