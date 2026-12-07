import Foundation
import FoundationModels

/// Recipe suggestions from Apple's on-device model, returned as structured data
/// (not free text) so every field is reliably present.
@available(iOS 26.0, *)
@MainActor
final class OnDeviceRecipeMaker: RecipeMaker {
    /// `itemNames` isn't enforced here; `RecipeSuggester` checks the result instead.
    func suggest(instructions: String, prompt: String, itemNames: [String]) async throws -> RecipeSuggestion {
        // A fresh session per suggestion keeps the small context window clear.
        let session = LanguageModelSession(instructions: instructions)
        let recipe = try await session.respond(to: prompt, generating: GeneratedRecipe.self).content
        return RecipeSuggestion(
            name: recipe.name,
            reason: recipe.reason,
            minutes: recipe.minutes,
            fromFridge: recipe.fromFridge,
            extras: recipe.extras,
            steps: recipe.steps
        )
    }
}

@available(iOS 26.0, *)
@Generable
private struct GeneratedRecipe {
    @Guide(description: "Name of the dish")
    var name: String

    @Guide(description: "One friendly sentence saying which of the user's food it uses up")
    var reason: String

    @Guide(description: "Total time to make it, in minutes", .range(5...180))
    var minutes: Int

    @Guide(description: "Items from the user's food list that the dish uses, with the same names")
    var fromFridge: [String]

    @Guide(description: "Extra ingredients the user may need to buy, not including salt, pepper, oil or spices", .maximumCount(5))
    var extras: [String]

    @Guide(description: "Short cooking steps in order", .count(3...8))
    var steps: [String]
}
