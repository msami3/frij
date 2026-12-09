import SwiftUI
import FirebaseFirestore

/// The food in one fridge, grouped by how close it is to expiring.
struct FridgeDetailView: View {
    let fridge: Fridge

    @Environment(FridgeStore.self) private var store
    @Environment(AssistantHub.self) private var hub
    @State private var itemsStore: FridgeItemsStore
    @State private var isAddingItem = false
    @State private var itemToEdit: FoodItem?
    @State private var searchText = ""

    init(fridge: Fridge, itemsRef: CollectionReference) {
        self.fridge = fridge
        _itemsStore = State(initialValue: FridgeItemsStore(itemsRef: itemsRef))
    }

    /// Picks up renames made while this screen is open.
    private var title: String {
        store.fridges.first(where: { $0.id == fridge.id })?.name ?? fridge.name
    }

    var body: some View {
        content
            .navigationTitle(title)
            .searchable(text: $searchText, prompt: "Search \(title)")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Item", systemImage: "plus") { isAddingItem = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    // Opens the Assistant tab, adding to this fridge unless the user says otherwise.
                    Button("Add by Voice", systemImage: "mic") {
                        hub.start(.fridge(store.fridges.first(where: { $0.id == fridge.id }) ?? fridge))
                    }
                }
            }
            .sheet(isPresented: $isAddingItem) {
                FoodItemFormView(itemsStore: itemsStore, item: nil)
            }
            .sheet(item: $itemToEdit) { item in
                FoodItemFormView(itemsStore: itemsStore, item: item)
            }
            .saveErrorAlert($itemsStore.writeError)
            .task { itemsStore.startListening() }
            .onDisappear { itemsStore.stopListening() }
    }

    @ViewBuilder
    private var content: some View {
        if !itemsStore.hasLoaded {
            ProgressView()
        } else if itemsStore.items.isEmpty {
            ContentUnavailableView {
                Label("Nothing in here yet", systemImage: "carrot")
            } description: {
                Text("Add food and its expiration date to keep track of what to eat first.")
            } actions: {
                Button("Add Food") { isAddingItem = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            List {
                section("Expired", items: unfrozen.filter { $0.freshness() == .expired })
                section("Expiring Soon", items: unfrozen.filter { $0.freshness() == .expiringSoon })
                section("Fresh", items: unfrozen.filter { $0.freshness() == .fresh })
                // Frozen food keeps far longer, so it gets its own section instead of
                // being flagged as "expiring soon" next to fresh food.
                section("Frozen", items: visibleItems.filter(\.isFrozen))
                // Things kept track of that don't expire, like spices or baby formula.
                section("Other", items: visibleItems.filter(\.isOther))
            }
            .overlay {
                if visibleItems.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            // Items change through the Firestore listener, not a direct tap, so the
            // animation has to follow the data: rows then slide between sections
            // (freezing, editing a date, adding, deleting) instead of jumping.
            .animation(.smooth, value: itemsStore.items)
        }
    }

    /// The items matching the search, or all of them when it's empty. Matches
    /// anywhere in the name, ignoring case and accents ("yog" finds "Greek yogurt").
    private var visibleItems: [FoodItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return itemsStore.items }
        return itemsStore.items.filter {
            $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// Fridge food that isn't frozen: the items whose dates matter.
    private var unfrozen: [FoodItem] {
        visibleItems.filter { !$0.isFrozen && !$0.isOther }
    }

    @ViewBuilder
    private func section(_ title: String, items: [FoodItem]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    Button {
                        itemToEdit = item
                    } label: {
                        FoodItemRow(item: item) {
                            itemsStore.setFrozen(!item.isFrozen, for: item)
                        }
                    }
                    .tint(.primary)
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            itemsStore.delete(item)
                        }
                    }
                }
            }
        }
    }
}

private struct FoodItemRow: View {
    let item: FoodItem
    let toggleFrozen: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.body)
                if let expirationDate = item.expirationDate {
                    Text("Expires \(expirationDate.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            // "Other" items have no date and can't be frozen, so they're just a name.
            if let relativeLabel {
                Text(relativeLabel)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(badgeColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(badgeColor)
            }
            if !item.isOther {
                FreezeToggle(isFrozen: item.isFrozen, toggle: toggleFrozen)
            }
        }
    }

    private var relativeLabel: String? {
        guard let days = item.daysUntilExpiration() else { return nil }
        switch days {
        case ..<(-1): return "\(-days) days ago"
        case -1: return "Yesterday"
        case 0: return "Today"
        case 1: return "Tomorrow"
        default: return "\(days) days"
        }
    }

    private var badgeColor: Color {
        // Frozen food isn't urgent until its date has actually passed.
        if item.isFrozen {
            return item.freshness() == .expired ? .red : .cyan
        }
        return switch item.freshness() {
        case .expired: .red
        case .expiringSoon: .orange
        case .fresh: .green
        }
    }
}
