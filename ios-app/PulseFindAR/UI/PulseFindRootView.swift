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

            // 2. Emerald proximity tint when inside <= 1.0 m close-range zone
            if case .closeRangeDistanceOnly = viewModel.proximityGuidanceStage {
                PulseFindTheme.emeraldProximityGradient
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 3. Optical HUD:
            //    - Distance > 1.0 m (calibrated): 360° Compass Arrow + Distance card
            //    - Distance <= 1.0 m: Arrow hidden, big live shrinking/growing Distance dial only
            VStack(spacing: 0) {
                topStatusBar
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                activeTrackerPill
                    .padding(.top, 10)

                Spacer()

                centerGuidanceOverlay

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
                    systemImage: "dot.radiowaves.left.and.right",
                    accessibilityLabel: "Inspecter les trames reçues"
                ) {
                    viewModel.beginSignalMonitoringForSelectedTracker()
                }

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
        if viewModel.isTrackerGATTConnected {
            return "\(tracker.label) • Connecté privé (4 Hz)"
        }
        return "Écoute : \(tracker.label) (\(tracker.shortHardwareID))"
    }

    @ViewBuilder
    private var centerGuidanceOverlay: some View {
        switch viewModel.proximityGuidanceStage {
        case let .directionalArrow(directionInCameraSpace, _, _, _):
            CompassArrowDialView(
                directionInCameraSpace: directionInCameraSpace,
                isCloseRangeEmerald: false
            )
            .transition(.scale.combined(with: .opacity))

        case let .closeRangeDistanceOnly(distanceMeters, trend):
            CloseRangeDistanceOnlyView(
                distanceMeters: distanceMeters,
                trend: trend,
                smoothedRSSI: viewModel.latestSmoothedRSSI
            )
            .transition(.scale.combined(with: .opacity))

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var bottomGuidancePanel: some View {
        if case let .gpsMacroGuidance(distanceMeters, _, relativeAzimuthDegrees) = viewModel.trackingMode,
           viewModel.targetCoordinate != nil {
            GPSMacroCompassOverlay(
                distanceMeters: distanceMeters,
                relativeAzimuthDegrees: relativeAzimuthDegrees,
                onImportTap: { isShowingCoordinateSheet = true }
            )
        } else {
            switch viewModel.proximityGuidanceStage {
            case .awaitingSignal:
                CalibrationWalkRingView(
                    walkedMeters: 0,
                    requiredMeters: 1.5,
                    smoothedRSSI: viewModel.latestSmoothedRSSI
                )

            case let .calibratingForArrow(walkedMeters, requiredMeters, liveDistanceMeters, _):
                VStack(spacing: 10) {
                    Text(String(format: "Distance estimée : ~%.1f m (> 1 m)", liveDistanceMeters))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.60), in: Capsule())
                        .foregroundStyle(PulseFindTheme.ionCyan)

                    CalibrationWalkRingView(
                        walkedMeters: walkedMeters,
                        requiredMeters: requiredMeters,
                        smoothedRSSI: viewModel.latestSmoothedRSSI
                    )
                }

            case let .directionalArrow(_, distanceMeters, confidence, trend):
                PrecisionTrackingCardView(
                    distanceMeters: distanceMeters,
                    confidence: confidence,
                    smoothedRSSI: viewModel.latestSmoothedRSSI,
                    rssiTrendDBm: trend == .decreasing ? 2.0 : (trend == .increasing ? -2.0 : 0.0),
                    isCloseRangeEmerald: false,
                    onRingInFindMyTap: { viewModel.openAppleFindMyApp() }
                )

            case .closeRangeDistanceOnly:
                Text("Flèche masquée sous 1 mètre — fiez-vous uniquement à la distance ci-dessus (reculez à > 1,15 m pour réafficher la flèche).")
                    .font(.caption.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .foregroundStyle(Color.white.opacity(0.88))
            }
        }
    }
}
