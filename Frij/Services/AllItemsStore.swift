import Foundation

/// Live food items across every fridge the user has, for features that look at
/// everything at once (the fridge overview, recipe suggestions). Reuses one
/// `FridgeItemsStore` per fridge and follows fridges being added or deleted.
/// One instance is shared by both tabs through the environment.
@MainActor
@Observable
final class AllItemsStore {
    private var stores: [String: FridgeItemsStore] = [:]

    /// Every item in every fridge, soonest expiration first, "Other" items last.
    var items: [FoodItem] {
        stores.values.flatMap(\.items).sorted(by: FoodItem.expiringFirst)
    }

    /// The items in one fridge, soonest expiration first.
    func items(in fridge: Fridge) -> [FoodItem] {
        guard let id = fridge.id else { return [] }
        return stores[id]?.items ?? []
    }

    /// True once every fridge has reported its items at least once.
    var hasLoaded: Bool {
        stores.values.allSatisfy(\.hasLoaded)
    }

    /// Starts listening to new fridges and stops listening to deleted ones.
    func sync(with fridgeStore: FridgeStore) {
        let current = Set(fridgeStore.fridges.compactMap(\.id))
        for (id, store) in stores where !current.contains(id) {
            store.stopListening()
            stores[id] = nil
        }
        for fridge in fridgeStore.fridges {
            guard let id = fridge.id, stores[id] == nil,
                  let itemsRef = fridgeStore.itemsRef(for: fridge) else { continue }
            let store = FridgeItemsStore(itemsRef: itemsRef)
            store.startListening()
            stores[id] = store
        }
    }

    func stopListening() {
        stores.values.forEach { $0.stopListening() }
        stores = [:]
    }
}
