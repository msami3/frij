import SwiftUI

/// The Food tab: suggests a dish to cook from what's in the user's fridges.
struct FoodView: View {
    @Environment(AllItemsStore.self) private var pantry
    /// Shared with the assistant, which can change the recipe shown here.
    @Environment(RecipeSuggester.self) private var suggester
    @Environment(AssistantHub.self) private var hub

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Food")
        }
    }

    @ViewBuilder
    private var content: some View {
        if !pantry.hasLoaded {
            ProgressView()
        } else if pantry.items.isEmpty {
            ContentUnavailableView(
                "Nothing to cook with yet",
                systemImage: "fork.knife",
                description: Text("Add food to your fridge and Frij will suggest dishes that use it up.")
            )
        } else {
            ScrollView {
                VStack(spacing: 20) {
                    suggestion
                    Label("Suggested by Google Gemini", systemImage: "cloud")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                // Stay full width in every state. When the narrower "Thinking…"
                // view shrank the content, the large "Food" title got clipped.
                .frame(maxWidth: .infinity)
                .padding()
                .animation(.smooth, value: suggester.state)
            }
        }
    }

    @ViewBuilder
    private var suggestion: some View {
        switch suggester.state {
        case .idle:
            VStack(spacing: 16) {
                Image(systemName: "fork.knife.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)
                Text("Not sure what to make?")
                    .font(.title2.bold())
                Text("Frij looks at what's in your fridges and suggests a dish, starting with food that's about to expire.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                suggestButton("What should I cook?", prominent: true)
            }
            .padding(.top, 40)
        case .thinking:
            VStack(spacing: 12) {
                ProgressView()
                Text("Thinking of something tasty…")
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 80)
        case .suggestion(let recipe):
            RecipeCard(recipe: recipe, items: pantry.items, wasAdjustedInChat: suggester.wasAdjustedInChat)
            Button {
                hub.start(.recipe)
            } label: {
                Label("Get help", systemImage: "bubble.left.and.bubble.right.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            suggestButton("Another idea", prominent: false)
        case .failed(let message):
            VStack(spacing: 12) {
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                suggestButton("Try again", prominent: true)
            }
            .padding(.top, 80)
        }
    }

    private func suggestButton(_ title: String, prominent: Bool) -> some View {
        Button {
            Task { await suggester.suggest(from: pantry.items) }
        } label: {
            Label(title, systemImage: "sparkles")
                .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .modify { button in
            if prominent {
                button.buttonStyle(.borderedProminent)
            } else {
                button.buttonStyle(.bordered)
            }
        }
    }
}

private struct RecipeCard: View {
    let recipe: RecipeSuggestion
    /// The user's food, so fridge ingredients can show how soon they expire.
    let items: [FoodItem]
    let wasAdjustedInChat: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(recipe.name)
                    .font(.title.bold())
                Text(recipe.reason)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Label("\(recipe.minutes) min", systemImage: "clock")
                    if wasAdjustedInChat {
                        Label("Updated in chat", systemImage: "bubble.left.fill")
                            .foregroundStyle(.tint)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }

            if !recipe.fromFridge.isEmpty {
                section("From your fridge") {
                    ForEach(recipe.fromFridge, id: \.self) { name in
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            // Show the item's own name ("Yogurt") rather than the model's wording.
                            Text(matchingItem(named: name)?.name ?? FoodItemAdder.displayName(name))
                            if let item = matchingItem(named: name), item.isFrozen {
                                Image(systemName: "snowflake")
                                    .font(.caption)
                                    .foregroundStyle(.cyan)
                            }
                            Spacer()
                            if let item = matchingItem(named: name), let label = expiryLabel(for: item) {
                                Text(label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
            }

            if !recipe.extras.isEmpty {
                section("You'll also need") {
                    ForEach(recipe.extras, id: \.self) { extra in
                        Label(FoodItemAdder.displayName(extra), systemImage: "cart")
                    }
                }
            }

            section("Steps") {
                ForEach(Array(recipe.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(.tint))
                        Text(step)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content()
        }
    }

    /// The model names ingredients its own way ("spinach" for "Baby spinach"),
    /// so match loosely.
    private func matchingItem(named name: String) -> FoodItem? {
        let target = name.lowercased()
        return items.first { $0.name.lowercased() == target }
            ?? items.first { $0.name.lowercased().contains(target) || target.contains($0.name.lowercased()) }
    }

    /// Flags ingredients that need using up soon. Nothing for frozen or fresh food.
    private func expiryLabel(for item: FoodItem) -> String? {
        guard !item.isFrozen, let days = item.daysUntilExpiration() else { return nil }
        return switch days {
        case ..<0: "Past date"
        case 0: "Today"
        case 1: "Tomorrow"
        case 2...3: "\(days) days"
        default: nil
        }
    }
}

private extension View {
    /// Applies a modifier that changes the view's type (like two different button styles).
    func modify(@ViewBuilder _ transform: (Self) -> some View) -> some View {
        transform(self)
    }
}
