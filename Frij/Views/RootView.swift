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
        .onDisappear {
            store.stopListening()
            pantry.stopListening()
        }
    }
}
