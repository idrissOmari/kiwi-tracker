import SwiftUI
import UIKit

/// Centralized color palette and reusable HUD components for PulseFindAR.
enum PulseFindTheme {
    // MARK: - Brand & Semantic Colors

    static let homeBackground = Color(red: 0.05, green: 0.07, blue: 0.10)
    static let ionCyan = Color(red: 0.22, green: 0.74, blue: 0.97)
    static let emerald = Color(red: 0.06, green: 0.73, blue: 0.51)
    static let calibrationAmber = Color(red: 0.96, green: 0.62, blue: 0.04)

    static let emeraldCardBackground = Color(red: 0.04, green: 0.44, blue: 0.32).opacity(0.88)
    static let emeraldButtonForeground = Color(red: 0.02, green: 0.37, blue: 0.27)

    static let emeraldProximityGradient = LinearGradient(
        colors: [
            Color(red: 0.02, green: 0.31, blue: 0.23).opacity(0.58),
            Color(red: 0.06, green: 0.73, blue: 0.51).opacity(0.32)
        ],
        startPoint: .bottom,
        endPoint: .top
    )

    // MARK: - RealityKit Material Colors

    static let ionCyanUIColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
    static let emeraldUIColor = UIColor(red: 0.06, green: 0.73, blue: 0.51, alpha: 1.0)
}

/// Circular translucent toolbar action button used across the active AR camera HUD.
struct HUDCircularIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    var isHighlighted: Bool = false
    var highlightColor: Color = .orange
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .frame(width: 40, height: 40)
                .background(
                    isHighlighted
                        ? AnyShapeStyle(highlightColor)
                        : AnyShapeStyle(.ultraThinMaterial),
                    in: Circle()
                )
                .foregroundStyle(.white)
        }
        .accessibilityLabel(accessibilityLabel)
    }
}
