import Foundation

/// A language model the assistant can talk to. Each one is given the same
/// instructions and the same tools (see `AssistantTools`).
@MainActor
protocol AssistantBrain {
    /// Sends the user's words and returns the model's reply, running any tool calls along the way.
    func respond(to text: String) async throws -> String
    /// Loads the model ahead of the first message, if supported.
    func prewarm()
}

/// One conversation with Frij's assistant. It can add food (or "Other" items
/// like spices) to any of the user's fridges, fix an item's name, date or frozen
/// state, and help with the recipe on the Food tab: answer questions about it
/// and change it, which updates the Food tab too.
///
/// Talks only to Gemini (through Firebase AI Logic). Apple's on-device model used
/// to be a backup, but in testing it called the wrong tools and gave weaker food
/// advice, so when Gemini can't be reached the assistant says so instead. The model can't change anything directly: it calls a tool, and the
/// app does the work.
@MainActor
@Observable
final class FoodAssistant: Identifiable {
    struct Message: Identifiable {
        enum Kind {
            case user(String)
            case assistant(String)
            /// An item the assistant saved. `itemID` is nil once it has been undone.
            /// `expirationDate` is nil for "Other" items. `fridgeName` is only set
            /// when the user has more than one fridge.
            case added(name: String, expirationDate: Date?, isFrozen: Bool, fridgeName: String?, itemID: String?)
            /// An existing item the assistant changed (name, date or frozen).
            case edited(name: String, expirationDate: Date?, isFrozen: Bool)
            /// The assistant changed (or made) the recipe on the Food tab.
            case recipeUpdated(name: String)
        }

        let id = UUID()
        var kind: Kind
    }

    let id = UUID()
    private(set) var messages: [Message] = []
    private(set) var isThinking = false
    private(set) var hasStarted = false
    /// Set when the model calls the end-conversation tool; the view then closes.
    private(set) var isFinished = false
    /// Picked once per conversation so the spoken greeting matches the bubble.
    let greeting: String

    private let fridges: FridgeStore
    private let pantry: AllItemsStore
    private let kitchen: RecipeSuggester
    /// Where new items go when the user doesn't name a fridge: the one they
    /// started from, the only one they have, or the last one used.
    private var defaultFridge: Fridge?
    /// Which fridge each item added in this conversation went into, for Undo.
    private var addedIn: [String: FridgeItemsStore] = [:]
    /// The recipe as the model last saw it, so it can be told when the Food tab
    /// shows something else (the user tapped "Another idea" mid-conversation).
    private var recipeTheModelKnows: RecipeSuggestion?

    /// Always Gemini. There's deliberately no weaker fallback model: a smaller
    /// model giving food or recipe advice isn't worth the risk.
    private var brain: AssistantBrain!
    /// What the user said most recently, so ending the conversation can be checked against it.
    private var lastUserText = ""

    init(focus: AssistantHub.Focus, fridges: FridgeStore, pantry: AllItemsStore, kitchen: RecipeSuggester) {
        self.fridges = fridges
        self.pantry = pantry
        self.kitchen = kitchen
        switch focus {
        case .fridge(let fridge):
            defaultFridge = fridge
        case .general, .recipe:
            defaultFridge = fridges.fridges.count == 1 ? fridges.fridges.first : nil
        }
        let recipe = kitchen.currentRecipe
        recipeTheModelKnows = recipe
        greeting = Self.greeting(for: focus, recipe: recipe)

        let tools = AssistantTools(
            adder: FoodItemAdder { [weak self] name, date, isFrozen, fridgeName in
                await self?.addItem(name: name, expirationDate: date, isFrozen: isFrozen, fridgeName: fridgeName)
                    ?? "Not added: the conversation has closed."
            },
            addOther: { [weak self] name, fridgeName in
                await self?.addOtherItem(named: name, fridgeName: fridgeName) ?? "Not added: the conversation has closed."
            },
            update: { [weak self] change in
                await self?.updateItem(change) ?? "Not changed: the conversation has closed."
            },
            updateRecipe: { [weak self] change in
                await self?.updateRecipe(change) ?? "Not changed: the conversation has closed."
            },
            endConversation: { [weak self] in
                await self?.endIfUserIsDone() ?? "Conversation closed. Don't reply."
            }
        )
        let instructions = Self.instructions(
            fridges: fridges.fridges,
            entries: pantry.entries,
            defaultFridge: defaultFridge,
            recipe: recipe
        )
        brain = CloudBrain(instructions: instructions, tools: tools, itemNames: RecipeSuggester.ownedNames(pantry.items))
    }

    private static func greeting(for focus: AssistantHub.Focus, recipe: RecipeSuggestion?) -> String {
        switch focus {
        case .fridge(let fridge):
            return [
                "Hey! What's going in \(fridge.name)?",
                "Alright, what've you got for \(fridge.name)?",
                "What are we adding to \(fridge.name)?",
            ].randomElement()!
        case .recipe:
            guard let recipe else { return "Hey! What are you thinking of cooking?" }
            return [
                "Happy to help with the \(recipe.name). What do you want to know?",
                "Let's make some \(recipe.name). What can I help with?",
                "Sure thing. What do you need for the \(recipe.name)?",
            ].randomElement()!
        case .general:
            return [
                "Hey! Want to add some food, or need help cooking?",
                "Hi! What can I do for you?",
            ].randomElement()!
        }
    }

    /// Shows the greeting. Only the first call does anything: the conversation
    /// keeps going when the user switches tabs and comes back.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        messages = [Message(kind: .assistant(greeting))]
        brain.prewarm()
    }

    /// Sends what the user said and returns the assistant's reply (also appended to
    /// `messages`), or nil if the user ended the conversation.
    func send(_ text: String) async -> String? {
        messages.append(Message(kind: .user(text)))
        isThinking = true
        defer { isThinking = false }

        lastUserText = text
        debugLog("user: \(text)")
        let reply = await respond(to: withAppUpdates(text))
        debugLog("assistant: \(reply) [finished: \(isFinished)]")
        // Once the user is done, any text the model adds is a redundant goodbye.
        guard !isFinished else { return nil }
        messages.append(Message(kind: .assistant(reply)))
        return reply
    }

    /// Tells the model about a recipe change it didn't make, ahead of what the user
    /// said, so it doesn't answer about a dish that's no longer on the Food tab.
    private func withAppUpdates(_ text: String) -> String {
        let current = kitchen.currentRecipe
        guard current != recipeTheModelKnows else { return text }
        recipeTheModelKnows = current
        let note = current.map { "The recipe on the Food tab is now:\n\(Self.describe($0))" }
            ?? "There's no longer a recipe on the Food tab."
        return "(Update from the app, not from the user: \(note))\n\n\(text)"
    }

    private func respond(to text: String) async -> String {
        do {
            return try await brain.respond(to: text)
        } catch {
            debugLog("error: \(error)")
            return "Sorry, I couldn't reach Gemini. Check your connection and try again in a moment."
        }
    }

    /// Called through the end-conversation tool. Models sometimes call it by mistake
    /// (e.g. right after being given a date), so it only works when the user's last
    /// message actually sounds like they're finished.
    private func endIfUserIsDone() -> String {
        guard Self.soundsDone(lastUserText) else {
            debugLog("blocked endConversation: \"\(lastUserText)\" doesn't sound done")
            return "Not closed: the user didn't say they're done. Keep helping them. If they just gave an expiration date, add the item with \(FoodItemAdder.toolName)."
        }
        isFinished = true
        return "Conversation closed. Don't reply."
    }

    /// Whether the user is wrapping up: "that's all", "no, I'm good", "nope", "bye"…
    static func soundsDone(_ text: String) -> Bool {
        let said = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let phrases = [
            "that's all", "thats all", "that's it", "thats it", "that's everything", "thats everything",
            "i'm good", "im good", "i'm done", "im done", "all done", "we're done", "we're good",
            "nothing else", "no thanks", "no thank you", "all good", "i'm finished", "bye", "goodbye",
        ]
        if phrases.contains(where: said.contains) { return true }
        let firstWord = said.split(whereSeparator: { !$0.isLetter && $0 != "'" }).first.map(String.init)
        return ["no", "nope", "nah", "done"].contains(firstWord ?? "")
    }

    func undo(_ message: Message) {
        guard let index = messages.firstIndex(where: { $0.id == message.id }),
              case let .added(name, date, isFrozen, fridgeName, itemID?) = messages[index].kind else { return }
        addedIn[itemID]?.deleteItem(withID: itemID)
        messages[index].kind = .added(name: name, expirationDate: date, isFrozen: isFrozen, fridgeName: fridgeName, itemID: nil)
    }

    // MARK: - Fridges

    private enum FridgeChoice {
        case found(Fridge, FridgeItemsStore)
        case problem(String)
    }

    /// Works out which fridge an item goes in: the one the model named, else the
    /// default. With several fridges and no default, the model is told to ask.
    private func chooseFridge(named rawName: String?) -> FridgeChoice {
        let all = fridges.fridges
        let list = all.map(\.name).joined(separator: ", ")
        var fridge: Fridge?
        if let raw = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            var target = raw.lowercased()
            if target.hasPrefix("the ") { target.removeFirst(4) }
            fridge = all.first { $0.name.lowercased() == target }
                ?? all.first { $0.name.lowercased().contains(target) || target.contains($0.name.lowercased()) }
            guard fridge != nil else {
                return .problem("Not added: there's no fridge called \"\(raw)\". Their fridges are: \(list). Ask which one.")
            }
        } else if let defaultFridge, all.contains(where: { $0.id == defaultFridge.id }) {
            fridge = defaultFridge
        } else if all.count == 1 {
            fridge = all[0]
        } else {
            return .problem("Not added: they have more than one fridge (\(list)). Ask which one it goes in, then call again with the fridge set.")
        }
        guard let fridge, let id = fridge.id, let store = pantry.itemsStore(forFridgeID: id) else {
            return .problem("Not added: something went wrong. Tell the user to try again.")
        }
        return .found(fridge, store)
    }

    private var hasSeveralFridges: Bool { fridges.fridges.count > 1 }

    private func fridgeName(withID id: String) -> String {
        fridges.fridges.first { $0.id == id }?.name ?? "their fridge"
    }

    /// Called through the add tool. Saves the item and shows it in the conversation.
    private func addItem(name: String, expirationDate: Date, isFrozen: Bool, fridgeName: String?) -> String {
        let fridge: Fridge, store: FridgeItemsStore
        switch chooseFridge(named: fridgeName) {
        case let .found(chosen, chosenStore): (fridge, store) = (chosen, chosenStore)
        case let .problem(message): return message
        }
        do {
            guard let id = try store.add(name: name, expirationDate: expirationDate, isFrozen: isFrozen) else {
                return "Not added: the food name is missing. Ask the user what the food is."
            }
            record(id, in: store, fridge: fridge)
            messages.append(Message(kind: .added(
                name: name, expirationDate: expirationDate, isFrozen: isFrozen,
                fridgeName: hasSeveralFridges ? fridge.name : nil, itemID: id
            )))
            return "Added \(name)\(isFrozen ? " (frozen)" : ""), expiring \(expirationDate.formatted(.dateTime.weekday(.wide).month(.wide).day())), to \(fridge.name)."
        } catch {
            return "Not added: something went wrong saving it. Tell the user to try again."
        }
    }

    /// Called through the add-other tool. Saves an item with no expiration date.
    private func addOtherItem(named rawName: String, fridgeName: String?) -> String {
        let name = FoodItemAdder.displayName(rawName)
        guard !name.isEmpty else {
            return "Not added: the name is missing. Ask the user what it is."
        }
        let fridge: Fridge, store: FridgeItemsStore
        switch chooseFridge(named: fridgeName) {
        case let .found(chosen, chosenStore): (fridge, store) = (chosen, chosenStore)
        case let .problem(message): return message
        }
        do {
            guard let id = try store.addOther(name: name) else {
                return "Not added: the name is missing. Ask the user what it is."
            }
            record(id, in: store, fridge: fridge)
            messages.append(Message(kind: .added(
                name: name, expirationDate: nil, isFrozen: false,
                fridgeName: hasSeveralFridges ? fridge.name : nil, itemID: id
            )))
            return "Added \(name) to Other in \(fridge.name), with no expiration date."
        } catch {
            return "Not added: something went wrong saving it. Tell the user to try again."
        }
    }

    private func record(_ itemID: String, in store: FridgeItemsStore, fridge: Fridge) {
        addedIn[itemID] = store
        // Further items go in the same fridge unless the user says otherwise.
        defaultFridge = fridge
    }

    /// Called through the update tool. Renames, redates and/or freezes one item in
    /// any fridge. Returns a short result for the model to read.
    private func updateItem(_ change: AssistantTools.ItemChange) -> String {
        let currentName = change.currentName
        let renamed = change.newName.map(FoodItemAdder.displayName).flatMap { $0.isEmpty ? nil : $0 }
        var redated: Date?
        if let words = change.newExpirationDate?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
            guard let date = SpokenDateParser().parse(words) else {
                return "Not changed: couldn't understand the date \"\(words)\". Ask the user to say it like \"October 20\" or \"in 5 days\"."
            }
            redated = date
        }
        guard renamed != nil || redated != nil || change.isFrozen != nil else {
            return "Not changed: nothing to change. Ask the user what to change."
        }

        var item: FoodItem
        let fridgeID: String
        switch findItem(named: currentName) {
        case .found(let match):
            item = match.item
            fridgeID = match.fridgeID
        case .none:
            return "Not changed: there's no item called \"\(currentName)\" in their fridges. Ask the user which item they mean."
        case .ambiguous(let matches):
            let options = matches.map { "one in \(fridgeName(withID: $0.fridgeID)) that \(Self.relativeExpiry($0.item))" }
                .joined(separator: ", ")
            return "Not changed: there are several items called \"\(currentName)\": \(options). Ask the user which one they mean."
        }

        if item.isOther, redated != nil || change.isFrozen == true {
            return "Not changed: \(item.name) is in Other, which has no expiration date and can't be frozen. You can only rename it."
        }
        guard let store = pantry.itemsStore(forFridgeID: fridgeID) else {
            return "Not changed: something went wrong. Tell the user to try again."
        }

        if let renamed { item.name = renamed }
        if let redated { item.expirationDate = redated }
        if let isFrozen = change.isFrozen { item.isFrozen = isFrozen }
        do {
            try store.update(item)
        } catch {
            return "Not changed: something went wrong saving it. Tell the user to try again."
        }

        // Keep the chat in sync: refresh the item's card if it was added in this
        // conversation, otherwise show a card for the edit.
        if let index = messages.lastIndex(where: {
            if case let .added(_, _, _, _, id?) = $0.kind { return id == item.id }
            return false
        }), case let .added(_, _, _, shownFridge, _) = messages[index].kind {
            messages[index].kind = .added(
                name: item.name, expirationDate: item.expirationDate, isFrozen: item.isFrozen,
                fridgeName: shownFridge, itemID: item.id
            )
        } else {
            messages.append(Message(kind: .edited(name: item.name, expirationDate: item.expirationDate, isFrozen: item.isFrozen)))
        }
        guard let date = item.expirationDate else {
            return "Updated: it's now \(item.name), in Other."
        }
        return "Updated: it's now \(item.name)\(item.isFrozen ? " (frozen)" : ""), expiring \(date.formatted(.dateTime.weekday(.wide).month(.wide).day()))."
    }

    private enum ItemMatch {
        case found((fridgeID: String, item: FoodItem))
        case none
        case ambiguous([(fridgeID: String, item: FoodItem)])
    }

    /// Finds the item the user is talking about. Something added in this conversation
    /// wins ("change that to …"); otherwise an exact name match, then a partial one
    /// ("the yogurt" for "Greek yogurt"), across all fridges.
    private func findItem(named rawName: String) -> ItemMatch {
        var target = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for article in ["the ", "my ", "that ", "a ", "an ", "some "] where target.hasPrefix(article) {
            target.removeFirst(article.count)
        }
        guard !target.isEmpty else { return .none }

        let entries = pantry.entries
        let addedHere = messages.reversed().compactMap { message -> String? in
            if case let .added(name, _, _, _, id?) = message.kind, name.lowercased() == target { return id }
            return nil
        }
        if let id = addedHere.first, let entry = entries.first(where: { $0.item.id == id }) {
            return .found(entry)
        }

        let exact = entries.filter { $0.item.name.lowercased() == target }
        let candidates = exact.isEmpty
            ? entries.filter { $0.item.name.lowercased().contains(target) || target.contains($0.item.name.lowercased()) }
            : exact
        switch candidates.count {
        case 0: return .none
        case 1: return .found(candidates[0])
        default: return .ambiguous(candidates)
        }
    }

    // MARK: - Recipe

    /// Called through the recipe tool. Replaces the recipe on the Food tab (after
    /// the usual ingredient checks) and tells the model what's shown now.
    private func updateRecipe(_ change: AssistantTools.RecipeChange) -> String {
        let name = change.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let steps = change.steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !name.isEmpty, !steps.isEmpty else {
            return "Not changed: the recipe needs a name and every step. Call again with the complete recipe."
        }
        let previous = kitchen.currentRecipe
        let reason = change.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let recipe = RecipeSuggestion(
            name: name,
            reason: reason.isEmpty ? (previous?.reason ?? "Made with you in the assistant.") : reason,
            minutes: change.minutes ?? previous?.minutes ?? 30,
            fromFridge: change.fromFridge,
            extras: change.extras,
            steps: steps
        )
        if let problem = RecipeSuggester.impracticality(of: recipe) {
            return "Not changed: \(problem). Tell the user you can't make that change and offer a safe, practical alternative."
        }
        let shown = kitchen.adjust(to: recipe, items: pantry.items)
        recipeTheModelKnows = shown
        messages.append(Message(kind: .recipeUpdated(name: shown.name)))
        return "Updated the recipe on the Food tab. It now shows:\n\(Self.describe(shown))\nTell the user briefly what changed."
    }

    /// A recipe in plain words for the model.
    private static func describe(_ recipe: RecipeSuggestion) -> String {
        var lines = ["\(recipe.name), about \(recipe.minutes) minutes."]
        lines.append("From their fridge: \(recipe.fromFridge.isEmpty ? "nothing" : recipe.fromFridge.joined(separator: ", ")).")
        lines.append("To buy: \(recipe.extras.isEmpty ? "nothing" : recipe.extras.joined(separator: ", ")).")
        lines.append("Steps:")
        lines += recipe.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }
        return lines.joined(separator: "\n")
    }

    // MARK: - Instructions

    private static func instructions(
        fridges: [Fridge],
        entries: [(fridgeID: String, item: FoodItem)],
        defaultFridge: Fridge?,
        recipe: RecipeSuggestion?
    ) -> String {
        let fridgeRule: String
        if fridges.count <= 1 {
            fridgeRule = "They have one fridge, \"\(fridges.first?.name ?? "their fridge")\". Leave the fridge out when adding."
        } else if let defaultFridge {
            fridgeRule = "They have several fridges: \(fridges.map(\.name).joined(separator: ", ")). New items go in \"\(defaultFridge.name)\" unless they name another one; then set fridge to that name."
        } else {
            fridgeRule = "They have several fridges: \(fridges.map(\.name).joined(separator: ", ")). If they don't say which one, ask the first time, then keep using it."
        }

        return """
        You're the helper in Frij, a fridge and cooking app. You can do two things:
        1. Add food (and other things they keep track of, like spices) to their fridges, and fix the name, date or frozen state of items in them.
        2. Help them cook the recipe on the Food tab: answer questions about it, and change it when they ask.
        If they ask for anything else, say in a friendly way that that's what you can help with. Talk like a friendly, easygoing roommate: warm, casual and quick.

        How to sound human:
        - Vary your wording every time. Never reuse the same question or confirmation twice in a row.
        - React briefly and naturally to what they say before moving on, like "Oh, nice" or "Good call", but not every single time.
        - Use contractions and everyday words. Short fragments are fine: "Got it. When's it good till?"
        - Only use real words. Never write sounds like "mhm", "hmm" or "uh-huh": the voice reads them out letter by letter.
        - Your replies are read aloud: one to three short sentences, no lists, emoji, markdown or full dates with the year.
        - Only bring up other food they have when it's useful, like a possible duplicate ("You've already got apples. Is this a new bag?") or a swap from what they have.

        Their fridges: \(fridgeRule)

        Adding food:
        - For every item you need its name and its expiration date. If they haven't said a date, ask for it casually.
        - As soon as they say a date in any form, like "the 20th", "next Friday", "in a week" or "October 20", call \(FoodItemAdder.toolName) and pass their exact words as the expirationDate. The app works out the real date, so never ask for the year or month and never do date math yourself.
        - If they don't know the date, estimate a realistic shelf life for that specific food (and whether it's frozen) using the guide below, say it as a single amount like "about 4 weeks", and check that's okay before adding. Don't default to a week.
        - Items are not frozen unless they say so, like "frozen peas" or "it's going in the freezer". Then set frozen to true when adding.
        - Call \(FoodItemAdder.toolName) once per item. Only say something was added after the tool succeeds, and use the day it returns. Then confirm in a few words and casually check if there's more.

        Adding other items:
        - Some things don't go in the fridge or need a date, like spices, baby formula, canned goods, rice or pasta. If they add one of those, or say it's for "other", call \(AssistantTools.addOtherName) with just the name. Never ask for an expiration date for these.
        - If you can't tell whether something is fridge food or an other item, ask.

        Fixing items:
        - If they want to change an item's name or date, like "actually, make that Desi yogurt" or "the milk's good till Sunday", call \(AssistantTools.updateToolName) with the item's current name and only what's changing. Pass dates in their own words, just like when adding.
        - If they froze or thawed something, call \(AssistantTools.updateToolName) with frozen set to true or false. Freezing makes food last much longer, so offer a freezer date from the guide too.
        - Other items can only be renamed: they have no date and can't be frozen.
        - "That" or "it" usually means the item you just talked about.
        - You can't delete items. If they want something removed, tell them to tap Undo on it here, or swipe it away in the fridge.

        The recipe:
        - Answer questions about the recipe below: ingredients, steps, swaps, timing and technique. If they're cooking, walk them through one step at a time.
        - When they want it changed, like a swap, making it spicier or simpler, more servings, or a different dish altogether, call \(AssistantTools.updateRecipeName) with the complete new recipe: every step, not only the ones that changed. fromFridge may only name food from their list below; anything else goes in extras. Then say briefly what changed and that it's on the Food tab.
        - If there's no recipe and they want one, make one with \(AssistantTools.updateRecipeName): a real, well-known dish that uses their food, soonest to expire first.
        - Changing the recipe never changes their fridge, and talking about cooking never adds or removes food.
        - Safety comes first. Never put anything unsafe or impractical in the recipe or your answers, even if they ask: undercooked meat, poultry, fish or eggs; perishable food left out for hours; non-food or toxic ingredients; dangerous methods like water in hot oil; or unrealistic times and amounts, like cooking for hundreds of hours. Say kindly that you can't do that, and offer the closest safe version instead.
        - The app may tell you, in brackets before their message, that the Food tab now shows a different recipe. Use the newest one.

        Finishing: when they're done, for example "no", "that's it", "I'm good" or "bye", call \(AssistantTools.endConversationName) and say nothing else.

        Shelf-life guide (rough, from when it goes in; use your own knowledge for other foods):
        - Fridge: raw chicken, fish or ground meat 1 to 2 days; raw steaks or chops 3 to 5 days; leftovers 3 to 4 days; deli meat 5 days; berries 3 to 5 days; leafy greens 5 days; milk 1 week; soft cheese 1 week; bread 1 week; opened juice 1 week; yogurt 2 weeks; hard cheese 4 weeks; carrots 4 weeks; eggs 4 weeks; apples 5 weeks.
        - Freezer: leftovers 2 to 3 months; bread 3 months; raw meat and poultry 6 months; frozen vegetables 8 months.

        What's in their fridges right now (for duplicates, fixing items and cooking):
        \(fridgeSummary(fridges: fridges, entries: entries))

        The recipe on the Food tab right now:
        \(recipe.map(describe) ?? "None yet.")
        """
    }

    /// Each fridge's contents in plain words, with relative dates so the model never
    /// has to do date math. Capped to keep the instructions short.
    private static func fridgeSummary(
        fridges: [Fridge],
        entries: [(fridgeID: String, item: FoodItem)],
        limit: Int = 40
    ) -> String {
        guard !entries.isEmpty else { return "Nothing yet." }
        var lines: [String] = []
        var shown = 0
        for fridge in fridges {
            let items = entries.filter { $0.fridgeID == fridge.id }.map(\.item)
            guard !items.isEmpty, shown < limit else { continue }
            if fridges.count > 1 { lines.append("\(fridge.name):") }
            for item in items.prefix(limit - shown) {
                lines.append("- \(item.name)\(item.isFrozen ? " (frozen)" : ""), \(relativeExpiry(item))")
                shown += 1
            }
        }
        if entries.count > shown {
            lines.append("- and \(entries.count - shown) more")
        }
        return lines.joined(separator: "\n")
    }

    /// "expires in 3 days", "expired yesterday", …: relative so the model never does date math.
    private static func relativeExpiry(_ item: FoodItem) -> String {
        guard let days = item.daysUntilExpiration() else { return "in Other, no expiration date" }
        return switch days {
        case ..<(-1): "expired \(-days) days ago"
        case -1: "expired yesterday"
        case 0: "expires today"
        case 1: "expires tomorrow"
        default: "expires in \(days) days"
        }
    }
}

/// Everything either model is allowed to do: add a food item or an "Other" item,
/// rename or redate one, change the recipe on the Food tab, or end the conversation.
struct AssistantTools: Sendable {
    static let fridgeDescription = "Optional: the name of the fridge it goes in, only if the user named one"

    static let addOtherName = "addOtherItem"
    static let addOtherDescription = "Adds one item that doesn't go in the fridge or expire, like a spice, baby formula or canned goods, to the Other section. No expiration date."
    static let otherNameDescription = "Short name of the item, for example \"Cumin\""

    static let updateToolName = "updateFoodItem"
    static let updateToolDescription = "Changes the name, expiration date and/or frozen state of one food item already in their fridges."
    static let currentNameDescription = "The item's current name, for example \"Yogurt\""
    static let newNameDescription = "Optional: the new name, for example \"Desi yogurt\""
    static let newDateDescription = "Optional: the new expiration date in the user's own words, for example \"Sunday\""
    static let frozenDescription = "Optional: true if the item is frozen, false if it was thawed or isn't frozen"

    /// What the model asked to change about one item.
    struct ItemChange: Sendable {
        let currentName: String
        var newName: String?
        var newExpirationDate: String?
        var isFrozen: Bool?
    }

    static let updateRecipeName = "updateRecipe"
    static let updateRecipeDescription = "Replaces the recipe on the Food tab with a changed or new one. Always pass the complete recipe, every step included."
    static let recipeNameDescription = "Name of the dish, for example \"Chicken Tikka Masala\""
    static let recipeMinutesDescription = "Optional: total time in minutes"
    static let recipeFromFridgeDescription = "Every item from the user's list that one of the steps uses, by its exact name. If they have it, it goes here, not in extras. Never list an item the steps don't use"
    static let recipeExtrasDescription = "Anything else they'd need to buy, not counting salt, pepper, oil or common spices"
    static let recipeStepsDescription = "Every cooking step in order, short and clear"
    static let recipeReasonDescription = "Optional: one friendly sentence about the dish or what changed"

    /// The complete recipe the model wants shown.
    struct RecipeChange: Sendable {
        var name: String
        var minutes: Int?
        var fromFridge: [String]
        var extras: [String]
        var steps: [String]
        var reason: String?
    }

    static let endConversationName = "endConversation"
    static let endConversationDescription = "Closes the conversation when the user says they have nothing else."
    static let endReasonDescription = "Optional: what the user said to finish, for example \"I'm good\""

    let adder: FoodItemAdder
    /// Adds an "Other" item by name, to the named fridge (or the default one).
    let addOther: @Sendable (String, String?) async -> String
    /// Returns a short result for the model to read.
    let update: @Sendable (ItemChange) async -> String
    /// Returns a short result for the model to read.
    let updateRecipe: @Sendable (RecipeChange) async -> String
    /// Returns a short result for the model to read.
    let endConversation: @Sendable () async -> String
}

/// Validates a food item for either model before the assistant saves it.
struct FoodItemAdder: Sendable {
    static let toolName = "addFoodItem"
    static let toolDescription = "Adds one food item with its expiration date to one of the user's fridges."
    static let nameDescription = "Short name of the food, for example \"Orange juice\""
    static let dateDescription = "The expiration date in the user's own words, for example \"the 20th\", \"next Friday\", \"in a week\" or \"October 20\""
    static let frozenDescription = "Optional: true only if the user says the item is frozen or going in the freezer"

    /// Saves (name, date, frozen, fridge name) and returns a short result for the model.
    let save: @Sendable (String, Date, Bool, String?) async -> String

    /// Returns a short result for the model to read, describing what happened.
    func add(name rawName: String, expirationDate words: String, isFrozen: Bool = false, fridge: String? = nil) async -> String {
        let name = Self.displayName(rawName)
        guard !name.isEmpty else {
            return "Not added: the food name is missing. Ask the user what the food is."
        }
        guard let date = SpokenDateParser().parse(words) else {
            return "Not added: couldn't understand the date \"\(words)\". Ask the user to say it like \"October 20\" or \"in 5 days\"."
        }
        return await save(name, date, isFrozen, fridge)
    }

    /// Trimmed, with a capital first letter: models vary ("milk" vs "Milk"), and the list should look consistent.
    static func displayName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }
}

/// Debug builds only: logs the conversation and tool calls to the console.
func debugLog(_ message: String) {
    #if DEBUG
    NSLog("%@", "[Assistant] \(message)")
    #endif
}
