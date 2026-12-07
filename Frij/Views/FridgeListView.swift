import SwiftUI

struct FridgeListView: View {
    @Environment(FridgeStore.self) private var store
    @Environment(AllItemsStore.self) private var pantry
    @Environment(AuthService.self) private var auth

    @State private var path: [Fridge] = []
    @State private var isAddingFridge = false
    @State private var fridgeToRename: Fridge?
    @State private var renameText = ""
    @State private var fridgeToDelete: Fridge?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 16) {
                    UseSoonCard(items: pantry.items)

                    ForEach(Array(store.fridges.enumerated()), id: \.element.id) { index, fridge in
                        NavigationLink(value: fridge) {
                            FridgeCard(
                                fridge: fridge,
                                items: pantry.items(in: fridge),
                                color: FridgeCard.color(at: index)
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Rename", systemImage: "pencil") { startRename(fridge) }
                            Button("Delete", systemImage: "trash", role: .destructive) { fridgeToDelete = fridge }
                        }
                    }

                    Button {
                        isAddingFridge = true
                    } label: {
                        Label("Add a fridge", systemImage: "plus")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                            .background(
                                RoundedRectangle(cornerRadius: 24)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                                    .foregroundStyle(.secondary.opacity(0.5))
                            )
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding()
                .animation(.smooth, value: pantry.items)
            }
            .background(Color(.systemGroupedBackground))
            // No title: the cards speak for themselves.
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Fridge.self) { fridge in
                if let itemsRef = store.itemsRef(for: fridge) {
                    FridgeDetailView(fridge: fridge, itemsRef: itemsRef)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        if let email = auth.user?.email {
                            Text(email)
                        }
                        Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right") {
                            try? auth.signOut()
                        }
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Fridge", systemImage: "plus") { isAddingFridge = true }
                }
            }
            .sheet(isPresented: $isAddingFridge) {
                NavigationStack {
                    CreateFridgeView(isOnboarding: false)
                }
                .presentationDetents([.medium])
            }
            .alert("Rename Fridge", isPresented: isRenaming) {
                TextField("Fridge name", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    if let fridgeToRename { store.rename(fridgeToRename, to: renameText) }
                }
            }
            .confirmationDialog(
                "Delete \(fridgeToDelete?.name ?? "fridge")?",
                isPresented: isConfirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete Fridge and Its Food", role: .destructive) {
                    if let fridgeToDelete { delete(fridgeToDelete) }
                }
            } message: {
                Text("All food items in this fridge will be deleted too.")
            }
            .alert("Something went wrong", isPresented: isShowingError) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onAppear {
            // Most people have one fridge, so skip straight into it.
            if path.isEmpty, store.fridges.count == 1 {
                path = [store.fridges[0]]
            }
        }
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { fridgeToRename != nil }, set: { if !$0 { fridgeToRename = nil } })
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { fridgeToDelete != nil }, set: { if !$0 { fridgeToDelete = nil } })
    }

    private var isShowingError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func startRename(_ fridge: Fridge) {
        renameText = fridge.name
        fridgeToRename = fridge
    }

    private func delete(_ fridge: Fridge) {
        Task {
            do {
                try await store.delete(fridge)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// One fridge on the overview: a coloured icon, how much is in it, and tags for
/// anything that needs attention.
private struct FridgeCard: View {
    let fridge: Fridge
    let items: [FoodItem]
    let color: Color

    /// Fridges get colours by position so the overview has some variety without
    /// asking the user to pick one.
    static func color(at index: Int) -> Color {
        // The first fridge matches the app's orange; others get their own colours.
        let palette: [Color] = [FrijLogo.orange, .teal, .indigo, .pink, .mint, .purple]
        return palette[index % palette.count]
    }

    var body: some View {
        HStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 16)
                .fill(color.gradient)
                .frame(width: 60, height: 60)
                .overlay {
                    Image(systemName: "refrigerator.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                }

            VStack(alignment: .leading, spacing: 6) {
                Text(fridge.name)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                Text(countText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if !tags.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(tags, id: \.text) { tag in
                            Text(tag.text)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(tag.color.opacity(0.15), in: Capsule())
                                .foregroundStyle(tag.color)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
        .contentShape(RoundedRectangle(cornerRadius: 24))
    }

    private var countText: String {
        switch items.count {
        case 0: "Empty"
        case 1: "1 item"
        default: "\(items.count) items"
        }
    }

    private var tags: [(text: String, color: Color)] {
        guard !items.isEmpty else { return [] }
        let unfrozen = items.filter { !$0.isFrozen && !$0.isOther }
        let expired = unfrozen.filter { $0.freshness() == .expired }.count
        let soon = unfrozen.filter { $0.freshness() == .expiringSoon }.count
        let frozen = items.filter(\.isFrozen).count
        let other = items.filter(\.isOther).count

        var tags: [(text: String, color: Color)] = []
        if expired > 0 { tags.append(("\(expired) expired", .red)) }
        if soon > 0 { tags.append(("\(soon) use soon", .orange)) }
        if expired == 0, soon == 0, !unfrozen.isEmpty { tags.append(("All fresh", .green)) }
        if frozen > 0 { tags.append(("\(frozen) frozen", .cyan)) }
        if other > 0 { tags.append(("\(other) other", .gray)) }
        return tags
    }
}

/// The food across every fridge that needs eating first: anything expired or
/// expiring within 3 days. Frozen food is left out.
private struct UseSoonCard: View {
    let items: [FoodItem]

    private var urgent: [FoodItem] {
        // "Other" items have no date, so they always count as fresh and never show here.
        items.filter { !$0.isFrozen && $0.freshness() != .fresh }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(urgent.isEmpty ? "Nothing to use up" : "Use soon", systemImage: urgent.isEmpty ? "checkmark.seal.fill" : "clock.badge.exclamationmark.fill")
                .font(.headline)
                .foregroundStyle(urgent.isEmpty ? .green : .orange)

            if urgent.isEmpty {
                Text("Everything is fresh for at least the next 3 days.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(urgent) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.subheadline.weight(.semibold))
                                Text(when(item))
                                    .font(.caption)
                                    .foregroundStyle(item.freshness() == .expired ? .red : .orange)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
    }

    private func when(_ item: FoodItem) -> String {
        let days = item.daysUntilExpiration() ?? 0
        return switch days {
        case ..<(-1): "\(-days) days ago"
        case -1: "Yesterday"
        case 0: "Today"
        case 1: "Tomorrow"
        default: "In \(days) days"
        }
    }
}
