import ARKit
import RealityKit
import SpatialRadarCore
import SwiftUI
import simd

/// Passive RealityKit camera-anchored 3D arrow renderer.
/// Strictly respects the Calibration Walk guard-rail: hidden whenever `guidanceState` is not `.tracking`.
@MainActor
public struct RealityKitArrowView: UIViewRepresentable {
    public let session: ARSession
    public let guidanceState: RadarGuidanceState
    public let isCloseRangeEmerald: Bool

    public init(
        session: ARSession,
        guidanceState: RadarGuidanceState,
        isCloseRangeEmerald: Bool
    ) {
        self.session = session
        self.guidanceState = guidanceState
        self.isCloseRangeEmerald = isCloseRangeEmerald
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        arView.session = session
        arView.renderOptions.insert(.disableMotionBlur)

        let cameraAnchor = AnchorEntity(.camera)
        let arrowRig = context.coordinator.buildArrowEntity()
        // Placed 45 cm in front of the camera lens, slightly below center as in Apple Find My
        arrowRig.position = simd_float3(0, -0.08, -0.45)
        arrowRig.isEnabled = false
        cameraAnchor.addChild(arrowRig)
        arView.scene.addAnchor(cameraAnchor)

        context.coordinator.arrowRig = arrowRig
        return arView
    }

    public func updateUIView(_ uiView: ARView, context: Context) {
        context.coordinator.updateArrow(
            guidanceState: guidanceState,
            isCloseRangeEmerald: isCloseRangeEmerald
        )
    }

    @MainActor
    public final class Coordinator {
        fileprivate var arrowRig: Entity?
        private var shaftModel: ModelEntity?
        private var tipModel: ModelEntity?
        private var lastEmeraldState: Bool?

        func buildArrowEntity() -> Entity {
            let root = Entity()
            let initialMaterial = makeMetallicMaterial(isEmerald: false)

            // Arrow oriented along forward camera gaze (0, 0, -1)
            let shaftMesh = MeshResource.generateBox(
                width: 0.018,
                height: 0.018,
                depth: 0.11,
                cornerRadius: 0.006
            )
            let shaft = ModelEntity(mesh: shaftMesh, materials: [initialMaterial])
            shaft.position = simd_float3(0, 0, 0.025)

            // Tip pyramid/box tapered forward at -Z
            let headMesh = MeshResource.generateBox(
                width: 0.048,
                height: 0.022,
                depth: 0.052,
                cornerRadius: 0.008
            )
            let tip = ModelEntity(mesh: headMesh, materials: [initialMaterial])
            tip.position = simd_float3(0, 0, -0.055)

            root.addChild(shaft)
            root.addChild(tip)
            self.shaftModel = shaft
            self.tipModel = tip
            return root
        }

        func updateArrow(guidanceState: RadarGuidanceState, isCloseRangeEmerald: Bool) {
            guard let arrowRig else { return }

            // Guard-rail: NEVER render a directional 3D arrow outside `.tracking`
            guard case let .tracking(directionInCameraSpace, _, _, _) = guidanceState else {
                arrowRig.isEnabled = false
                return
            }

            arrowRig.isEnabled = true

            if lastEmeraldState != isCloseRangeEmerald {
                lastEmeraldState = isCloseRangeEmerald
                let material = makeMetallicMaterial(isEmerald: isCloseRangeEmerald)
                shaftModel?.model?.materials = [material]
                tipModel?.model?.materials = [material]
            }

            let safeDirection = simd_length(directionInCameraSpace) > 0.001
                ? simd_normalize(directionInCameraSpace)
                : simd_float3(0, 0, -1)
            let targetRotation = simd_quatf(from: simd_float3(0, 0, -1), to: safeDirection)
            arrowRig.transform.rotation = simd_slerp(arrowRig.transform.rotation, targetRotation, 0.20)
        }

        private func makeMetallicMaterial(isEmerald: Bool) -> SimpleMaterial {
            let color: UIColor = isEmerald
                ? UIColor(red: 0.06, green: 0.73, blue: 0.51, alpha: 1.0) // #10B981 Emerald
                : UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0) // #38BDF8 Ion Cyan
            return SimpleMaterial(color: color, roughness: 0.22, isMetallic: true)
        }
    }
}
