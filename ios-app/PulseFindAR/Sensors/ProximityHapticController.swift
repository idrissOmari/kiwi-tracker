import CoreHaptics
import Foundation
import SpatialRadarCore

/// Drives warm/cold tactile pulses via `CHHapticEngine` modulated by `HapticPulseProfile`.
@MainActor
public final class ProximityHapticController {
    private var engine: CHHapticEngine?
    private var pulseLoopTask: Task<Void, Never>?
    private var currentProfile: HapticPulseProfile?

    public init() {
        prepareEngineIfSupported()
    }

    public func update(with profile: HapticPulseProfile?) {
        currentProfile = profile
        guard profile != nil else {
            stop()
            return
        }
        if pulseLoopTask == nil {
            startPulseLoop()
        }
    }

    public func stop() {
        pulseLoopTask?.cancel()
        pulseLoopTask = nil
        currentProfile = nil
    }

    private func prepareEngineIfSupported() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let hapticEngine = try CHHapticEngine()
            hapticEngine.isAutoShutdownEnabled = true
            hapticEngine.resetHandler = { [weak self] in
                try? self?.engine?.start()
            }
            try hapticEngine.start()
            self.engine = hapticEngine
        } catch {
            self.engine = nil
        }
    }

    private func startPulseLoop() {
        pulseLoopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let profile = self.currentProfile else { break }
                self.fireSingleTransient(intensity: profile.intensity, sharpness: profile.sharpness)
                let delayNanoseconds = UInt64(max(profile.intervalSeconds, 0.12) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
        }
    }

    private func fireSingleTransient(intensity: Float, sharpness: Float) {
        guard let engine else { return }
        let intensityParam = CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity)
        let sharpnessParam = CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [intensityParam, sharpnessParam],
            relativeTime: 0
        )
        do {
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            try? engine.start()
        }
    }
}
