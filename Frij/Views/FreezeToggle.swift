import SwiftUI

/// A snowflake that toggles whether an item is frozen: grey when it isn't, cyan when it is.
struct FreezeToggle: View {
    let isFrozen: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: "snowflake")
                .font(.body.weight(.semibold))
                .foregroundStyle(isFrozen ? Color.cyan : Color.gray.opacity(0.5))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        // Borderless so a tap inside a tappable list row hits only the snowflake.
        .buttonStyle(.borderless)
        .sensoryFeedback(.selection, trigger: isFrozen)
        .accessibilityLabel("Frozen")
        .accessibilityValue(isFrozen ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}
