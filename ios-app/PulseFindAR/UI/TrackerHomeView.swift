import SpatialRadarCore
import SwiftUI

private struct IdentifiedSheetID: Identifiable {
    let id: UUID
}

/// Step 1 & Step 2 Home Screen:
/// 1. Pair one or more UGREEN trackers (showing live tracker IDs & ignoring already-paired trackers)
/// 2. Select a tracker from the list (or inspect its full technical details via ⓘ)
/// 3. Tap "Localiser" to open the AR camera & 3D guiding arrow
public struct TrackerHomeView: View {
    @Bindable public var viewModel: RadarSessionViewModel
    @State private var isShowingPairingSheet = false
    @State private var detailSheetTarget: IdentifiedSheetID?
    @State private var trackerForCoordinateSheet: TrackerFingerprint?
    @State private var trackerToRename: TrackerFingerprint?

    public init(viewModel: RadarSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                PulseFindTheme.homeBackground
                    .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        workflowStepsBanner

                        if viewModel.trackers.isEmpty {
                            emptyStateCard
                        } else {
                            pairedTrackersSection
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 140)
                }
            }
            .navigationTitle("Mes Trackers")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingPairingSheet = true
                    } label: {
                        Label("Appairer", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let selected = viewModel.selectedTracker {
                    bottomLocateBar(for: selected)
                }
            }
            .sheet(isPresented: $isShowingPairingSheet) {
                ProximityEnrollmentSheet(viewModel: viewModel)
                    .presentationDetents([.large])
            }
            .sheet(item: $detailSheetTarget) { item in
                TrackerDetailSheet(viewModel: viewModel, trackerID: item.id)
                    .presentationDetents([.large])
            }
            .sheet(item: $trackerForCoordinateSheet) { tracker in
                CoordinateImportSheet(viewModel: viewModel, tracker: tracker)
                    .presentationDetents([.medium])
            }
            .sheet(item: $trackerToRename) { tracker in
                TrackerRenameSheet(viewModel: viewModel, tracker: tracker)
                    .presentationDetents([.medium])
            }
        }
        .preferredColorScheme(.dark)
    }

    private var workflowStepsBanner: some View {
        let hasTrackers = !viewModel.trackers.isEmpty
        return HStack(spacing: 8) {
            stepBadge(number: "1", title: "Appairer", isActive: !hasTrackers, isCompleted: hasTrackers)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            stepBadge(number: "2", title: "Choisir", isActive: hasTrackers, isCompleted: false)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            stepBadge(number: "3", title: "Localiser", isActive: hasTrackers, isCompleted: false)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func stepBadge(number: String, title: String, isActive: Bool, isCompleted: Bool) -> some View {
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(
                        isCompleted
                            ? Color.green
                            : (isActive ? PulseFindTheme.ionCyan : Color.white.opacity(0.14))
                    )
                    .frame(width: 22, height: 22)
                if isCompleted {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.black)
                } else {
                    Text(number)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isActive ? .black : .white)
                }
            }
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isActive || isCompleted ? .white : .secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyStateCard: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(PulseFindTheme.ionCyan.opacity(0.15))
                    .frame(width: 88, height: 88)
                Image(systemName: "sensor.tag.radiowaves.forward.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(PulseFindTheme.ionCyan)
            }
            .padding(.top, 8)

            VStack(spacing: 8) {
                Text("Aucun tracker appairé")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)

                Text("Appairez vos trackers UGREEN un par un au contact direct (< 5 cm). Chaque tracker affiche son identifiant unique et les trackers déjà appairés sont automatiquement ignorés.")
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .multilineTextAlignment(.center)
            }

            Button {
                isShowingPairingSheet = true
            } label: {
                Label("Appairer un premier tracker", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        PulseFindTheme.ionCyan,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .foregroundStyle(.black)
            }

            Button {
                viewModel.beginDemoLocalization()
            } label: {
                Label("Tester le guidage flèche 3D en mode démo", systemImage: "waveform.path.ecg")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.70))
                    .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private var pairedTrackersSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Touchez un tracker pour le sélectionner (\(viewModel.trackers.count))")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.white.opacity(0.72))

            ForEach(viewModel.trackers) { tracker in
                trackerRowCard(tracker)
            }

            Button {
                isShowingPairingSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                    Text("Appairer un autre tracker UGREEN")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .padding(16)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                )
                .foregroundStyle(PulseFindTheme.ionCyan)
            }
            .padding(.top, 4)
        }
    }

    private func trackerRowCard(_ tracker: TrackerFingerprint) -> some View {
        let isSelected = viewModel.selectedTracker?.id == tracker.id
        let accent = PulseFindTheme.ionCyan

        return HStack(spacing: 10) {
            Button {
                viewModel.selectTracker(tracker.id)
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(isSelected ? accent.opacity(0.22) : Color.white.opacity(0.08))
                            .frame(width: 50, height: 50)
                        Image(systemName: tracker.iconName)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(isSelected ? accent : .white)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(tracker.label)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        HStack(spacing: 8) {
                            Text(tracker.shortHardwareID)
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(Color.white.opacity(0.78))

                            if tracker.targetCoordinate != nil {
                                Label("GPS", systemImage: "location.fill")
                                    .font(.caption)
                                    .foregroundStyle(accent)
                            }
                        }
                    }

                    Spacer()

                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(isSelected ? accent : Color.white.opacity(0.28))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Direct 1-tap button to open full tracker details
            Button {
                detailSheetTarget = IdentifiedSheetID(id: tracker.id)
            } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .foregroundStyle(Color.white.opacity(0.75))
                    .frame(width: 34, height: 36)
            }
            .accessibilityLabel("Détails du tracker \(tracker.label)")

            Menu {
                Button {
                    detailSheetTarget = IdentifiedSheetID(id: tracker.id)
                } label: {
                    Label("Voir les détails & identifiant", systemImage: "info.circle")
                }

                Button {
                    trackerToRename = tracker
                } label: {
                    Label("Renommer / Icône", systemImage: "pencil")
                }

                Button {
                    viewModel.selectTracker(tracker.id)
                    trackerForCoordinateSheet = tracker
                } label: {
                    Label("Position GPS externe (> 25 m)", systemImage: "map")
                }

                Divider()

                Button(role: .destructive) {
                    viewModel.deleteTracker(tracker.id)
                } label: {
                    Label("Supprimer ce tracker", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(Color.white.opacity(0.65))
                    .frame(width: 34, height: 36)
            }
        }
        .padding(16)
        .background(
            isSelected ? accent.opacity(0.11) : Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(isSelected ? accent : Color.white.opacity(0.10), lineWidth: isSelected ? 1.8 : 1)
        )
    }

    private func bottomLocateBar(for tracker: TrackerFingerprint) -> some View {
        VStack(spacing: 10) {
            HStack {
                Label("\(tracker.label) (\(tracker.shortHardwareID))", systemImage: tracker.iconName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .lineLimit(1)

                Spacer()

                Button {
                    detailSheetTarget = IdentifiedSheetID(id: tracker.id)
                } label: {
                    Label("Détails", systemImage: "info.circle")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .foregroundStyle(.white)
                }
            }

            Button {
                viewModel.beginLocatingSelectedTracker()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "location.viewfinder")
                        .font(.title3.weight(.bold))
                    Text("Localiser « \(tracker.label) »")
                        .font(.headline)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    PulseFindTheme.emerald,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
    }
}
