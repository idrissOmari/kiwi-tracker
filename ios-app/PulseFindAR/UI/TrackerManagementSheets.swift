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
            Text("2. Détectez et choisissez votre tracker UGREEN")
                .font(.headline)

            Text("Approchez votre tracker UGREEN de l'iPhone. Votre bracelet WHOOP, votre Mac, les montres et écouteurs Bluetooth sont désormais automatiquement bloqués. Vous choisissez vous-même le tracker détecté dans la liste.")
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
        if case let .enrolled(fingerprint) = viewModel.enrollmentStatus {
            enrolledSuccessContent(for: fingerprint)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
        } else {
            activeCandidateScannerContent
        }
    }

    private var activeCandidateScannerContent: some View {
        let snapshot = viewModel.enrollmentSnapshot
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(
                    viewModel.strictUGREENFinderProOnlyDuringPairing
                        ? "Filtre cible : « UGREEN Finder Pro »"
                        : "Recherche de trackers BLE...",
                    systemImage: "wave.3.right"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PulseFindTheme.ionCyan)
                Spacer()
                ProgressView()
                    .controlSize(.small)
            }

            // Anti-WHOOP & Anti-Mac live shield counter
            VStack(alignment: .leading, spacing: 3) {
                Label(
                    "Bouclier anti-parasites : \(snapshot.blockedNonTrackerPacketCount) trames WHOOP / Mac / montres bloquées",
                    systemImage: "shield.lefthalf.filled"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)

                if viewModel.requireVerifiedTrackerSignatureDuringPairing {
                    Text("Autres appareils BLE non-Find-My ignorés : \(snapshot.ignoredUnverifiedPacketCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if snapshot.candidates.isEmpty {
                noTrackerCandidateYetCard
            } else {
                Text("Astuce : éloignez puis recollez votre tracker à l'iPhone pour vérifier que ses dBm bougent, puis appuyez sur « Appairer ce tracker » :")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(snapshot.candidates) { candidate in
                    SelectableCandidateCard(
                        candidate: candidate,
                        onConfirmTap: {
                            viewModel.confirmPairingCandidate(
                                candidate,
                                label: labelInput,
                                iconName: selectedIcon
                            )
                        }
                    )
                }
            }

            Divider()

            Toggle(
                isOn: Binding(
                    get: { viewModel.strictUGREENFinderProOnlyDuringPairing },
                    set: { viewModel.setPairingStrictUGREENFinderProOnly($0) }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cibler uniquement « UGREEN Finder Pro »")
                        .font(.caption.weight(.semibold))
                    Text("Filtre strict sur kCBAdvDataLocalName = \"UGREEN Finder Pro\" (et Model ID FE2C 00BFA7).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.green)

            Toggle(
                isOn: Binding(
                    get: { !viewModel.requireVerifiedTrackerSignatureDuringPairing },
                    set: { widen in viewModel.setPairingRequireVerifiedTrackerSignature(!widen) }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Afficher aussi les balises BLE non standard")
                        .font(.caption.weight(.semibold))
                    Text("Votre bracelet WHOOP et le Mac restent 100 % bloqués.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.orange)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private var noTrackerCandidateYetCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Aucun tracker UGREEN / Find My détecté pour l'instant")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 5) {
                Text("1. Appuyez une fois sur le bouton physique de votre tracker UGREEN (bip) pour réveiller son émission Bluetooth.")
                Text("2. Un tracker Find My émet 1 trame toutes les 2 secondes : maintenez-le contre le haut de l'iPhone pendant 4 à 6 secondes.")
                Text("3. Attention : si votre tracker est déjà enregistré dans l'app « Localiser » d'Apple sur CET iPhone, iOS maintient parfois une connexion privée qui coupe ses annonces publiques.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                    viewModel.beginLocating(trackerID: pairedID)
                }
            } label: {
                Label("Localiser maintenant (Flèche > 1 m / Distance < 1 m)", systemImage: "location.north.line.fill")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)

            Button {
                let pairedID = fingerprint.id
                dismiss()
                Task { @MainActor in
                    viewModel.beginSignalMonitoring(trackerID: pairedID)
                }
            } label: {
                Label("Voir les événements & trames reçus en direct", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)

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

private struct SelectableCandidateCard: View {
    let candidate: DetectedCandidateInfo
    let onConfirmTap: () -> Void

    private var isCloseContact: Bool {
        candidate.latestRSSI > -52.0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: candidate.isVerifiedTrackerSignature ? "sensor.tag.radiowaves.forward.fill" : "dot.radiowaves.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(candidate.isVerifiedTrackerSignature ? .green : .orange)

                Text("ID \(candidate.shortID)")
                    .font(.subheadline.monospaced().weight(.bold))

                if let name = candidate.localName, !name.isEmpty {
                    Text("• \(name)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }

                Spacer()

                Text(String(format: "%.0f dBm", candidate.latestRSSI))
                    .font(.subheadline.monospacedDigit().weight(.bold))
                    .foregroundStyle(isCloseContact ? .green : .orange)
            }

            HStack {
                Text(candidate.frameDescription)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Trames : \(candidate.sampleCount)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            RSSISignalMeterView(rssi: candidate.latestRSSI)

            Button(action: onConfirmTap) {
                Label("Appairer ce tracker (\(candidate.shortID))", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(isCloseContact ? .green : PulseFindTheme.ionCyan)
        }
        .padding(14)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isCloseContact ? Color.green.opacity(0.6) : Color.primary.opacity(0.12), lineWidth: 1.2)
        )
    }
}

private struct RSSISignalMeterView: View {
    private static let floorRSSI: Double = -78.0
    private static let spanDBm: Double = 46.0
    private static let closeProximityThresholdDBm: Double = -52.0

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
