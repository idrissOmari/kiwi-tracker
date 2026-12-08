import SpatialRadarCore
import SwiftUI
import UIKit

// MARK: - Reusable Complete BLE Frame Content Renderer (Hex + Decoded Fields + Raw Dictionary)

public struct FullBLEFrameContentView: View {
    public let inspected: InspectedBLEFrame
    @State private var copiedSingleFrame = false

    public init(inspected: InspectedBLEFrame) {
        self.inspected = inspected
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. Indexed Raw Hex + ASCII Dump
            if let hexDump = inspected.indexedHexDump {
                VStack(alignment: .leading, spacing: 5) {
                    Text("1. Octets bruts Manufacturer Data (\(inspected.totalManufacturerBytes) octets — Hex + ASCII)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PulseFindTheme.ionCyan)

                    Text(hexDump)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .textSelection(.enabled)
                }
            }

            // 2. Human-Readable Byte-by-Byte Meaning
            VStack(alignment: .leading, spacing: 8) {
                Text("2. Informations envoyées dans la trame (décodage champ par champ)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(PulseFindTheme.ionCyan)

                ForEach(inspected.decodedFields) { field in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(field.byteRange)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.12), in: Capsule())
                                .foregroundStyle(PulseFindTheme.ionCyan)

                            Text(field.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.white.opacity(0.85))
                        }

                        Text(field.value)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .textSelection(.enabled)

                        Text(field.explanation)
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.68))
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            // 3. Complete Raw CoreBluetooth advertisementData Dictionary
            if !inspected.rawDictionaryLines.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("3. Dictionnaire brut CoreBluetooth complet (advertisementData)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PulseFindTheme.ionCyan)

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(inspected.rawDictionaryLines.enumerated()), id: \.offset) { _, pair in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(pair.key)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color.white.opacity(0.70))
                                Text(pair.value)
                                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            Button {
                UIPasteboard.general.string = RadarSessionViewModel.formatInspectedFrameReport(inspected)
                copiedSingleFrame = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    copiedSingleFrame = false
                }
            } label: {
                Label(
                    copiedSingleFrame ? "Trame copiée !" : "Copier le contenu complet de cette trame",
                    systemImage: copiedSingleFrame ? "checkmark.circle.fill" : "doc.on.doc"
                )
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.12), in: Capsule())
                .foregroundStyle(copiedSingleFrame ? .green : .white)
            }
        }
    }
}

// MARK: - Full-Screen Global BLE Frame Inspector View

/// Displays the global raw & decoded contents of all BLE frames received around the iPhone
/// so the user can see every byte and protocol field their UGREEN tracker transmits.
public struct GlobalBLEFrameInspectorView: View {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private enum DisplayGrouping: String, CaseIterable {
        case byEmitter = "Par émetteur"
        case chronological = "Flux chronologique"
    }

    @Bindable public var viewModel: RadarSessionViewModel
    @State private var grouping: DisplayGrouping = .byEmitter
    @State private var expandedRecordIDs: Set<UUID> = []
    @State private var copiedGlobalReport = false

    public init(viewModel: RadarSessionViewModel) {
        self.viewModel = viewModel
    }

    private var displayedRecords: [SniffedBLEFrameRecord] {
        switch grouping {
        case .byEmitter:
            return viewModel.globalActiveEmitters
        case .chronological:
            return viewModel.globalRecentFrames
        }
    }

    public var body: some View {
        ZStack {
            PulseFindTheme.homeBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if copiedGlobalReport {
                            Label("Rapport global des trames copié dans le presse-papiers", systemImage: "checkmark.circle.fill")
                                .font(.footnote.weight(.semibold))
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.green.opacity(0.20), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(.green)
                        }

                        controlsAndStatsCard

                        if displayedRecords.isEmpty {
                            emptySnifferCard
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(Array(displayedRecords.enumerated()), id: \.element.id) { index, record in
                                    SniffedFrameInspectorCard(
                                        record: record,
                                        formattedTime: Self.timeFormatter.string(from: record.receivedAt),
                                        isExpanded: isRecordExpanded(record, index: index),
                                        alreadyPairedName: viewModel.pairedTrackerName(matching: record.packet.peripheralID),
                                        onToggleExpand: { toggleExpanded(record, index: index) },
                                        onPairDirectTap: { viewModel.pairEmitterFromInspector(record) }
                                    )
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 32)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear {
            viewModel.stopGlobalFrameInspectorAndReturnHome()
        }
    }

    private func isRecordExpanded(_ record: SniffedBLEFrameRecord, index: Int) -> Bool {
        if expandedRecordIDs.contains(record.packet.peripheralID) {
            return true
        }
        // Auto-expand the strongest/top emitter so the user sees the full global frame immediately without extra taps
        return index == 0 && expandedRecordIDs.isEmpty
    }

    private func toggleExpanded(_ record: SniffedBLEFrameRecord, index: Int) {
        let key = record.packet.peripheralID
        if expandedRecordIDs.contains(key) {
            expandedRecordIDs.remove(key)
        } else {
            expandedRecordIDs.insert(key)
        }
    }

    // MARK: - Top Bar & Controls

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.stopGlobalFrameInspectorAndReturnHome()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.bold))
                    Text("Retour")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.10), in: Capsule())
                .foregroundStyle(.white)
            }

            Spacer()

            Button {
                viewModel.toggleGlobalInspectorPause()
            } label: {
                Label(
                    viewModel.isGlobalInspectorPaused ? "Reprendre" : "Pause",
                    systemImage: viewModel.isGlobalInspectorPaused ? "play.fill" : "pause.fill"
                )
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    viewModel.isGlobalInspectorPaused ? Color.orange.opacity(0.28) : Color.white.opacity(0.10),
                    in: Capsule()
                )
                .foregroundStyle(viewModel.isGlobalInspectorPaused ? .orange : .white)
            }

            Button {
                UIPasteboard.general.string = viewModel.exportGlobalInspectorReport()
                copiedGlobalReport = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2.5))
                    copiedGlobalReport = false
                }
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.10), in: Circle())
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Copier toutes les trames")

            Button {
                expandedRecordIDs.removeAll()
                viewModel.clearGlobalInspectorFrames()
            } label: {
                Image(systemName: "trash")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.10), in: Circle())
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Vider")
        }
    }

    private var controlsAndStatsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Inspecteur global des trames Bluetooth", systemImage: "magnifyingglass.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
            }

            Text("Collez votre tracker UGREEN contre l'iPhone : l'émetteur le plus fort apparaît tout en haut avec l'intégralité des octets et informations qu'il diffuse. Mettez sur « Pause » pour lire tranquillement ou « Copier » pour partager.")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.75))

            Picker("Filtre", selection: Binding(
                get: { viewModel.globalSnifferFilter },
                set: { viewModel.setGlobalInspectorFilter($0) }
            )) {
                ForEach(GlobalBLESnifferFilter.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Picker("Affichage", selection: $grouping) {
                ForEach(DisplayGrouping.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 12) {
                Text("Trames vues : \(viewModel.globalTotalFramesSeen)")
                Text("•")
                Text("WHOOP/Mac détectés : \(viewModel.globalBlockedFramesCount)")
                Spacer()
                Text("Émetteurs : \(viewModel.globalActiveEmitters.count)")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.72))
        }
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var emptySnifferCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("En écoute des trames Bluetooth...", systemImage: "dot.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PulseFindTheme.ionCyan)

            Text("Approchez votre tracker UGREEN de l'iPhone (et appuyez 1 fois sur son bouton s'il est en veille). Si vous ne voyez rien en filtre « Trackers Find My », restez sur « Proches (hors WHOOP/Mac) » ou « Tout (Brut complet) » pour voir absolument toutes les trames radio.")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.72))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - Single Emitter / Frame Inspector Card

private struct SniffedFrameInspectorCard: View {
    let record: SniffedBLEFrameRecord
    let formattedTime: String
    let isExpanded: Bool
    let alreadyPairedName: String?
    let onToggleExpand: () -> Void
    let onPairDirectTap: () -> Void

    private var badgeColor: Color {
        if record.inspected.isKnownNonTracker { return .red }
        if record.inspected.isVerifiedTracker { return .green }
        return PulseFindTheme.ionCyan
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: onToggleExpand) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(record.shortID)
                            .font(.subheadline.monospaced().weight(.bold))
                            .foregroundStyle(.white)

                        if let paired = alreadyPairedName {
                            Text("Appairé : \(paired)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.25), in: Capsule())
                                .foregroundStyle(.green)
                        } else if record.inspected.isVerifiedTracker {
                            Text("TRACKER FIND MY")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.22), in: Capsule())
                                .foregroundStyle(.green)
                        } else if record.inspected.isKnownNonTracker {
                            Text("PARASITE (WHOOP/MAC)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.red.opacity(0.22), in: Capsule())
                                .foregroundStyle(.red)
                        }

                        Spacer()

                        Text(String(format: "%.0f dBm", record.packet.rssi))
                            .font(.subheadline.monospacedDigit().weight(.bold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(badgeColor.opacity(0.20), in: Capsule())
                            .foregroundStyle(badgeColor)

                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.white.opacity(0.6))
                    }

                    HStack {
                        Text(record.inspected.summaryTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(badgeColor)
                        Spacer()
                        Text("\(record.frameCountForEmitter) trames • \(formattedTime)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.62))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                    .overlay(Color.white.opacity(0.14))

                FullBLEFrameContentView(inspected: record.inspected)

                if alreadyPairedName == nil && !record.inspected.isKnownNonTracker {
                    Button(action: onPairDirectTap) {
                        Label("Enregistrer cet émetteur (\(record.shortID)) comme tracker", systemImage: "plus.circle.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.green, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.black)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(badgeColor.opacity(isExpanded ? 0.55 : 0.18), lineWidth: isExpanded ? 1.5 : 1.0)
        )
    }
}
