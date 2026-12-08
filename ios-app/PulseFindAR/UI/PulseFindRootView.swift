import SpatialRadarCore
import SwiftUI

/// Root router organizing the focused 3-step experience:
/// - Home (`TrackerHomeView`): 1. Appairer -> 2. Choisir -> 3. Voir les signaux reçus
/// - Post-Pairing Signal Monitor (`TrackerSignalMonitorView`): Live BLE events & RSSI telemetry (Compass set aside)
public struct PulseFindRootView: View {
    @State private var viewModel = RadarSessionViewModel()

    public init() {}

    public var body: some View {
        Group {
            if viewModel.isGlobalInspectorActive {
                GlobalBLEFrameInspectorView(viewModel: viewModel)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if viewModel.isSignalMonitorActive {
                TrackerSignalMonitorView(viewModel: viewModel)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if viewModel.isLocatingActive {
                ActiveRadarLocalizationView(viewModel: viewModel)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                TrackerHomeView(viewModel: viewModel)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: viewModel.isGlobalInspectorActive)
        .animation(.easeInOut(duration: 0.25), value: viewModel.isSignalMonitorActive)
        .animation(.easeInOut(duration: 0.25), value: viewModel.isLocatingActive)
    }
}

/// Step 3 Full-Screen AR Camera & 360° Compass Arrow Localization View.
public struct ActiveRadarLocalizationView: View {
    @Bindable public var viewModel: RadarSessionViewModel
    @State private var isShowingCoordinateSheet = false
    @State private var isShowingDetailSheet = false

    public init(viewModel: RadarSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack {
            // 1. Clean live ARKit camera feed (no boxy 3D "tag")
            RealityKitArrowView(session: viewModel.arPoseProvider.session)
                .ignoresSafeArea()

            // 2. Emerald proximity tint (< 1.2 m & confidence >= 0.65)
            if viewModel.isCloseRangeFindMyReady {
                PulseFindTheme.emeraldProximityGradient
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 3. Optical HUD: Top bar + Center 360° Compass Arrow + Bottom Distance Card
            VStack(spacing: 0) {
                topStatusBar
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                activeTrackerPill
                    .padding(.top, 10)

                Spacer()

                // Center Compass Arrow (strictly hidden during Calibration Walk < 1.5 m)
                if case let .arPrecisionLock(guidance) = viewModel.trackingMode,
                   case let .tracking(directionInCameraSpace, _, _, _) = guidance {
                    CompassArrowDialView(
                        directionInCameraSpace: directionInCameraSpace,
                        isCloseRangeEmerald: viewModel.isCloseRangeFindMyReady
                    )
                    .transition(.scale.combined(with: .opacity))
                }

                Spacer()

                bottomGuidancePanel
                    .padding(.horizontal, 18)
                    .padding(.bottom, 22)
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear {
            viewModel.stopAllSensors()
        }
        .sheet(isPresented: $isShowingCoordinateSheet) {
            CoordinateImportSheet(viewModel: viewModel, tracker: viewModel.selectedTracker)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $isShowingDetailSheet) {
            if let activeID = viewModel.selectedTracker?.id {
                TrackerDetailSheet(viewModel: viewModel, trackerID: activeID)
                    .presentationDetents([.large])
            }
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.stopLocalizationAndReturnHome()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.bold))
                    Text("Mes trackers")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .foregroundStyle(.white)
            }

            Spacer()

            if viewModel.selectedTracker != nil {
                HUDCircularIconButton(
                    systemImage: "info.circle",
                    accessibilityLabel: "Détails du tracker"
                ) {
                    isShowingDetailSheet = true
                }
            }

            HUDCircularIconButton(
                systemImage: viewModel.targetCoordinate != nil ? "location.fill" : "location",
                accessibilityLabel: "Position GPS externe"
            ) {
                isShowingCoordinateSheet = true
            }

            HUDCircularIconButton(
                systemImage: viewModel.isSimulationRunning ? "stop.fill" : "waveform.path.ecg",
                accessibilityLabel: "Mode démonstration",
                isHighlighted: viewModel.isSimulationRunning
            ) {
                viewModel.toggleSyntheticWalkDemo()
            }

            HUDCircularIconButton(
                systemImage: "arrow.counterclockwise",
                accessibilityLabel: "Réinitialiser la triangulation"
            ) {
                viewModel.resetRadarSession()
            }
        }
    }

    private var activeTrackerPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(viewModel.latestSmoothedRSSI != nil ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Image(systemName: viewModel.selectedTracker?.iconName ?? "tag.fill")
                .font(.caption.weight(.semibold))
            Text(activeTrackerBannerText)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.55), in: Capsule())
        .foregroundStyle(.white)
    }

    private var activeTrackerBannerText: String {
        if viewModel.isSimulationRunning {
            return "Démo : Marche simulée"
        }
        guard let tracker = viewModel.selectedTracker else {
            return "Recherche : Tracker"
        }
        return "Recherche : \(tracker.label) (\(tracker.shortHardwareID))"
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
                PrecisionTrackingCardView(
                    distanceMeters: distanceMeters,
                    confidence: confidence,
                    smoothedRSSI: viewModel.latestSmoothedRSSI,
                    rssiTrendDBm: viewModel.rssiTrendDBm,
                    isCloseRangeEmerald: viewModel.isCloseRangeFindMyReady,
                    onRingInFindMyTap: { viewModel.openAppleFindMyApp() }
                )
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
}
