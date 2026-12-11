import SwiftUI
import GoogleSignIn

/// Routes between signing in, creating a first fridge, and the main fridge list.
struct RootView: View {
    @State private var auth = AuthService()

    var body: some View {
        Group {
            if !auth.hasResolvedSession {
                ProgressView()
            } else if let user = auth.user {
                SignedInView(userID: user.uid)
                    .id(user.uid)
            } else {
                SignInView()
            }
        }
        .environment(auth)
        .onOpenURL { url in
            GIDSignIn.sharedInstance.handle(url)
        }
    }
}

private struct SignedInView: View {
    @State private var store: FridgeStore
    /// Every item in every fridge, shared by the fridge overview, the Food tab and the assistant.
    @State private var pantry: AllItemsStore
    /// The Food tab's recipe, shared so the assistant can talk about it and change it.
    @State private var kitchen: RecipeSuggester
    /// The assistant's conversation and the selected tab.
    @State private var hub: AssistantHub
    /// Morning-before notifications for food about to expire, one per fridge per day.
    @State private var reminders = ExpiryReminderScheduler()
    @Environment(\.scenePhase) private var scenePhase

    init(userID: String) {
        let store = FridgeStore(userID: userID)
        let pantry = AllItemsStore()
        let kitchen = RecipeSuggester()
        _store = State(initialValue: store)
        _pantry = State(initialValue: pantry)
        _kitchen = State(initialValue: kitchen)
        _hub = State(initialValue: AssistantHub(fridges: store, pantry: pantry, kitchen: kitchen))
    }

    var body: some View {
        Group {
            if let error = store.lastError, !store.hasLoaded {
                ContentUnavailableView(
                    "Couldn't load your fridges",
                    systemImage: "wifi.exclamationmark",
                    description: Text(error.localizedDescription)
                )
            } else if !store.hasLoaded {
                ProgressView()
            } else if store.fridges.isEmpty {
                NavigationStack {
                    CreateFridgeView(isOnboarding: true)
                }
            } else {
                TabView(selection: $hub.selectedTab) {
                    FridgeListView()
                        .tabItem { Label("Fridge", systemImage: "refrigerator") }
                        .tag(AppTab.fridge)
                    FoodView()
                        .tabItem { Label("Food", systemImage: "fork.knife") }
                        .tag(AppTab.food)
                    AssistantView()
                        .tabItem { Label("Assistant", systemImage: "bubble.left.and.bubble.right") }
                        .tag(AppTab.assistant)
                }
            }
        }
        .environment(store)
        .environment(pantry)
        .environment(kitchen)
        .environment(hub)
        .saveErrorAlert($store.writeError)
        .task { store.startListening() }
        .onChange(of: store.fridges) { pantry.sync(with: store) }
        .onChange(of: reminderPlan) { scheduleReminders() }
        .onChange(of: scenePhase) { if scenePhase == .active { scheduleReminders() } }
        .onDisappear {
            store.stopListening()
            pantry.stopListening()
            // Signed out: don't remind them about someone else's fridge.
            reminders.clear()
        }
    }

    private var reminderPlan: [ExpiryReminder] {
        ExpiryReminders.plan(fridges: store.fridges, items: pantry.items(in:))
    }

    /// Only once every fridge's items have arrived: an empty plan from a
    /// half-loaded app would wipe the reminders that are already scheduled.
    private func scheduleReminders() {
        let everyFridgeLoaded = store.hasLoaded && pantry.hasLoaded
            && store.fridges.allSatisfy { $0.id.flatMap(pantry.itemsStore(forFridgeID:)) != nil }
        guard everyFridgeLoaded else { return }
        reminders.schedule(reminderPlan)
    }
}
