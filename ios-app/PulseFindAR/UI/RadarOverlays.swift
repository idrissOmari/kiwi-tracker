import SpatialRadarCore
import SwiftUI
import UIKit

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
            return "En attente d'une trame Bluetooth à portée..."
        }
        return String(format: "Signal radio capté (%.0f dBm) — déplacez-vous en arc", rssi)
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

            Text("Approchez-vous de la zone GPS : bascule Bluetooth automatique dès réception du signal (> -85 dBm).")
                .font(.subheadline)
                .foregroundStyle(Color.white.opacity(0.76))
                .multilineTextAlignment(.center)

            Button(action: onImportTap) {
                Label("Mettre à jour la position depuis Plans", systemImage: "map")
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

/// Immediate-proximity calibration sheet (> -45 dBm, >= 5 samples, >= 10 dBm isolation).
public struct ProximityEnrollmentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable public var viewModel: RadarSessionViewModel
    @State private var labelInput: String = ""

    public init(viewModel: RadarSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 22) {
                Text("Collez votre tracker UGREEN contre le haut de l'iPhone (< 10 cm) pour isoler sa signature Apple Find My (0x004C).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                TextField("Nom du tracker (ex. Clés Appartement)", text: $labelInput)
                    .textFieldStyle(.roundedBorder)

                statusCard

                Spacer()

                Button {
                    viewModel.startProximityEnrollment(label: labelInput)
                } label: {
                    Text("Relancer la détection de proximité")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .navigationTitle("Calibrer un tracker")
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
                labelInput = viewModel.enrolledFingerprint.label
                viewModel.startProximityEnrollment(label: labelInput)
            }
            .onChange(of: viewModel.enrollmentStatus) { _, newValue in
                if case .enrolled = newValue {
                    dismiss()
                }
            }
        }
    }

    @ViewBuilder
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch viewModel.enrollmentStatus {
            case let .waitingForCloseProximity(strongestRSSI):
                Label("Approchez davantage le tracker (> -45 dBm requis)", systemImage: "wave.3.right")
                    .font(.subheadline.weight(.semibold))
                if let rssi = strongestRSSI {
                    Text(String(format: "Émetteur le plus proche : %.0f dBm", rssi))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            case let .collecting(_, count, required, averageRSSI):
                Label("Verrouillage de l'empreinte radio (\(count)/\(required))", systemImage: "checkmark.shield")
                    .font(.subheadline.weight(.semibold))
                ProgressView(value: Double(count), total: Double(required))
                Text(String(format: "Puissance mesurée : %.0f dBm", averageRSSI))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            case .ambiguousMultipleStrongEmitters:
                Label("Plusieurs émetteurs BLE très proches détectés", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.subheadline.weight(.semibold))
                Text("Éloignez momentanément les autres accessoires Bluetooth de plus de 50 cm.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case let .enrolled(fingerprint):
                Label("Tracker « \(fingerprint.label) » verrouillé", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Sheet for importing last known GPS coordinates shared from Apple Find My / Apple Maps.
public struct CoordinateImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable public var viewModel: RadarSessionViewModel
    @State private var rawCoordinateInput: String = ""

    public init(viewModel: RadarSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Dans Localiser, touchez « Itinéraire » vers Plans puis partagez ou copiez le lien ici pour activer le guidage boussole longue distance (> 25 m).")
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

                    if viewModel.targetCoordinate != nil {
                        Button(role: .destructive) {
                            viewModel.clearImportedCoordinate()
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
                    if viewModel.importSharedCoordinate(rawCoordinateInput) {
                        dismiss()
                    }
                } label: {
                    Text("Activer le guidage GPS")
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
