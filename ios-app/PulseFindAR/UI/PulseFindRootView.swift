import SpatialRadarCore
import SwiftUI

/// Main full-screen AR & hybrid radar screen.
public struct PulseFindRootView: View {
    @State private var viewModel = RadarSessionViewModel()
    @State private var isShowingEnrollment = false
    @State private var isShowingCoordinateSheet = false

    public init() {}

    public var body: some View {
        ZStack {
            // 1. Live ARKit camera + passive RealityKit 3D camera-anchored arrow
            RealityKitArrowView(
                session: viewModel.arPoseProvider.session,
                guidanceState: viewModel.guidanceState,
                isCloseRangeEmerald: viewModel.isCloseRangeFindMyReady
            )
            .ignoresSafeArea()

            // 2. Emerald proximity tint (< 1.2 m & confidence >= 0.65)
            if viewModel.isCloseRangeFindMyReady {
                LinearGradient(
                    colors: [
                        Color(red: 0.02, green: 0.31, blue: 0.23).opacity(0.58),
                        Color(red: 0.06, green: 0.73, blue: 0.51).opacity(0.32)
                    ],
                    startPoint: .bottom,
                    endPoint: .top
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 3. Optical HUD chrome
            VStack(spacing: 0) {
                topStatusBar
                    .padding(.horizontal, 18)
                    .padding(.top, 10)

                Spacer()

                bottomGuidancePanel
                    .padding(.horizontal, 18)
                    .padding(.bottom, 22)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            viewModel.startLiveTracking()
        }
        .onDisappear {
            viewModel.stopAllSensors()
        }
        .sheet(isPresented: $isShowingEnrollment) {
            ProximityEnrollmentSheet(viewModel: viewModel)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShowingCoordinateSheet) {
            CoordinateImportSheet(viewModel: viewModel)
                .presentationDetents([.medium])
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: 10) {
            Button {
                isShowingEnrollment = true
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(viewModel.latestSmoothedRSSI != nil ? Color.green : Color.orange)
                        .frame(width: 9, height: 9)
                    Text(viewModel.enrolledFingerprint.label)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption.weight(.bold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .foregroundStyle(.white)
            }

            Spacer()

            Button {
                isShowingCoordinateSheet = true
            } label: {
                Image(systemName: viewModel.targetCoordinate != nil ? "location.fill" : "location")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Importer des coordonnées GPS")

            Button {
                viewModel.toggleSyntheticWalkDemo()
            } label: {
                Image(systemName: viewModel.isSimulationRunning ? "stop.fill" : "waveform.path.ecg")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .background(
                        viewModel.isSimulationRunning
                            ? AnyShapeStyle(Color.orange)
                            : AnyShapeStyle(.ultraThinMaterial),
                        in: Circle()
                    )
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Simuler une marche indoor")

            Button {
                viewModel.resetRadarSession()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Réinitialiser la triangulation")
        }
    }

    @ViewBuilder
    private var bottomGuidancePanel: some View {
        switch viewModel.trackingMode {
        case let .gpsMacroGuidance(distanceMeters, _, relativeAzimuthDegrees) where viewModel.targetCoordinate != nil:
            GPSMacroCompassOverlay(
                distanceMeters: distanceMeters,
                relativeAzimuthDegrees: relativeAzimuthDegrees,
                onImportTap: { isShowingCoordinateSheet = true }
            )

        case let .bleCalibrationWalk(walkedMeters, requiredMeters, _):
            CalibrationWalkRingView(
                walkedMeters: walkedMeters,
                requiredMeters: requiredMeters,
                smoothedRSSI: viewModel.latestSmoothedRSSI
            )

        case let .arPrecisionLock(guidance):
            if case let .tracking(_, _, distanceMeters, confidence) = guidance {
                precisionTrackingCard(distanceMeters: distanceMeters, confidence: confidence)
            } else {
                CalibrationWalkRingView(
                    walkedMeters: 0,
                    requiredMeters: 1.5,
                    smoothedRSSI: viewModel.latestSmoothedRSSI
                )
            }

        default:
            CalibrationWalkRingView(
                walkedMeters: 0,
                requiredMeters: 1.5,
                smoothedRSSI: viewModel.latestSmoothedRSSI
            )
        }
    }

    private func precisionTrackingCard(distanceMeters: Float, confidence: Float) -> some View {
        let isEmerald = viewModel.isCloseRangeFindMyReady
        return VStack(spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f", distanceMeters))
                    .font(.system(size: 68, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                Text("m")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.8))
            }

            Text(isEmerald ? "Tracker tout proche — déclenchez la sonnerie finale" : "Suivez la flèche 3D tout en avançant")
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            HStack(spacing: 14) {
                Label(
                    String(format: "Confiance %.0f %%", confidence * 100),
                    systemImage: "scope"
                )
                if let rssi = viewModel.latestSmoothedRSSI {
                    Label(String(format: "%.0f dBm", rssi), systemImage: "dot.radiowaves.left.and.right")
                }
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.78))

            if isEmerald {
                Button {
                    viewModel.openAppleFindMyApp()
                } label: {
                    Label("Faire sonner dans Localiser (80 dB)", systemImage: "speaker.wave.3.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .foregroundStyle(Color(red: 0.02, green: 0.37, blue: 0.27))
                }
                .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(
            isEmerald
                ? AnyShapeStyle(Color(red: 0.04, green: 0.44, blue: 0.32).opacity(0.88))
                : AnyShapeStyle(.ultraThinMaterial),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(
                    isEmerald ? Color.white.opacity(0.45) : Color.white.opacity(0.14),
                    lineWidth: 1.2
                )
        )
    }
}
