import SpatialRadarCore
import SwiftUI
import simd

// MARK: - 360° Compass Arrow Dial (Replaces the boxy 3D tag)

/// Sculpted compass arrow needle shape pointing straight up at 0° (`12h`).
private struct CompassNeedleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let midX = rect.midX

        var path = Path()
        // Sharp tip at top center
        path.move(to: CGPoint(x: midX, y: rect.minY))
        // Right wing
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + h * 0.72))
        // Inner right notch
        path.addLine(to: CGPoint(x: midX + w * 0.16, y: rect.minY + h * 0.58))
        // Right tail base
        path.addLine(to: CGPoint(x: midX + w * 0.16, y: rect.maxY))
        // Tail center chevron notch
        path.addLine(to: CGPoint(x: midX, y: rect.minY + h * 0.88))
        // Left tail base
        path.addLine(to: CGPoint(x: midX - w * 0.16, y: rect.maxY))
        // Inner left notch
        path.addLine(to: CGPoint(x: midX - w * 0.16, y: rect.minY + h * 0.58))
        // Left wing
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + h * 0.72))
        path.closeSubpath()
        return path
    }
}

/// Center-screen Apple Find My-style Compass Dial + Rotating Arrow oriented continuously toward the tracker.
public struct CompassArrowDialView: View {
    public let directionInCameraSpace: simd_float3
    public let isCloseRangeEmerald: Bool

    @State private var continuousAngleDegrees: Double = 0.0

    public init(directionInCameraSpace: simd_float3, isCloseRangeEmerald: Bool) {
        self.directionInCameraSpace = directionInCameraSpace
        self.isCloseRangeEmerald = isCloseRangeEmerald
    }

    /// Horizontal bearing in camera space: 0° = straight ahead (-Z), +90° = right (+X), -90° = left (-X), ±180° = behind (+Z).
    private var targetAzimuthDegrees: Double {
        let horizontalLen = hypot(Double(directionInCameraSpace.x), Double(directionInCameraSpace.z))
        guard horizontalLen > 0.001 else { return 0.0 }
        return atan2(Double(directionInCameraSpace.x), Double(-directionInCameraSpace.z)) * 180.0 / .pi
    }

    private var isAlignedAhead: Bool {
        abs(targetAzimuthDegrees) <= 20.0
    }

    private var turnInstruction: String {
        let angle = targetAzimuthDegrees
        if abs(angle) <= 20.0 {
            return "Droit devant vous"
        } else if angle > 20.0 && angle <= 135.0 {
            return "Tournez à droite"
        } else if angle < -20.0 && angle >= -135.0 {
            return "Tournez à gauche"
        } else {
            return "Derrière vous — demi-tour"
        }
    }

    private var needleColor: Color {
        if isCloseRangeEmerald {
            return .white
        }
        return isAlignedAhead ? PulseFindTheme.emerald : PulseFindTheme.ionCyan
    }

    public var body: some View {
        VStack(spacing: 14) {
            ZStack {
                // Translucent compass bezel
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 220, height: 220)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isAlignedAhead || isCloseRangeEmerald
                                    ? PulseFindTheme.emerald.opacity(0.85)
                                    : Color.white.opacity(0.22),
                                lineWidth: isAlignedAhead ? 3 : 1.5
                            )
                    )
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8)

                // 24 graduated compass degree ticks (every 15°)
                ForEach(0..<24, id: \.self) { tick in
                    let isCardinal = tick.isMultiple(of: 6)
                    Rectangle()
                        .fill(tick == 0 ? needleColor : Color.white.opacity(isCardinal ? 0.65 : 0.25))
                        .frame(width: isCardinal ? 2.5 : 1.5, height: isCardinal ? 14 : 8)
                        .offset(y: -94)
                        .rotationEffect(.degrees(Double(tick) * 15.0))
                }

                // Rotating sculpted compass arrow needle
                CompassNeedleShape()
                    .fill(
                        LinearGradient(
                            colors: [needleColor, needleColor.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        CompassNeedleShape()
                            .stroke(Color.white.opacity(0.85), lineWidth: 1.5)
                    )
                    .frame(width: 68, height: 112)
                    .shadow(color: needleColor.opacity(0.55), radius: 12)
                    .rotationEffect(.degrees(continuousAngleDegrees))
                    .animation(.spring(response: 0.26, dampingFraction: 0.82), value: continuousAngleDegrees)

                // Compass center pivot cap
                Circle()
                    .fill(Color.black.opacity(0.65))
                    .frame(width: 16, height: 16)
                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
            }

            Text(turnInstruction)
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.62), in: Capsule())
                .foregroundStyle(.white)
        }
        .onAppear {
            continuousAngleDegrees = targetAzimuthDegrees
        }
        .onChange(of: targetAzimuthDegrees) { _, newAngle in
            // Unwrap shortest angular delta in [-180, +180] so crossing 180° behind never spins 360° backwards
            let delta = fmod(newAngle - continuousAngleDegrees + 540.0, 360.0) - 180.0
            continuousAngleDegrees += delta
        }
    }
}

// MARK: - Close-Range (< 1.0 m) Distance-Only View (No Arrow)

/// Displayed strictly when `distanceMeters <= 1.0 m`: hides the directional arrow
/// and focuses purely on the live distance and whether it is shrinking or growing.
public struct CloseRangeDistanceOnlyView: View {
    public let distanceMeters: Float
    public let trend: ProximityDistanceTrend
    public let smoothedRSSI: Double?

    public init(
        distanceMeters: Float,
        trend: ProximityDistanceTrend,
        smoothedRSSI: Double?
    ) {
        self.distanceMeters = distanceMeters
        self.trend = trend
        self.smoothedRSSI = smoothedRSSI
    }

    private var proximityFillScale: CGFloat {
        // 1.0 m -> 0.55, 0.20 m -> 1.0
        let normalized = 1.0 - min(max((distanceMeters - 0.20) / 0.85, 0.0), 1.0)
        return CGFloat(0.55 + 0.45 * normalized)
    }

    private var trendPresentation: (title: String, icon: String, color: Color) {
        switch trend {
        case .decreasing:
            return ("La distance se réduit — vous brûlez !", "arrow.down.right.and.arrow.up.left.circle.fill", .green)
        case .increasing:
            return ("La distance augmente — reculez d'un demi-pas", "arrow.up.left.and.arrow.down.right.circle.fill", .orange)
        case .stable:
            return ("Moins d'1 mètre — cherchez juste autour de l'iPhone", "checkmark.circle.fill", PulseFindTheme.emerald)
        }
    }

    public var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.18), lineWidth: 2)
                    .frame(width: 236, height: 236)

                Circle()
                    .fill(trendPresentation.color.opacity(0.24))
                    .frame(width: 224 * proximityFillScale, height: 224 * proximityFillScale)
                    .overlay(
                        Circle()
                            .strokeBorder(trendPresentation.color, lineWidth: 3)
                    )
                    .animation(.spring(response: 0.28, dampingFraction: 0.78), value: proximityFillScale)

                VStack(spacing: 4) {
                    Text("PROXIMITÉ < 1 M")
                        .font(.caption2.weight(.heavy))
                        .tracking(1.2)
                        .foregroundStyle(Color.white.opacity(0.85))

                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(String(format: "%.2f", distanceMeters))
                            .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                        Text("m")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(Color.white.opacity(0.85))
                    }

                    if let rssi = smoothedRSSI {
                        Text(String(format: "%.0f dBm", rssi))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.75))
                    }
                }
            }

            Label(trendPresentation.title, systemImage: trendPresentation.icon)
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(Color.black.opacity(0.68), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(trendPresentation.color.opacity(0.75), lineWidth: 1.5)
                )
                .foregroundStyle(trendPresentation.color == .orange ? .orange : .white)
                .multilineTextAlignment(.center)
        }
    }
}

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
            return "En attente du signal Bluetooth émis en direct par le tracker..."
        }
        return String(format: "Signal direct capté (%.0f dBm) — marchez pour orienter la boussole", rssi)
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
            Text("Marchez de quelques pas pour calibrer la boussole")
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

            Text("Approchez-vous de la zone GPS : bascule automatique vers le signal direct Bluetooth dès réception (> -85 dBm).")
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

/// Bottom HUD card displaying live signal-fused distance, live RSSI trend, and Find My 80 dB ring button.
public struct PrecisionTrackingCardView: View {
    public let distanceMeters: Float
    public let confidence: Float
    public let smoothedRSSI: Double?
    public let rssiTrendDBm: Double
    public let isCloseRangeEmerald: Bool
    public let onRingInFindMyTap: () -> Void

    public init(
        distanceMeters: Float,
        confidence: Float,
        smoothedRSSI: Double?,
        rssiTrendDBm: Double = 0.0,
        isCloseRangeEmerald: Bool,
        onRingInFindMyTap: @escaping () -> Void
    ) {
        self.distanceMeters = distanceMeters
        self.confidence = confidence
        self.smoothedRSSI = smoothedRSSI
        self.rssiTrendDBm = rssiTrendDBm
        self.isCloseRangeEmerald = isCloseRangeEmerald
        self.onRingInFindMyTap = onRingInFindMyTap
    }

    private var liveSignalTrendLabel: (text: String, icon: String, color: Color) {
        if rssiTrendDBm > 1.2 {
            return ("Signal en hausse (vous approchez)", "arrow.up.right.circle.fill", .green)
        } else if rssiTrendDBm < -1.2 {
            return ("Signal en baisse", "arrow.down.right.circle.fill", .orange)
        } else {
            return ("Signal radio suivi en direct", "dot.radiowaves.left.and.right", Color.white.opacity(0.85))
        }
    }

    public var body: some View {
        VStack(spacing: 12) {
            distanceReadout

            Label(liveSignalTrendLabel.text, systemImage: liveSignalTrendLabel.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isCloseRangeEmerald ? .white : liveSignalTrendLabel.color)

            telemetryBadges

            if isCloseRangeEmerald {
                findMyRingButton
            }
        }
        .padding(22)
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
                .font(.system(size: 62, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
            Text("m")
                .font(.system(size: 26, weight: .semibold, design: .rounded))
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
                Label(String(format: "%.0f dBm", rssi), systemImage: "wave.3.right")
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
