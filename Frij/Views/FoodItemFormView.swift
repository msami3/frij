import SwiftUI

/// Adds a new item, or edits an existing one when `item` is non-nil. Items are
/// food (with an expiration date and a freezer toggle) or "Other": things like
/// spices or baby formula that only need a name.
struct FoodItemFormView: View {
    let itemsStore: FridgeItemsStore
    let item: FoodItem?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var expirationDate: Date
    @State private var isFrozen: Bool
    @State private var isOther: Bool
    @State private var errorMessage: String?
    @FocusState private var isNameFocused: Bool

    init(itemsStore: FridgeItemsStore, item: FoodItem?) {
        self.itemsStore = itemsStore
        self.item = item
        _name = State(initialValue: item?.name ?? "")
        _expirationDate = State(initialValue: item?.expirationDate ?? Self.date(addingDays: 7))
        _isFrozen = State(initialValue: item?.isFrozen ?? false)
        _isOther = State(initialValue: item?.isOther ?? false)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $isOther.animation()) {
                        Text("Food").tag(false)
                        Text("Other").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    HStack {
                        TextField(isOther ? "Name, e.g. Cumin" : "Food name, e.g. Milk", text: $name)
                            .focused($isNameFocused)
                            .submitLabel(.done)
                        if !isOther {
                            FreezeToggle(isFrozen: isFrozen) { isFrozen.toggle() }
                        }
                    }
                } footer: {
                    if isOther {
                        Text("For things you want to keep track of that don't need the fridge or an expiration date, like spices or baby formula.")
                    }
                }

                if !isOther {
                    Section {
                        DatePicker("Expires", selection: $expirationDate, displayedComponents: .date)
                        // Frozen food keeps for months, so offer freezer-length shortcuts.
                        HStack {
                            if isFrozen {
                                quickPick("1 month", months: 1)
                                quickPick("3 months", months: 3)
                                quickPick("6 months", months: 6)
                            } else {
                                quickPick("3 days", days: 3)
                                quickPick("1 week", days: 7)
                                quickPick("2 weeks", days: 14)
                                quickPick("1 month", months: 1)
                            }
                        }
                    } header: {
                        Text("Expiration date")
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle(item == nil ? "Add Item" : "Edit Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(trimmedName.isEmpty)
                }
            }
            .onAppear {
                if item == nil { isNameFocused = true }
            }
        }
    }

    private func quickPick(_ title: String, days: Int = 0, months: Int = 0) -> some View {
        Button(title) {
            expirationDate = Self.date(addingDays: days, months: months)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(maxWidth: .infinity)
    }

    private func save() {
        do {
            if var item {
                item.name = trimmedName
                item.isOther = isOther
                if !isOther {
                    item.expirationDate = expirationDate
                    item.isFrozen = isFrozen
                }
                try itemsStore.update(item)
            } else if isOther {
                try itemsStore.addOther(name: trimmedName)
            } else {
                try itemsStore.add(name: trimmedName, expirationDate: expirationDate, isFrozen: isFrozen)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func date(addingDays days: Int, months: Int = 0) -> Date {
        let today = Calendar.current.startOfDay(for: .now)
        return Calendar.current.date(byAdding: DateComponents(month: months, day: days), to: today) ?? today
    }
}
