import Foundation
import FirebaseFirestore

/// A food item inside a fridge, or an "Other" item: something the user wants to
/// keep track of that doesn't need the fridge or an expiration date, like spices
/// or baby formula.
/// Stored at `users/{uid}/fridges/{fridgeID}/items/{itemID}`.
struct FoodItem: Identifiable, Codable, Hashable {
    @DocumentID var id: String?
    var name: String
    /// Start of the day the item expires on. Nil for "Other" items, which don't expire.
    var expirationDate: Date?
    var addedAt: Date = .now
    /// Stored as optional because items saved before freezing existed have no
    /// `frozen` field; a non-optional property would make them fail to load.
    private var frozen: Bool?
    /// Nil for items saved before categories existed, which are all food.
    private var category: Category?

    enum Category: String, Codable {
        case food, other
    }

    /// Items are fresh (not frozen) unless the user says otherwise. "Other" items can't be frozen.
    var isFrozen: Bool {
        get { !isOther && (frozen ?? false) }
        set { frozen = newValue }
    }

    /// An "Other" item: no expiration date and no fresh/frozen state.
    var isOther: Bool {
        get { category == .other }
        set {
            category = newValue ? .other : .food
            if newValue {
                expirationDate = nil
                frozen = nil
            }
        }
    }

    init(name: String, expirationDate: Date, isFrozen: Bool = false) {
        self.name = name
        self.expirationDate = expirationDate
        frozen = isFrozen
        category = .food
    }

    /// An "Other" item, which has no expiration date.
    init(otherNamed name: String) {
        self.name = name
        category = .other
    }

    enum Freshness {
        case expired, expiringSoon, fresh
    }

    /// Number of calendar days until expiration. Negative once expired, 0 on the
    /// day itself, nil for items with no expiration date.
    func daysUntilExpiration(from now: Date = .now) -> Int? {
        guard let expirationDate else { return nil }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let expiry = calendar.startOfDay(for: expirationDate)
        return calendar.dateComponents([.day], from: today, to: expiry).day ?? 0
    }

    /// Items without an expiration date count as fresh: they never need using up.
    func freshness(from now: Date = .now) -> Freshness {
        guard let days = daysUntilExpiration(from: now) else { return .fresh }
        if days < 0 { return .expired }
        if days <= 3 { return .expiringSoon }
        return .fresh
    }

    /// Soonest expiration first; items with no date go last, alphabetically.
    static func expiringFirst(_ a: FoodItem, _ b: FoodItem) -> Bool {
        switch (a.expirationDate, b.expirationDate) {
        case let (x?, y?) where x != y: x < y
        case (_?, nil): true
        case (nil, _?): false
        default: a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}
