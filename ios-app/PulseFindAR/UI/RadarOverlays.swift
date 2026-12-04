import SpatialRadarCore
import SwiftUI
import UIKit

public struct TrackerPresetOption: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let iconName: String

    public static let defaults: [TrackerPresetOption] = [
        TrackerPresetOption(id: "keys", label: "Mes Clés", iconName: "key.fill"),
        TrackerPresetOption(id: "bag", label: "Sac à dos", iconName: "backpack.fill"),
        TrackerPresetOption(id: "wallet", label: "Portefeuille", iconName: "creditcard.fill"),
        TrackerPresetOption(id: "luggage", label: "Valise", iconName: "suitcase.fill"),
        TrackerPresetOption(id: "bike", label: "Vélo", iconName: "bicycle"),
        TrackerPresetOption(id: "car", label: "Voiture", iconName: "car.fill")
    ]
}

/// Orbital Calibration Walk ring displayed while walked span < 1.5 m or spatial confidence < 0.45.
public struct CalibrationWalkRingView: View {
    public let walkedMeters: Float
    public let requiredMeters: Float
    public let smoothedRSSI: Double?

    private var progress: Double {
        guard requiredMeters > 0 else { return 0 }
        return min(max(Double(walkedMeters / requiredMeters), 0.0), 1.0)
    }

    public var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.14), lineWidth: 10)
                    .frame(width: 176, height: 176)

                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(
                        Color(red: 0.96, green: 0.62, blue: 0.04),
                        style: StrokeStyle(lineWidth: 10, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 176, height: 176)
                    .animation(.easeOut(duration: 0.25), value: progress)

                VStack(spacing: 4) {
                    Image(systemName: "figure.walk.motion")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(Color(red: 0.96, green: 0.62, blue: 0.04))

                    Text(String(format: "%.1f / %.1f m", walkedMeters, requiredMeters))
                        .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }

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
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    private var signalCaption: String {
        guard let rssi = smoothedRSSI else {
            return "Recherche du signal Bluetooth du tracker..."
        }
        return String(format: "Signal capté (%.0f dBm) — avancez d'encore quelques pas", rssi)
    }
}

/// Outdoor long-range (> 25 m) compass guidance banner before automatic BLE handoff.
public struct GPSMacroCompassOverlay: View {
    public let distanceMeters: Double
    public let relativeAzimuthDegrees: Double
    public let onImportTap: () -> Void

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "location.north.line.fill")
                .font(.system(size: 46, weight: .bold))
                .foregroundStyle(Color(red: 0.22, green: 0.74, blue: 0.97))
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

    private var formattedMacroDistance: String {
        if distanceMeters >= 1_000 {
            return String(format: "%.2f km", distanceMeters / 1_000.0)
        }
        return String(format: "%.0f m", distanceMeters)
    }
}

/// Guided pairing wizard supporting sequential multi-tracker enrollment.
public struct ProximityEnrollmentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable public var viewModel: RadarSessionViewModel
    @State private var labelInput: String = "Mes Clés"
    @State private var selectedIcon: String = "key.fill"
    @State private var isScanningStarted: Bool = false

    public init(viewModel: RadarSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // Step 1: Name & Icon
                    VStack(alignment: .leading, spacing: 12) {
                        Text("1. Nommez ce tracker")
                            .font(.headline)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(TrackerPresetOption.defaults) { preset in
                                    let active = selectedIcon == preset.iconName && labelInput == preset.label
                                    Button {
                                        labelInput = preset.label
                                        selectedIcon = preset.iconName
                                        restartScanIfActive()
                                    } label: {
                                        Label(preset.label, systemImage: preset.iconName)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(
                                                active
                                                    ? Color(red: 0.22, green: 0.74, blue: 0.97)
                                                    : Color(uiColor: .secondarySystemBackground),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(active ? .black : .primary)
                                    }
                                }
                            }
                        }

                        TextField("Nom personnalisé (ex. Clés Garage)", text: $labelInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                restartScanIfActive()
                            }
                    }

                    Divider()

                    // Step 2: Physical pairing by immediate proximity
                    VStack(alignment: .leading, spacing: 14) {
                        Text("2. Approchez le tracker de l'iPhone")
                            .font(.headline)

                        Text("Posez le tracker UGREEN contre le haut de votre iPhone (< 10 cm) et éloignez vos autres trackers déjà enregistrés à plus de 50 cm.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        if !isScanningStarted {
                            Button {
                                beginPairingScan()
                            } label: {
                                Label("Démarrer la détection Bluetooth", systemImage: "dot.radiowaves.left.and.right")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 15)
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            livePairingStatusCard
                        }
                    }
                }
                .padding(24)
            }
            .navigationTitle("Appairer un tracker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") {
                        viewModel.cancelProximityEnrollment()
                        dismiss()
                    }
                }
            }
            .onAppear {
                suggestNextDefaultPreset()
            }
        }
    }

    @ViewBuilder
    private var livePairingStatusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch viewModel.enrollmentStatus {
            case let .waitingForCloseProximity(strongestRSSI):
                Label("En attente d'un signal très proche (> -48 dBm)", systemImage: "wave.3.right")
                    .font(.subheadline.weight(.semibold))

                rssiMeterBar(rssi: strongestRSSI)

                Text("Collez le tracker tout près du module caméra au dos de l'iPhone.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

            case let .collecting(_, count, required, averageRSSI):
                Label("Tracker détecté — verrouillage (\(count)/\(required))", systemImage: "checkmark.shield")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(red: 0.22, green: 0.74, blue: 0.97))

                ProgressView(value: Double(count), total: Double(required))
                rssiMeterBar(rssi: averageRSSI)

            case let .alreadyPaired(peripheralID):
                let existingName = viewModel.pairedTrackerName(matching: peripheralID) ?? "déjà enregistré"
                Label("Ce tracker (« \(existingName) ») est déjà appairé", systemImage: "info.circle.fill")
                    .foregroundStyle(.orange)
                    .font(.subheadline.weight(.semibold))
                Text("Éloignez « \(existingName) » à plus d'un mètre et approchez le nouveau tracker UGREEN que vous souhaitez ajouter.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

            case .ambiguousMultipleStrongEmitters:
                Label("Plusieurs trackers collés à l'iPhone", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.subheadline.weight(.semibold))
                Text("Ne gardez qu'un seul tracker contre l'iPhone pendant l'appairage (éloignez les autres de 50 cm).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

            case let .enrolled(fingerprint):
                VStack(alignment: .leading, spacing: 14) {
                    Label("« \(fingerprint.label) » est appairé !", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.headline)

                    Text("Il a été ajouté à votre liste et sélectionné.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Button {
                        dismiss()
                    } label: {
                        Text("Terminé — aller vers Mes Trackers")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)

                    Button {
                        suggestNextDefaultPreset()
                        beginPairingScan()
                    } label: {
                        Label("Appairer un autre tracker tout de suite", systemImage: "plus.circle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func rssiMeterBar(rssi: Double?) -> some View {
        let normalized: Double = {
            guard let rssi else { return 0.05 }
            // Map [-95 dBm ... -35 dBm] -> [0.05 ... 1.0]
            return min(max((rssi + 95.0) / 60.0, 0.05), 1.0)
        }()
        let isStrong = (rssi ?? -100) > -48.0

        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(isStrong ? Color.green : Color.orange)
                        .frame(width: geo.size.width * normalized)
                        .animation(.easeOut(duration: 0.2), value: normalized)
                }
            }
            .frame(height: 10)

            Text(
                rssi != nil
                    ? String(format: "Force du signal le plus proche : %.0f dBm", rssi!)
                    : "Aucun signal Bluetooth proche détecté pour l'instant"
            )
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func suggestNextDefaultPreset() {
        let existingLabels = Set(viewModel.trackers.map(\.label))
        if let unused = TrackerPresetOption.defaults.first(where: { !existingLabels.contains($0.label) }) {
            labelInput = unused.label
            selectedIcon = unused.iconName
        } else {
            labelInput = "Tracker UGREEN #\(viewModel.trackers.count + 1)"
            selectedIcon = "tag.fill"
        }
    }

    private func beginPairingScan() {
        isScanningStarted = true
        viewModel.startProximityEnrollment(label: labelInput, iconName: selectedIcon)
    }

    private func restartScanIfActive() {
        guard isScanningStarted else { return }
        if case .enrolled = viewModel.enrollmentStatus { return }
        viewModel.startProximityEnrollment(label: labelInput, iconName: selectedIcon)
    }
}

/// Sheet allowing renaming or changing the icon of an already paired tracker.
public struct TrackerRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable public var viewModel: RadarSessionViewModel
    public let tracker: TrackerFingerprint
    @State private var editedLabel: String = ""
    @State private var editedIcon: String = "tag.fill"

    private let availableIcons = [
        "key.fill", "backpack.fill", "creditcard.fill",
        "suitcase.fill", "bicycle", "car.fill",
        "Briefcase.fill".lowercased(), "tag.fill"
    ]

    public init(viewModel: RadarSessionViewModel, tracker: TrackerFingerprint) {
        self.viewModel = viewModel
        self.tracker = tracker
    }

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                TextField("Nom du tracker", text: $editedLabel)
                    .textFieldStyle(.roundedBorder)

                Text("Icône")
                    .font(.subheadline.weight(.semibold))

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                    ForEach(availableIcons, id: \.self) { icon in
                        Button {
                            editedIcon = icon
                        } label: {
                            Image(systemName: icon)
                                .font(.title2)
                                .frame(width: 54, height: 54)
                                .background(
                                    editedIcon == icon
                                        ? Color(red: 0.22, green: 0.74, blue: 0.97)
                                        : Color(uiColor: .secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                )
                                .foregroundStyle(editedIcon == icon ? .black : .primary)
                        }
                    }
                }

                Spacer()

                Button {
                    viewModel.renameTracker(tracker.id, newLabel: editedLabel, newIconName: editedIcon)
                    dismiss()
                } label: {
                    Text("Enregistrer")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .navigationTitle("Modifier le tracker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
            }
            .onAppear {
                editedLabel = tracker.label
                editedIcon = tracker.iconName
            }
        }
    }
}

/// Sheet for importing last known GPS coordinates shared from Apple Find My / Apple Maps for a specific tracker.
public struct CoordinateImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable public var viewModel: RadarSessionViewModel
    public let tracker: TrackerFingerprint?
    @State private var rawCoordinateInput: String = ""

    public init(viewModel: RadarSessionViewModel, tracker: TrackerFingerprint? = nil) {
        self.viewModel = viewModel
        self.tracker = tracker
    }

    private var targetTracker: TrackerFingerprint? {
        tracker ?? viewModel.selectedTracker
    }

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Dans Localiser, touchez « Itinéraire » vers Plans puis collez le lien ici pour guider la boussole vers « \(targetTracker?.label ?? "ce tracker") » à plus de 25 m.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                TextField("Lien Apple Plans ou latitude, longitude", text: $rawCoordinateInput, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 12) {
                    Button {
                        if let clip = UIPasteboard.general.string {
                            rawCoordinateInput = clip
                        }
                    } label: {
                        Label("Coller le presse-papiers", systemImage: "doc.on.clipboard")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)

                    if targetTracker?.targetCoordinate != nil {
                        Button(role: .destructive) {
                            viewModel.clearImportedCoordinate(for: targetTracker?.id)
                            dismiss()
                        } label: {
                            Label("Effacer", systemImage: "trash")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if let error = viewModel.importErrorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Spacer()

                Button {
                    if viewModel.importSharedCoordinate(rawCoordinateInput, for: targetTracker?.id) {
                        dismiss()
                    }
                } label: {
                    Text("Enregistrer la position GPS")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .navigationTitle("Position GPS externe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
    }
}
