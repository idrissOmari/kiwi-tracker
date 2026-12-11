import SpatialRadarCore
import SwiftUI
import UIKit

/// Displays full technical, Bluetooth, and GPS details for a paired tracker.
public struct TrackerDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable public var viewModel: RadarSessionViewModel
    public let trackerID: UUID

    @State private var isShowingRenameSheet = false
    @State private var isShowingGPSSheet = false
    @State private var copiedFeedback: String?

    public init(viewModel: RadarSessionViewModel, trackerID: UUID) {
        self.viewModel = viewModel
        self.trackerID = trackerID
    }

    private var currentTracker: TrackerFingerprint? {
        viewModel.tracker(withID: trackerID)
    }

    public var body: some View {
        NavigationStack {
            Group {
                if let tracker = currentTracker {
                    detailList(for: tracker)
                } else {
                    ContentUnavailableView("Tracker introuvable", systemImage: "questionmark.circle")
                }
            }
            .navigationTitle("Détails du tracker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .sheet(isPresented: $isShowingRenameSheet) {
                if let tracker = currentTracker {
                    TrackerRenameSheet(viewModel: viewModel, tracker: tracker)
                        .presentationDetents([.medium])
                }
            }
            .sheet(isPresented: $isShowingGPSSheet) {
                if let tracker = currentTracker {
                    CoordinateImportSheet(viewModel: viewModel, tracker: tracker)
                        .presentationDetents([.medium])
                }
            }
        }
    }

    private func detailList(for tracker: TrackerFingerprint) -> some View {
        List {
            Section {
                HStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(PulseFindTheme.ionCyan.opacity(0.20))
                            .frame(width: 58, height: 58)
                        Image(systemName: tracker.iconName)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(PulseFindTheme.ionCyan)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(tracker.label)
                            .font(.title3.weight(.bold))
                        Text("Identifiant court : \(tracker.shortHardwareID)")
                            .font(.subheadline.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                Button {
                    isShowingRenameSheet = true
                } label: {
                    Label("Modifier le nom ou l'icône", systemImage: "pencil")
                }
            }

            Section("Identifiants Bluetooth & Signature Radio") {
                if let localName = tracker.advertisedLocalName, !localName.isEmpty {
                    detailRow(title: "Nom diffusé (LocalName)", value: localName)
                }
                if let txPower = tracker.advertisedTxPowerLevel {
                    detailRow(title: "TxPower antenne annoncé", value: "\(txPower) dBm")
                }
                copyableDetailRow(
                    title: "UUID Bluetooth (CBPeripheral)",
                    value: tracker.activeSessionPeripheralID?.uuidString ?? "Non attribué"
                )
                copyableDetailRow(
                    title: "ID Interne PulseFind",
                    value: tracker.id.uuidString
                )
                detailRow(title: "Company ID BLE", value: "\(tracker.companyIDHexString) (Apple Find My)")
                detailRow(title: "Type de trame", value: tracker.payloadTypeHexString)
                detailRow(
                    title: "Longueur payload",
                    value: tracker.payloadLength.map { "\($0) octets" } ?? "Dynamique"
                )
                copyableDetailRow(
                    title: "Empreinte Clé / Payload Hex",
                    value: tracker.lastPayloadFingerprintHex ?? "—"
                )
                detailRow(
                    title: "Services BLE",
                    value: tracker.serviceUUIDs.isEmpty ? "Aucun" : tracker.serviceUUIDs.joined(separator: ", ")
                )
            }

            Section("Étalonnage & Historique") {
                if let rssiAtPairing = tracker.enrolledRSSIAtPairing {
                    detailRow(
                        title: "Signal lors de l'appairage",
                        value: String(format: "%.0f dBm", rssiAtPairing)
                    )
                }
                detailRow(
                    title: "Puissance de référence à 1 m",
                    value: String(format: "%.0f dBm", tracker.calibratedTxPowerAt1m)
                )
                detailRow(
                    title: "Date d'appairage",
                    value: tracker.enrolledAt.formatted(date: .abbreviated, time: .shortened)
                )
            }

            Section("Position GPS Externe (> 25 m)") {
                if let coord = tracker.targetCoordinate {
                    detailRow(
                        title: "Coordonnées",
                        value: String(format: "%.5f, %.5f", coord.latitude, coord.longitude)
                    )
                } else {
                    Text("Aucune coordonnée GPS externe associée.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button {
                    isShowingGPSSheet = true
                } label: {
                    Label(
                        tracker.targetCoordinate != nil ? "Modifier le lien Plans / Localiser" : "Associer un lien Plans / Localiser",
                        systemImage: "map"
                    )
                }
            }

            if let copiedFeedback {
                Section {
                    Label("\(copiedFeedback) copié dans le presse-papiers", systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                }
            }

            Section {
                Button {
                    let id = tracker.id
                    dismiss()
                    Task { @MainActor in
                        viewModel.beginLocating(trackerID: id)
                    }
                } label: {
                    Label("Localiser « \(tracker.label) » (Flèche > 1 m / Distance < 1 m)", systemImage: "location.north.line.fill")
                        .font(.headline)
                        .foregroundStyle(PulseFindTheme.emerald)
                }

                Button {
                    let id = tracker.id
                    dismiss()
                    Task { @MainActor in
                        viewModel.beginSignalMonitoring(trackerID: id)
                    }
                } label: {
                    Label("Voir les événements & trames Bluetooth", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PulseFindTheme.ionCyan)
                }

                Button(role: .destructive) {
                    let id = tracker.id
                    dismiss()
                    viewModel.deleteTracker(id)
                } label: {
                    Label("Supprimer ce tracker", systemImage: "trash")
                }
            }
        }
    }

    private func detailRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.monospaced())
                .multilineTextAlignment(.trailing)
        }
    }

    private func copyableDetailRow(title: String, value: String) -> some View {
        Button {
            guard value != "—" && value != "Non attribué" else { return }
            UIPasteboard.general.string = value
            copiedFeedback = title
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "doc.on.doc")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(value)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }
}
