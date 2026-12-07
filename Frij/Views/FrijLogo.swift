import SwiftUI

/// Frij's logo: a white fridge shaped like an "F" on an orange rounded square.
/// Drawn in code so it's sharp at any size and the same everywhere (header,
/// sign-in screen, and the rendered app icon).
struct FrijLogo: View {
    var size: CGFloat = 44

    static let orange = Color(red: 1.0, green: 0.48, blue: 0.13)

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(red: 1.0, green: 0.60, blue: 0.22), Self.orange],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                FridgeF()
                    .fill(.white)
                    .padding(size * 0.1)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// An "F" drawn as a fridge seen from the front: the upright is the fridge's
/// side, the top arm is the top of the freezer, and the middle arm is the top of
/// the fridge section below it. A handle in each section makes it read as a fridge.
struct FridgeF: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        func r(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: rect.minX + x * w, y: rect.minY + y * h, width: width * w, height: height * h)
        }
        let corner = CGSize(width: 0.035 * w, height: 0.035 * h)
        let small = CGSize(width: 0.025 * w, height: 0.025 * h)

        var path = Path()
        // The fridge's side: the F's upright.
        path.addRoundedRect(in: r(0.26, 0.12, 0.095, 0.76), cornerSize: corner)
        // Top of the freezer: the F's top arm.
        path.addRoundedRect(in: r(0.26, 0.12, 0.5, 0.09), cornerSize: corner)
        // Top of the fridge section: the F's middle arm, shorter like an F.
        path.addRoundedRect(in: r(0.26, 0.41, 0.4, 0.085), cornerSize: corner)
        // Door handles: one in the freezer, a longer one in the fridge.
        path.addRoundedRect(in: r(0.42, 0.26, 0.035, 0.1), cornerSize: small)
        path.addRoundedRect(in: r(0.42, 0.56, 0.035, 0.17), cornerSize: small)
        return path
    }
}

#Preview {
    HStack(spacing: 20) {
        FrijLogo(size: 44)
        FrijLogo(size: 120)
    }
    .padding()
}
