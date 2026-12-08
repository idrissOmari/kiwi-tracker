import ARKit
import Foundation
import simd

/// Thread-safe box storing the latest initialized 6DoF camera transform throttled to <= 15 Hz.
public actor LatestCameraPoseStore {
    private var latestTransform: simd_float4x4?

    public init() {}

    public func update(_ transform: simd_float4x4) {
        latestTransform = transform
    }

    public func read() -> simd_float4x4? {
        latestTransform
    }

    public func reset() {
        latestTransform = nil
    }
}

/// Manages `ARWorldTrackingConfiguration` and publishes 15 Hz 6DoF poses once ARKit tracking is initialized.
@MainActor
public final class ARKitPoseProvider: NSObject {
    public let session = ARSession()
    public let poseStore = LatestCameraPoseStore()

    private let minimumSampleInterval: TimeInterval = 1.0 / 15.0
    private var lastSampleTimestamp: TimeInterval = 0
    private var poseContinuation: AsyncStream<simd_float4x4>.Continuation?

    public var isWorldTrackingSupported: Bool {
        ARWorldTrackingConfiguration.isSupported
    }

    public override init() {
        super.init()
        session.delegate = self
    }

    public func startWorldTracking(resetAnchors: Bool = false) {
        if resetAnchors {
            lastSampleTimestamp = 0
            Task {
                await poseStore.reset()
            }
        }
        guard ARWorldTrackingConfiguration.isSupported else { return }
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravity
        configuration.planeDetection = [.horizontal]
        let options: ARSession.RunOptions = resetAnchors ? [.resetTracking, .removeExistingAnchors] : []
        session.run(configuration, options: options)
    }

    /// Streams real-time 6DoF camera transforms at up to 15 Hz so the compass arrow rotates smoothly as the user turns.
    public func poseStream() -> AsyncStream<simd_float4x4> {
        AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            self.poseContinuation?.finish()
            self.poseContinuation = continuation

            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.poseContinuation = nil
                }
            }
        }
    }

    public func pause() {
        poseContinuation?.finish()
        poseContinuation = nil
        session.pause()
    }
}

extension ARKitPoseProvider: ARSessionDelegate {
    nonisolated public func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Ignore uninitialized startup frames so we never anchor particles onto a dummy (0,0,0) pose
        switch frame.camera.trackingState {
        case .notAvailable, .limited(.initializing):
            return
        default:
            break
        }

        let timestamp = frame.timestamp
        let transform = frame.camera.transform

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard (timestamp - self.lastSampleTimestamp) >= self.minimumSampleInterval else { return }
            self.lastSampleTimestamp = timestamp
            await self.poseStore.update(transform)
            self.poseContinuation?.yield(transform)
        }
    }
}
