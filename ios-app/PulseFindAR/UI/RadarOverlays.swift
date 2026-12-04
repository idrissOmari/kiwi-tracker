import SpatialRadarCore
import SwiftUI

// MARK: - Calibration Walk Ring Overlay

/// Orbital Calibration Walk ring displayed while walked span `< 1.5 m` or spatial confidence `< 0.45`.
public struct CalibrationWalkRingView: View {
    private static let ringDiameter: CGFloat = 176
    private static let ringStrokeWidth: CGFloat = 10

    public let walkedMeters: Float
    public let requiredMeters: Float
    public let smoothedRSSI: Double?

    public init(walkedMeters: Float, requiredMeters: Float, smoothedRSSI: Double?) {
        self.walkedMeters = walkedMeters
        self.requiredMeters = requiredMeters
        self.smoothedRSSI = smoothedRSSI
    }

    private var progress: Double {
        guard requiredMeters > 0 else { return 0 }
        return min(max(Double(walkedMeters / requiredMeters), 0.0), 1.0)
    }

    private var signalCaption: String {
        guard let rssi = smoothedRSSI else {
            return "Recherche du signal Bluetooth du tracker..."
        }
        return String(format: "Signal capté (%.0f dBm) — avancez d'encore quelques pas", rssi)
    }

    public var body: some View {
        VStack(spacing: 18) {
            progressRing
            instructionLabels
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    private var progressRing: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.14), lineWidth: Self.ringStrokeWidth)
                .frame(width: Self.ringDiameter, height: Self.ringDiameter)

            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    PulseFindTheme.calibrationAmber,
                    style: StrokeStyle(lineWidth: Self.ringStrokeWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: Self.ringDiameter, height: Self.ringDiameter)
                .animation(.easeOut(duration: 0.25), value: progress)

            VStack(spacing: 4) {
                Image(systemName: "figure.walk.motion")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(PulseFindTheme.calibrationAmber)

                Text(String(format: "%.1f / %.1f m", walkedMeters, requiredMeters))
                    .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
    }

    private var instructionLabels: some View {
        VStack(spacing: 6) {
            Text("Marchez de quelques pas pour trianguler")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            Text(signalCaption)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.72))
                .multilineTextAlignment(.center)
        }
    }
}

// MARK: - Outdoor GPS Macro Compass Overlay

/// Outdoor long-range (`> 25 m`) compass guidance banner before automatic BLE handoff.
public struct GPSMacroCompassOverlay: View {
    public let distanceMeters: Double
    public let relativeAzimuthDegrees: Double
    public let onImportTap: () -> Void

    public init(
        distanceMeters: Double,
        relativeAzimuthDegrees: Double,
        onImportTap: @escaping () -> Void
    ) {
        self.distanceMeters = distanceMeters
        self.relativeAzimuthDegrees = relativeAzimuthDegrees
        self.onImportTap = onImportTap
    }

    private var formattedMacroDistance: String {
        if distanceMeters >= 1_000 {
            return String(format: "%.2f km", distanceMeters / 1_000.0)
        }
        return String(format: "%.0f m", distanceMeters)
    }

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "location.north.line.fill")
                .font(.system(size: 46, weight: .bold))
                .foregroundStyle(PulseFindTheme.ionCyan)
                .rotationEffect(.degrees(relativeAzimuthDegrees))
                .animation(.spring(response: 0.35, dampingFraction: 0.78), value: relativeAzimuthDegrees)

            Text(formattedMacroDistance)
                .font(.system(size: 48, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)

            Text("Approchez-vous de la zone GPS : bascule automatique vers la flèche 3D dès réception du Bluetooth (> -85 dBm).")
                .font(.subheadline)
                .foregroundStyle(Color.white.opacity(0.76))
                .multilineTextAlignment(.center)

            Button(action: onImportTap) {
                Label("Modifier la position Plans / Localiser", systemImage: "map")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.14), in: Capsule())
                    .foregroundStyle(.white)
            }
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

// MARK: - Precision AR Lock HUD Card

/// Bottom HUD card displayed when the 3D particle filter has converged onto the tracker.
public struct PrecisionTrackingCardView: View {
    public let distanceMeters: Float
    public let confidence: Float
    public let smoothedRSSI: Double?
    public let isCloseRangeEmerald: Bool
    public let onRingInFindMyTap: () -> Void

    public init(
        distanceMeters: Float,
        confidence: Float,
        smoothedRSSI: Double?,
        isCloseRangeEmerald: Bool,
        onRingInFindMyTap: @escaping () -> Void
    ) {
        self.distanceMeters = distanceMeters
        self.confidence = confidence
        self.smoothedRSSI = smoothedRSSI
        self.isCloseRangeEmerald = isCloseRangeEmerald
        self.onRingInFindMyTap = onRingInFindMyTap
    }

    private var guidanceMessage: String {
        isCloseRangeEmerald
            ? "Tracker tout proche — déclenchez la sonnerie finale"
            : "Suivez la flèche 3D tout en avançant"
    }

    public var body: some View {
        VStack(spacing: 16) {
            distanceReadout

            Text(guidanceMessage)
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            telemetryBadges

            if isCloseRangeEmerald {
                findMyRingButton
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(
            isCloseRangeEmerald
                ? AnyShapeStyle(PulseFindTheme.emeraldCardBackground)
                : AnyShapeStyle(.ultraThinMaterial),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(
                    Color.white.opacity(isCloseRangeEmerald ? 0.45 : 0.14),
                    lineWidth: 1.2
                )
        )
    }

    private var distanceReadout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(String(format: "%.1f", distanceMeters))
                .font(.system(size: 68, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
            Text("m")
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.8))
        }
    }

    private var telemetryBadges: some View {
        HStack(spacing: 14) {
            Label(
                String(format: "Confiance %.0f %%", confidence * 100),
                systemImage: "scope"
            )
            if let rssi = smoothedRSSI {
                Label(String(format: "%.0f dBm", rssi), systemImage: "dot.radiowaves.left.and.right")
            }
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(Color.white.opacity(0.78))
    }

    private var findMyRingButton: some View {
        Button(action: onRingInFindMyTap) {
            Label("Faire sonner dans Localiser (80 dB)", systemImage: "speaker.wave.3.fill")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .foregroundStyle(PulseFindTheme.emeraldButtonForeground)
        }
        .padding(.top, 4)
    }
}
