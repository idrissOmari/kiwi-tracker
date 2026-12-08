import SpatialRadarCore
import SwiftUI
import UIKit

// MARK: - Default Tracker Presets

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

// MARK: - Guided Proximity Pairing Sheet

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
                    trackerNamingSection
                    Divider()
                    proximityPairingSection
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

    // MARK: - Sections

    private var trackerNamingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("1. Nommez ce tracker")
                .font(.headline)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TrackerPresetOption.defaults) { preset in
                        presetChip(for: preset)
                    }
                }
            }

            TextField("Nom personnalisé (ex. Clés Garage)", text: $labelInput)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    restartScanIfActive()
                }
        }
    }

    private func presetChip(for preset: TrackerPresetOption) -> some View {
        let isSelected = selectedIcon == preset.iconName && labelInput == preset.label
        return Button {
            labelInput = preset.label
            selectedIcon = preset.iconName
            restartScanIfActive()
        } label: {
            Label(preset.label, systemImage: preset.iconName)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    isSelected ? PulseFindTheme.ionCyan : Color(uiColor: .secondarySystemBackground),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? .black : .primary)
        }
    }

    private var proximityPairingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("2. Approchez le tracker de l'iPhone")
                .font(.headline)

            Text("Posez le tracker UGREEN directement contre le haut de votre iPhone (< 5 cm). Les trackers déjà enregistrés et les appareils distants sont automatiquement ignorés.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if isScanningStarted {
                livePairingStatusCard
            } else {
                Button(action: beginPairingScan) {
                    Label("Démarrer la détection Bluetooth", systemImage: "dot.radiowaves.left.and.right")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private var livePairingStatusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch viewModel.enrollmentStatus {
            case let .waitingForCloseProximity(closestCandidate):
                Label("En attente d'un contact direct (> -42 dBm)", systemImage: "wave.3.right")
                    .font(.subheadline.weight(.semibold))

                RSSISignalMeterView(rssi: closestCandidate?.averageRSSI)

                if let candidate = closestCandidate {
                    CandidateIdentityBadge(candidate: candidate)
                }

                Text("Collez le nouveau tracker tout près du module caméra au dos de l'iPhone.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

            case let .collecting(candidate):
                Label(
                    "Tracker détecté — verrouillage (\(candidate.sampleCount)/\(candidate.requiredCount))",
                    systemImage: "checkmark.shield"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PulseFindTheme.ionCyan)

                CandidateIdentityBadge(candidate: candidate)
                ProgressView(value: Double(candidate.sampleCount), total: Double(candidate.requiredCount))
                RSSISignalMeterView(rssi: candidate.averageRSSI)

            case let .ambiguousMultipleStrongEmitters(candidates):
                Label("Plusieurs nouveaux trackers collés à l'iPhone", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.subheadline.weight(.semibold))

                ForEach(candidates, id: \.peripheralID) { candidate in
                    CandidateIdentityBadge(candidate: candidate)
                }

                Text("Ne gardez qu'un seul tracker non appairé contre l'iPhone pendant l'enregistrement.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

            case let .enrolled(fingerprint):
                enrolledSuccessContent(for: fingerprint)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func enrolledSuccessContent(for fingerprint: TrackerFingerprint) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("« \(fingerprint.label) » (\(fingerprint.shortHardwareID)) est appairé !", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.headline)

            Text("Ouvrez maintenant le moniteur d'événements pour voir en direct toutes les trames Bluetooth reçues depuis ce tracker.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button {
                let pairedID = fingerprint.id
                dismiss()
                Task { @MainActor in
                    viewModel.beginSignalMonitoring(trackerID: pairedID)
                }
            } label: {
                Label("Voir les événements reçus en direct", systemImage: "dot.radiowaves.left.and.right")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)

            Button {
                dismiss()
            } label: {
                Text("Retourner vers Mes Trackers")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)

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

    // MARK: - Actions

    private func suggestNextDefaultPreset() {
        let existingLabels = Set(viewModel.trackers.map(\.label))
        if let unusedPreset = TrackerPresetOption.defaults.first(where: { !existingLabels.contains($0.label) }) {
            labelInput = unusedPreset.label
            selectedIcon = unusedPreset.iconName
        } else {
            labelInput = "Tracker UGREEN #\(viewModel.trackers.count + 1)"
            selectedIcon = TrackerFingerprint.defaultIconName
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

// MARK: - Candidate Identity & Signal Strength Subviews

private struct CandidateIdentityBadge: View {
    let candidate: DetectedCandidateInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "cpu")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PulseFindTheme.ionCyan)
                Text("ID \(candidate.shortID)")
                    .font(.caption.monospaced().weight(.semibold))
                if let companyHex = candidate.companyIDHex {
                    Text("• \(companyHex)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: "%.0f dBm", candidate.averageRSSI))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text(candidate.frameDescription)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct RSSISignalMeterView: View {
    private static let floorRSSI: Double = -55.0
    private static let spanDBm: Double = 25.0
    private static let closeProximityThresholdDBm: Double = -42.0

    let rssi: Double?

    private var normalizedFill: Double {
        guard let rssi else { return 0.05 }
        let fraction = (rssi - Self.floorRSSI) / Self.spanDBm
        return min(max(fraction, 0.05), 1.0)
    }

    private var isStrongProximitySignal: Bool {
        guard let rssi else { return false }
        return rssi > Self.closeProximityThresholdDBm
    }

    private var statusText: String {
        guard let rssi else {
            return "Aucun signal à contact direct (> -50 dBm) détecté pour l'instant"
        }
        return String(format: "Force du signal détecté : %.0f dBm", rssi)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(isStrongProximitySignal ? Color.green : Color.orange)
                        .frame(width: geometry.size.width * normalizedFill)
                        .animation(.easeOut(duration: 0.2), value: normalizedFill)
                }
            }
            .frame(height: 10)

            Text(statusText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Tracker Rename & Icon Picker Sheet

/// Sheet allowing renaming or changing the icon of an already paired tracker.
public struct TrackerRenameSheet: View {
    private static let availableIcons = [
        "key.fill",
        "backpack.fill",
        "creditcard.fill",
        "suitcase.fill",
        "bicycle",
        "car.fill",
        "briefcase.fill",
        "tag.fill"
    ]

    @Environment(\.dismiss) private var dismiss
    @Bindable public var viewModel: RadarSessionViewModel
    public let tracker: TrackerFingerprint

    @State private var editedLabel: String = ""
    @State private var editedIcon: String = TrackerFingerprint.defaultIconName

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

                iconGrid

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

    private var iconGrid: some View {
        let columns = Array(repeating: GridItem(.flexible()), count: 4)
        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(Self.availableIcons, id: \.self) { icon in
                let isSelected = editedIcon == icon
                Button {
                    editedIcon = icon
                } label: {
                    Image(systemName: icon)
                        .font(.title2)
                        .frame(width: 54, height: 54)
                        .background(
                            isSelected ? PulseFindTheme.ionCyan : Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .foregroundStyle(isSelected ? .black : .primary)
                }
            }
        }
    }
}

// MARK: - External GPS Coordinate Import Sheet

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

                clipboardActionRow

                if let errorMessage = viewModel.importErrorMessage {
                    Text(errorMessage)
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

    private var clipboardActionRow: some View {
        HStack(spacing: 12) {
            Button {
                if let clipboardString = UIPasteboard.general.string {
                    rawCoordinateInput = clipboardString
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
    }
}
