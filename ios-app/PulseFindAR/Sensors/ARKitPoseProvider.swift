import ARKit
import Foundation
import simd

/// Thread-safe box storing the latest 6DoF camera transform throttled to <= 15 Hz.
public actor LatestCameraPoseStore {
    private var latestTransform: simd_float4x4 = matrix_identity_float4x4

    public init() {}

    public func update(_ transform: simd_float4x4) {
        latestTransform = transform
    }

    public func read() -> simd_float4x4 {
        latestTransform
    }
}

/// Manages `ARWorldTrackingConfiguration` and throttles 60 FPS camera callbacks down to 15 Hz max.
@MainActor
public final class ARKitPoseProvider: NSObject {
    public let session = ARSession()
    public let poseStore = LatestCameraPoseStore()

    private let minimumSampleInterval: TimeInterval = 1.0 / 15.0
    private var lastSampleTimestamp: TimeInterval = 0

    public override init() {
        super.init()
        session.delegate = self
    }

    public func startWorldTracking(resetAnchors: Bool = false) {
        guard ARWorldTrackingConfiguration.isSupported else { return }
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravity
        configuration.planeDetection = [.horizontal]
        let options: ARSession.RunOptions = resetAnchors ? [.resetTracking, .removeExistingAnchors] : []
        session.run(configuration, options: options)
    }

    public func pause() {
        session.pause()
    }
}

extension ARKitPoseProvider: ARSessionDelegate {
    nonisolated public func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let timestamp = frame.timestamp
        let transform = frame.camera.transform

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard (timestamp - self.lastSampleTimestamp) >= self.minimumSampleInterval else { return }
            self.lastSampleTimestamp = timestamp
            await self.poseStore.update(transform)
        }
    }
}
