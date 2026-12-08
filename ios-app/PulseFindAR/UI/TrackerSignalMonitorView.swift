import SpatialRadarCore
import SwiftUI
import UIKit

/// Dedicated Post-Pairing BLE Signal & Event Monitor View (Compass & AR camera set aside).
/// Displays in real time every Bluetooth advertisement event received from the paired tracker,
/// live RSSI variation, packet interval (`Δt`), and CoreBluetooth diagnostics.
public struct TrackerSignalMonitorView: View {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    @Bindable public var viewModel: RadarSessionViewModel
    @State private var isShowingDetailSheet = false
    @State private var copiedBannerVisible = false
    @State private var flashHighlight = false
    @State private var expandedEventIDs: Set<UUID> = []

    public init(viewModel: RadarSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack {
            PulseFindTheme.homeBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topActionHeader
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let tracker = viewModel.selectedTracker,
                           tracker.isLikelyNonTrackerContinuityProfile {
                            continuityPollutionWarningCard(for: tracker)
                        }

                        if copiedBannerVisible {
                            copiedConfirmationBanner
                        }

                        liveSignalSummaryCard
                        bluetoothDiagnosticsCard
                        eventStreamSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 32)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: viewModel.lastEventFlashToken) { _, _ in
            flashHighlight = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(280))
                flashHighlight = false
            }
        }
        .onDisappear {
            viewModel.stopSignalMonitoringAndReturnHome()
        }
        .sheet(isPresented: $isShowingDetailSheet) {
            if let activeID = viewModel.selectedTracker?.id {
                TrackerDetailSheet(viewModel: viewModel, trackerID: activeID)
                    .presentationDetents([.large])
            }
        }
    }

    // MARK: - Top Header

    private var topActionHeader: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.stopSignalMonitoringAndReturnHome()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.bold))
                    Text("Mes trackers")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.10), in: Capsule())
                .foregroundStyle(.white)
            }

            Spacer()

            Button {
                viewModel.toggleSignalMonitorPause()
            } label: {
                Label(
                    viewModel.isSignalStreamPaused ? "Reprendre" : "Pause",
                    systemImage: viewModel.isSignalStreamPaused ? "play.fill" : "pause.fill"
                )
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    viewModel.isSignalStreamPaused ? Color.orange.opacity(0.28) : Color.white.opacity(0.10),
                    in: Capsule()
                )
                .foregroundStyle(viewModel.isSignalStreamPaused ? .orange : .white)
            }

            Button {
                UIPasteboard.general.string = viewModel.exportSignalDiagnosticReport()
                copiedBannerVisible = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2.5))
                    copiedBannerVisible = false
                }
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.10), in: Circle())
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Copier le journal des événements")

            Button {
                viewModel.clearSignalMonitorEvents()
            } label: {
                Image(systemName: "trash")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.10), in: Circle())
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Vider le journal")

            if viewModel.selectedTracker != nil {
                Button {
                    isShowingDetailSheet = true
                } label: {
                    Image(systemName: "info.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.10), in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Détails du tracker")
            }
        }
    }

    private var copiedConfirmationBanner: some View {
        Label("Journal complet copié dans le presse-papiers", systemImage: "checkmark.circle.fill")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.20), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(.green)
    }

    private func continuityPollutionWarningCard(for tracker: TrackerFingerprint) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Ce profil enregistré n'est pas un tracker UGREEN", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.orange)

            Text("Détecté comme : \(tracker.nonTrackerProfileWarningReason ?? "Accessoire Bluetooth non-Find-My"). Retournez dans « Mes trackers », supprimez cet enregistrement puis ré-appairez votre UGREEN : votre bracelet WHOOP est désormais bloqué à 100 %.")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.88))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
        )
    }

    // MARK: - Live Signal Dashboard Card

    private var liveSignalSummaryCard: some View {
        let stats = viewModel.signalSessionStats
        return VStack(alignment: .leading, spacing: 16) {
            trackerIdentityHeader

            TimelineView(.periodic(from: .now, by: 0.3)) { context in
                liveHeartbeatBanner(now: context.date)
            }

            telemetryGrid(stats: stats)
            liveRSSIMeter(stats: stats)

            Text("Test de vérification : éloignez le tracker à 2–3 m puis rapprochez-le contre l'iPhone. Chaque trame reçue doit apparaître en direct ci-dessous et faire varier les dBm.")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.68))
        }
        .padding(18)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    flashHighlight ? Color.green.opacity(0.85) : Color.white.opacity(0.12),
                    lineWidth: flashHighlight ? 2.0 : 1.0
                )
                .animation(.easeOut(duration: 0.2), value: flashHighlight)
        )
    }

    private var trackerIdentityHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(PulseFindTheme.ionCyan.opacity(0.20))
                    .frame(width: 48, height: 48)
                Image(systemName: viewModel.selectedTracker?.iconName ?? "tag.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(PulseFindTheme.ionCyan)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(viewModel.selectedTracker?.label ?? "Tracker sélectionné")
                    .font(.headline)
                    .foregroundStyle(.white)

                if let tracker = viewModel.selectedTracker {
                    Text("ID attendu : \(tracker.shortHardwareID) • \(tracker.companyIDHexString) / \(tracker.payloadTypeHexString)")
                        .font(.caption.monospaced())
                        .foregroundStyle(Color.white.opacity(0.75))
                }
            }

            Spacer()
        }
    }

    private func liveHeartbeatBanner(now: Date) -> some View {
        let stats = viewModel.signalSessionStats
        let elapsedSeconds = stats.lastMatchedDate.map { max(0.0, now.timeIntervalSince($0)) }
        let status = heartbeatStatus(elapsedSeconds: elapsedSeconds)

        return HStack(spacing: 10) {
            Circle()
                .fill(status.color)
                .frame(width: 11, height: 11)
                .scaleEffect(flashHighlight ? 1.45 : 1.0)
                .animation(.spring(response: 0.22, dampingFraction: 0.6), value: flashHighlight)

            Text(status.label)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(status.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func heartbeatStatus(elapsedSeconds: TimeInterval?) -> (label: String, color: Color) {
        if viewModel.isSignalStreamPaused {
            return ("Affichage en pause", .orange)
        }
        guard let elapsed = elapsedSeconds else {
            return ("En attente du 1er événement Bluetooth du tracker...", .orange)
        }
        if elapsed < 3.5 {
            return (String(format: "Signal actif — dernière trame il y a %.1f s", elapsed), .green)
        } else if elapsed < 10.0 {
            return (String(format: "Attente trame suivante (%.1f s écoulées)", elapsed), .yellow)
        } else {
            return (String(format: "Silence radio depuis %.0f s", elapsed), .red)
        }
    }

    private func telemetryGrid(stats: TrackerSignalSessionStats) -> some View {
        let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return LazyVGrid(columns: columns, spacing: 10) {
            SignalMetricTile(
                title: "Événements reçus",
                value: "\(stats.matchedEventCount)",
                subtitle: "Trames confirmées",
                accentColor: stats.matchedEventCount > 0 ? .green : .secondary
            )
            SignalMetricTile(
                title: "RSSI brut (dernier)",
                value: stats.latestRawRSSI.map { String(format: "%.0f dBm", $0) } ?? "—",
                subtitle: statsRangeSubtitle(stats: stats),
                accentColor: Self.colorForRSSI(stats.latestRawRSSI)
            )
            SignalMetricTile(
                title: "RSSI lissé (Kalman)",
                value: stats.latestSmoothedRSSI.map { String(format: "%.1f dBm", $0) } ?? "—",
                subtitle: stats.currentProximityZoneLabel ?? "Aucune mesure",
                accentColor: PulseFindTheme.ionCyan
            )
            SignalMetricTile(
                title: "Cadence d'émission",
                value: stats.latestIntervalSeconds.map { String(format: "%.2f s", $0) } ?? "—",
                subtitle: stats.averageIntervalSeconds.map { String(format: "Moyenne : %.2f s", $0) } ?? "Intervalle Δt",
                accentColor: .white
            )
        }
    }

    private func statsRangeSubtitle(stats: TrackerSignalSessionStats) -> String {
        guard let minR = stats.minRSSI, let maxR = stats.maxRSSI else {
            return "Min / Max"
        }
        return String(format: "Min %.0f • Max %.0f", minR, maxR)
    }

    private func liveRSSIMeter(stats: TrackerSignalSessionStats) -> some View {
        let rssi = stats.latestSmoothedRSSI ?? stats.latestRawRSSI
        let fraction: Double = {
            guard let rssi else { return 0.04 }
            return min(max((rssi - (-100.0)) / 68.0, 0.04), 1.0)
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Puissance du signal reçu")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.75))
                Spacer()
                Text(stats.currentProximityZoneLabel ?? "En attente...")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Self.colorForRSSI(rssi))
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(Self.colorForRSSI(rssi))
                        .frame(width: geo.size.width * fraction)
                        .animation(.easeOut(duration: 0.22), value: fraction)
                }
            }
            .frame(height: 12)
        }
    }

    // MARK: - CoreBluetooth Hardware & Filter Diagnostics Card

    private var bluetoothDiagnosticsCard: some View {
        let hw = viewModel.bleHardwareDiagnostics
        let stats = viewModel.signalSessionStats

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Diagnostic Antenne Bluetooth & Filtres", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Text(hw.isScanningActive ? "SCAN ACTIF" : "INACTIF")
                    .font(.caption2.monospaced().weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(hw.isScanningActive ? Color.green.opacity(0.22) : Color.red.opacity(0.22), in: Capsule())
                    .foregroundStyle(hw.isScanningActive ? .green : .red)
            }

            VStack(alignment: .leading, spacing: 4) {
                diagnosticLine("État CoreBluetooth", value: hw.bluetoothStateLabel)
                diagnosticLine("UUID connu du cache iOS", value: hw.isKnownToCoreBluetoothCache ? "Oui" : "Non")
                diagnosticLine("Trames BLE ambiantes captées", value: "\(stats.totalAmbientValidPacketsSeen)")
                diagnosticLine("Trames parasites filtrées (WHOOP, Mac…)", value: "\(stats.filteredAppleContinuityPackets)")
                diagnosticLine("Vos autres trackers appairés ignorés", value: "\(stats.ignoredOtherPairedTrackerPackets)")

                if !hw.systemConnectedPeripheralsSummary.isEmpty {
                    diagnosticLine(
                        "Connecté GATT système iOS",
                        value: hw.systemConnectedPeripheralsSummary.joined(separator: ", ")
                    )
                }
            }

            Divider()
                .overlay(Color.white.opacity(0.12))

            Toggle(
                isOn: Binding(
                    get: { viewModel.includeNearbyDiagnosticCandidates },
                    set: { viewModel.setDiagnosticCandidatesEnabled($0) }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mode diagnostic : afficher aussi les autres émetteurs proches (> -75 dBm)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Utile uniquement si votre tracker a fait tourner son adresse MAC Bluetooth.")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.62))
                }
            }
            .tint(.orange)
        }
        .padding(16)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private func diagnosticLine(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.68))
            Spacer()
            Text(value)
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - Chronological Post-Pairing Event Stream

    private var eventStreamSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Événements reçus suite à l'appairage (\(viewModel.receivedSignalEvents.count))")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
            }

            if viewModel.receivedSignalEvents.isEmpty {
                emptyEventsCard
            } else {
                Text("La dernière trame reçue affiche automatiquement son contenu global complet (touchez n'importe quelle trame pour la déplier/replier).")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.68))

                LazyVStack(spacing: 10) {
                    ForEach(Array(viewModel.receivedSignalEvents.enumerated()), id: \.element.id) { index, event in
                        let isExpanded = expandedEventIDs.contains(event.id) || (index == 0 && expandedEventIDs.isEmpty)
                        SignalEventRowCard(
                            event: event,
                            formattedTime: Self.timeFormatter.string(from: event.receivedAt),
                            rssiColor: Self.colorForRSSI(event.rawRSSI),
                            isFullContentExpanded: isExpanded,
                            onToggleFullContent: {
                                if expandedEventIDs.contains(event.id) {
                                    expandedEventIDs.remove(event.id)
                                } else {
                                    expandedEventIDs.insert(event.id)
                                }
                            },
                            onRebindTap: event.matchKind == .nearbyDiagnosticCandidate
                                ? { viewModel.rebindSelectedTrackerToCandidate(event) }
                                : nil
                        )
                    }
                }
            }
        }
    }

    private var emptyEventsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Aucun événement reçu de ce tracker pour l'instant", systemImage: "waveform.slash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)

            Text("Que vérifier si aucun événement n'apparaît après 10 secondes ?")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)

            VStack(alignment: .leading, spacing: 6) {
                Text("• Si le tracker UGREEN n'est pas enregistré dans l'app Localiser d'Apple, il se met en veille quelques minutes après son bip : appuyez une fois sur le bouton du tracker pour réveiller son émission.")
                Text("• Si le tracker a changé d'adresse MAC aléatoire (rotation toutes les ~15 min), activez l'interrupteur « Mode diagnostic » ci-dessus en approchant le tracker de l'iPhone pour voir son nouvel ID.")
                Text("• Vérifiez que le compteur « Trames BLE ambiantes captées » augmente bien ci-dessus (preuve que le Bluetooth iPhone scanne).")
            }
            .font(.caption)
            .foregroundStyle(Color.white.opacity(0.75))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private static func colorForRSSI(_ rssi: Double?) -> Color {
        guard let rssi else { return .secondary }
        if rssi > -50 { return .green }
        if rssi > -68 { return PulseFindTheme.ionCyan }
        if rssi > -82 { return .orange }
        return .red
    }
}

// MARK: - Subviews

private struct SignalMetricTile: View {
    let title: String
    let value: String
    let subtitle: String
    let accentColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.65))
                .lineLimit(1)

            Text(value)
                .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(accentColor)
                .lineLimit(1)

            Text(subtitle)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.58))
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct SignalEventRowCard: View {
    let event: TrackerSignalEvent
    let formattedTime: String
    let rssiColor: Color
    let isFullContentExpanded: Bool
    let onToggleFullContent: () -> Void
    let onRebindTap: (() -> Void)?

    private var isConfirmed: Bool {
        event.matchKind.isConfirmedPairedTracker
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onToggleFullContent) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(isConfirmed ? "#\(event.sequenceNumber)" : "DIAG #\(event.sequenceNumber)")
                            .font(.caption.monospaced().weight(.bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                isConfirmed ? Color.green.opacity(0.22) : Color.orange.opacity(0.22),
                                in: Capsule()
                            )
                            .foregroundStyle(isConfirmed ? .green : .orange)

                        Text(formattedTime)
                            .font(.caption.monospaced())
                            .foregroundStyle(Color.white.opacity(0.85))

                        if let dt = event.deltaSincePreviousSeconds {
                            Text(String(format: "+%.2f s", dt))
                                .font(.caption2.monospaced())
                                .foregroundStyle(Color.white.opacity(0.62))
                        }

                        Spacer()

                        Text(String(format: "%.0f dBm", event.rawRSSI))
                            .font(.subheadline.monospacedDigit().weight(.bold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(rssiColor.opacity(0.20), in: Capsule())
                            .foregroundStyle(rssiColor)

                        Image(systemName: isFullContentExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.white.opacity(0.65))
                    }

                    HStack(spacing: 6) {
                        Image(systemName: isConfirmed ? "checkmark.seal.fill" : "questionmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(isConfirmed ? .green : .orange)

                        Text("\(event.matchKind.badgeTitle) (\(event.shortID))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isConfirmed ? .white : .orange)

                        Spacer()

                        Text(String(format: "Lissé %.1f dBm", event.smoothedRSSI))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.68))
                    }

                    Text("\(event.frameDescription) • \(event.proximityZoneLabel)")
                        .font(.caption)
                        .foregroundStyle(PulseFindTheme.ionCyan)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isFullContentExpanded {
                Divider()
                    .overlay(Color.white.opacity(0.14))

                FullBLEFrameContentView(inspected: event.inspectedFrame)
            }

            if let onRebindTap {
                Button(action: onRebindTap) {
                    Label("Associer ce nouvel ID (\(event.shortID)) à ce tracker", systemImage: "link.badge.plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.22), in: Capsule())
                        .foregroundStyle(.orange)
                }
                .padding(.top, 2)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isConfirmed ? Color.white.opacity(0.06) : Color.orange.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isConfirmed ? Color.white.opacity(isFullContentExpanded ? 0.35 : 0.11) : Color.orange.opacity(0.35),
                    lineWidth: isFullContentExpanded ? 1.4 : 1
                )
        )
    }
}
