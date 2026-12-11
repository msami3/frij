import Foundation
import FirebaseAILogic

/// Recipe suggestions from Gemini, which replies with JSON matching a schema.
@MainActor
final class CloudRecipeMaker: RecipeMaker {
    enum CloudRecipeError: Error {
        case emptyReply
    }

    /// Each step names the ingredients it uses, and the card's ingredient lists
    /// are built from those, so food is only listed if a step actually uses it.
    /// With separate lists, Gemini listed milk (expiring soon) for fried rice
    /// without using it, and left out the rice and soy sauce the steps did use.
    ///
    /// A step's `fromFridge` can only hold the user's own item names, so Gemini
    /// can't claim they have food they don't. Fields are written in
    /// `propertyOrdering` order, so the reason comes last, after the steps.
    private static func schema(itemNames: [String]) -> Schema {
        let step = Schema.object(
            properties: [
                "text": .string(description: "One short cooking step"),
                "fromFridge": .array(
                    items: .enumeration(values: itemNames),
                    description: "Items from the user's food list that this step uses, with the same names. Empty if none"
                ),
                "toBuy": .array(
                    items: .string(),
                    description: "Ingredients this step uses that aren't on the user's list, not counting salt, pepper, oil, water or common spices. Empty if none"
                ),
            ],
            propertyOrdering: ["text", "fromFridge", "toBuy"]
        )
        return .object(
            properties: [
                "name": .string(description: "Name of the dish"),
                "steps": .array(items: step, description: "Cooking steps in order", minItems: 3, maxItems: 8),
                "minutes": .integer(description: "Total time to make it, in minutes", minimum: 5, maximum: 180),
                "reason": .string(description: "One friendly sentence saying which of the user's food the steps use up. Only mention food the steps use"),
            ],
            propertyOrdering: ["name", "steps", "minutes", "reason"]
        )
    }

    /// The reply as Gemini sends it, before the ingredient lists are gathered.
    private struct Reply: Decodable {
        struct Step: Decodable {
            let text: String
            let fromFridge: [String]?
            let toBuy: [String]?
        }
        let name: String
        let steps: [Step]
        let minutes: Int
        let reason: String
    }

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
        let reply = try JSONDecoder().decode(Reply.self, from: json)
        debugLog("recipe \(reply.name): \(reply.steps.map { "\($0.text) [\(($0.fromFridge ?? []).joined(separator: ", ")) | \(($0.toBuy ?? []).joined(separator: ", "))]" })")
        return RecipeSuggestion(
            name: reply.name,
            reason: reply.reason,
            minutes: reply.minutes,
            fromFridge: Self.gathered(reply.steps.map { $0.fromFridge ?? [] }),
            extras: Self.gathered(reply.steps.map { $0.toBuy ?? [] }),
            steps: reply.steps.map(\.text)
        )
    }

    /// Every ingredient across the steps, in the order first used, without repeats.
    private static func gathered(_ perStep: [[String]]) -> [String] {
        var seen = Set<String>()
        return perStep.joined().filter { seen.insert($0.lowercased()).inserted }
    }
}
