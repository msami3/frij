import Foundation
import FirebaseAILogic

/// Recipe suggestions from Gemini, which replies with JSON matching a schema so
/// it decodes straight into `RecipeSuggestion`.
@MainActor
final class CloudRecipeMaker: RecipeMaker {
    enum CloudRecipeError: Error {
        case emptyReply
    }

    /// `fromFridge` can only hold the user's own item names: Gemini is held to
    /// the list, so it can't claim they have food they don't.
    private static func schema(itemNames: [String]) -> Schema { Schema.object(
        properties: [
            "name": .string(description: "Name of the dish"),
            "reason": .string(description: "One friendly sentence saying which of the user's food it uses up"),
            "minutes": .integer(description: "Total time to make it, in minutes", minimum: 5, maximum: 180),
            "fromFridge": .array(
                items: .enumeration(values: itemNames),
                description: "Items from the user's food list that the dish uses, with the same names"
            ),
            "extras": .array(
                items: .string(),
                description: "Extra ingredients the user may need to buy, not including salt, pepper, oil or spices",
                maxItems: 5
            ),
            "steps": .array(items: .string(), description: "Short cooking steps in order", minItems: 3, maxItems: 8),
        ],
        propertyOrdering: ["name", "reason", "minutes", "fromFridge", "extras", "steps"]
    ) }

    func suggest(instructions: String, prompt: String, itemNames: [String]) async throws -> RecipeSuggestion {
        let model = FirebaseAI.firebaseAI(backend: .googleAI()).generativeModel(
            modelName: CloudBrain.modelName,
            generationConfig: GenerationConfig(responseMIMEType: "application/json", responseSchema: Self.schema(itemNames: itemNames)),
            systemInstruction: ModelContent(role: "system", parts: instructions),
            requestOptions: RequestOptions(timeout: 30)
        )
        let response = try await model.generateContent(prompt)
        guard let json = response.text?.data(using: .utf8) else {
            throw CloudRecipeError.emptyReply
        }
        return try JSONDecoder().decode(RecipeSuggestion.self, from: json)
    }
}
