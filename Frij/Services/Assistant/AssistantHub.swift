import Foundation

/// The app's tabs, so other screens can switch to the assistant.
enum AppTab: Hashable {
    case fridge, food, assistant
}

/// Connects the assistant to the rest of the app: owns the one conversation
/// (which lasts until the user ends it, even across tab switches) and starts
/// it from wherever the user asked for help.
@MainActor
@Observable
final class AssistantHub {
    /// What the user was looking at when they started talking, which sets the
    /// greeting and the fridge new items go into.
    enum Focus: Equatable {
        case general
        case fridge(Fridge)
        case recipe
    }

    var selectedTab: AppTab = .fridge
    private(set) var conversation: FoodAssistant?
    /// Text typed on the start screen, sent as the first message once the
    /// conversation screen is ready.
    private var pendingText: String?

    private let fridges: FridgeStore
    private let pantry: AllItemsStore
    private let kitchen: RecipeSuggester

    init(fridges: FridgeStore, pantry: AllItemsStore, kitchen: RecipeSuggester) {
        self.fridges = fridges
        self.pantry = pantry
        self.kitchen = kitchen
    }

    /// Starts a new conversation (replacing any current one) and shows it.
    func start(_ focus: Focus, text: String? = nil) {
        conversation = FoodAssistant(focus: focus, fridges: fridges, pantry: pantry, kitchen: kitchen)
        pendingText = text
        selectedTab = .assistant
    }

    func end() {
        conversation = nil
        pendingText = nil
    }

    func takePendingText() -> String? {
        defer { pendingText = nil }
        return pendingText
    }
}
