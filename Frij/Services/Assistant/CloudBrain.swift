import Foundation
import FirebaseAILogic

/// Gemini through Firebase AI Logic: the assistant's main model.
/// No API key lives in the app: requests go through the Firebase project.
@MainActor
final class CloudBrain: AssistantBrain {
    /// Stable, fast Gemini model on the free tier: replies in under a second.
    /// `gemini-3.8-flash` took ~19 s per reply, too slow for voice. See
    /// https://firebase.google.com/docs/ai-logic/models before changing it.
    static let modelName = "gemini-3.5-flash-lite"

    /// Upper bound on tool-call round trips per user message, so a confused
    /// model can't loop forever.
    private static let maxToolRounds = 5

    private let tools: AssistantTools
    private let chat: Chat

    /// `itemNames` are the user's items. A recipe's fromFridge may only use these
    /// exact names: otherwise Gemini writes "Chicken" for their "Chicken breast"
    /// and the app, which can't safely guess, sends it to the shopping list.
    init(instructions: String, tools: AssistantTools, itemNames: [String]) {
        self.tools = tools
        let addFoodItem = FunctionDeclaration(
            name: FoodItemAdder.toolName,
            description: FoodItemAdder.toolDescription,
            parameters: [
                "name": .string(description: FoodItemAdder.nameDescription),
                "expirationDate": .string(description: FoodItemAdder.dateDescription),
                "frozen": .boolean(description: FoodItemAdder.frozenDescription),
                "fridge": .string(description: AssistantTools.fridgeDescription),
            ],
            optionalParameters: ["frozen", "fridge"]
        )
        let addOtherItem = FunctionDeclaration(
            name: AssistantTools.addOtherName,
            description: AssistantTools.addOtherDescription,
            parameters: [
                "name": .string(description: AssistantTools.otherNameDescription),
                "fridge": .string(description: AssistantTools.fridgeDescription),
            ],
            optionalParameters: ["fridge"]
        )
        let updateRecipe = FunctionDeclaration(
            name: AssistantTools.updateRecipeName,
            description: AssistantTools.updateRecipeDescription,
            parameters: [
                "name": .string(description: AssistantTools.recipeNameDescription),
                "minutes": .integer(description: AssistantTools.recipeMinutesDescription),
                "fromFridge": .array(
                    items: itemNames.isEmpty ? .string() : .enumeration(values: itemNames),
                    description: AssistantTools.recipeFromFridgeDescription
                ),
                "extras": .array(items: .string(), description: AssistantTools.recipeExtrasDescription),
                "steps": .array(items: .string(), description: AssistantTools.recipeStepsDescription),
                "reason": .string(description: AssistantTools.recipeReasonDescription),
            ],
            optionalParameters: ["minutes", "reason"]
        )
        let updateFoodItem = FunctionDeclaration(
            name: AssistantTools.updateToolName,
            description: AssistantTools.updateToolDescription,
            parameters: [
                "currentName": .string(description: AssistantTools.currentNameDescription),
                "newName": .string(description: AssistantTools.newNameDescription),
                "newExpirationDate": .string(description: AssistantTools.newDateDescription),
                "frozen": .boolean(description: AssistantTools.frozenDescription),
            ],
            optionalParameters: ["newName", "newExpirationDate", "frozen"]
        )
        // Gemini rejects function declarations with no properties, so `reason` is an optional placeholder.
        let endConversation = FunctionDeclaration(
            name: AssistantTools.endConversationName,
            description: AssistantTools.endConversationDescription,
            parameters: ["reason": .string(description: AssistantTools.endReasonDescription)],
            optionalParameters: ["reason"]
        )
        let model = FirebaseAI.firebaseAI(backend: .googleAI()).generativeModel(
            modelName: Self.modelName,
            tools: [.functionDeclarations([addFoodItem, addOtherItem, updateFoodItem, updateRecipe, endConversation])],
            systemInstruction: ModelContent(role: "system", parts: instructions),
            // Fail fast instead of the SDK's 180-second default: someone is waiting to hear a reply.
            requestOptions: RequestOptions(timeout: 30)
        )
        chat = model.startChat()
    }

    func prewarm() {}

    func respond(to text: String) async throws -> String {
        var response = try await chat.sendMessage(text)

        for _ in 0..<Self.maxToolRounds {
            let calls = response.functionCalls
            guard !calls.isEmpty else { break }

            var results: [FunctionResponsePart] = []
            var ended = false
            for call in calls {
                let result: String
                if call.name == FoodItemAdder.toolName,
                   case let .string(name)? = call.args["name"],
                   case let .string(date)? = call.args["expirationDate"] {
                    var isFrozen = false
                    if case let .bool(value)? = call.args["frozen"] { isFrozen = value }
                    let fridge = Self.string(call.args["fridge"])
                    debugLog("tool addFoodItem(name: \(name), expirationDate: \(date), frozen: \(isFrozen), fridge: \(fridge ?? "-"))")
                    result = await tools.adder.add(name: name, expirationDate: date, isFrozen: isFrozen, fridge: fridge)
                } else if call.name == AssistantTools.addOtherName,
                          case let .string(name)? = call.args["name"] {
                    let fridge = Self.string(call.args["fridge"])
                    debugLog("tool addOtherItem(name: \(name), fridge: \(fridge ?? "-"))")
                    result = await tools.addOther(name, fridge)
                } else if call.name == AssistantTools.updateRecipeName,
                          case let .string(name)? = call.args["name"] {
                    var minutes: Int?
                    if case let .number(value)? = call.args["minutes"] { minutes = Int(value) }
                    let change = AssistantTools.RecipeChange(
                        name: name,
                        minutes: minutes,
                        fromFridge: Self.strings(call.args["fromFridge"]),
                        extras: Self.strings(call.args["extras"]),
                        steps: Self.strings(call.args["steps"]),
                        reason: Self.string(call.args["reason"])
                    )
                    debugLog("tool updateRecipe(\(change.name), fromFridge: \(change.fromFridge), extras: \(change.extras), \(change.steps.count) steps)")
                    result = await tools.updateRecipe(change)
                } else if call.name == AssistantTools.updateToolName,
                          case let .string(currentName)? = call.args["currentName"] {
                    var change = AssistantTools.ItemChange(currentName: currentName)
                    if case let .string(value)? = call.args["newName"] { change.newName = value }
                    if case let .string(value)? = call.args["newExpirationDate"] { change.newExpirationDate = value }
                    if case let .bool(value)? = call.args["frozen"] { change.isFrozen = value }
                    debugLog("tool updateFoodItem(\(change))")
                    result = await tools.update(change)
                } else if call.name == AssistantTools.endConversationName {
                    debugLog("tool endConversation")
                    result = await tools.endConversation()
                    // Only stop if the app actually closed it (it refuses when the user isn't done).
                    ended = result.hasPrefix("Conversation closed")
                } else {
                    result = "Unknown tool or missing arguments."
                }
                results.append(FunctionResponsePart(name: call.name, response: ["result": .string(result)]))
            }
            // The screen is closing, so don't wait for a reply nobody will hear.
            if ended { return "" }
            response = try await chat.sendMessage([ModelContent(role: "user", parts: results)])
        }

        let reply = response.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return reply.isEmpty ? "Sorry, could you say that again?" : reply
    }

    private static func string(_ value: JSONValue?) -> String? {
        if case let .string(text)? = value, !text.isEmpty { return text }
        return nil
    }

    private static func strings(_ value: JSONValue?) -> [String] {
        guard case let .array(values)? = value else { return [] }
        return values.compactMap { if case let .string(text) = $0 { text } else { nil } }
    }
}
