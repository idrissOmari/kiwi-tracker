import ARKit
import RealityKit
import SpatialRadarCore
import SwiftUI
import simd

/// Passive RealityKit camera-anchored 3D arrow renderer.
/// Strictly respects the Calibration Walk guard-rail: hidden whenever `guidanceState` is not `.tracking`.
@MainActor
public struct RealityKitArrowView: UIViewRepresentable {
    private enum ArrowGeometry {
        /// Placed 45 cm in front of the camera lens, slightly below center as in Apple Find My.
        static let cameraRelativeOffset = simd_float3(0, -0.08, -0.45)
        static let forwardGazeAxis = simd_float3(0, 0, -1)
        static let minimumDirectionLength: Float = 0.001
        static let rotationSmoothingFactor: Float = 0.20
        static let metallicRoughness: Float = 0.22

        static let shaftSize = simd_float3(0.018, 0.018, 0.11)
        static let shaftCornerRadius: Float = 0.006
        static let shaftPosition = simd_float3(0, 0, 0.025)

        static let tipSize = simd_float3(0.048, 0.022, 0.052)
        static let tipCornerRadius: Float = 0.008
        static let tipPosition = simd_float3(0, 0, -0.055)
    }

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
        arrowRig.position = ArrowGeometry.cameraRelativeOffset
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

    // MARK: - Coordinator

    @MainActor
    public final class Coordinator {
        fileprivate var arrowRig: Entity?
        private var shaftModel: ModelEntity?
        private var tipModel: ModelEntity?
        private var lastEmeraldState: Bool?

        func buildArrowEntity() -> Entity {
            let root = Entity()
            let initialMaterial = makeMetallicMaterial(isEmerald: false)

            let shaftMesh = MeshResource.generateBox(
                width: ArrowGeometry.shaftSize.x,
                height: ArrowGeometry.shaftSize.y,
                depth: ArrowGeometry.shaftSize.z,
                cornerRadius: ArrowGeometry.shaftCornerRadius
            )
            let shaft = ModelEntity(mesh: shaftMesh, materials: [initialMaterial])
            shaft.position = ArrowGeometry.shaftPosition

            let tipMesh = MeshResource.generateBox(
                width: ArrowGeometry.tipSize.x,
                height: ArrowGeometry.tipSize.y,
                depth: ArrowGeometry.tipSize.z,
                cornerRadius: ArrowGeometry.tipCornerRadius
            )
            let tip = ModelEntity(mesh: tipMesh, materials: [initialMaterial])
            tip.position = ArrowGeometry.tipPosition

            root.addChild(shaft)
            root.addChild(tip)
            self.shaftModel = shaft
            self.tipModel = tip
            return root
        }

        func updateArrow(guidanceState: RadarGuidanceState, isCloseRangeEmerald: Bool) {
            guard let arrowRig else { return }

            // Guard-rail: never render a directional 3D arrow outside `.tracking`
            guard case let .tracking(directionInCameraSpace, _, _, _) = guidanceState else {
                arrowRig.isEnabled = false
                return
            }

            arrowRig.isEnabled = true
            updateMaterialIfNeeded(isCloseRangeEmerald: isCloseRangeEmerald)

            let normalizedDirection = simd_length(directionInCameraSpace) > ArrowGeometry.minimumDirectionLength
                ? simd_normalize(directionInCameraSpace)
                : ArrowGeometry.forwardGazeAxis
            let targetRotation = simd_quatf(from: ArrowGeometry.forwardGazeAxis, to: normalizedDirection)
            arrowRig.transform.rotation = simd_slerp(
                arrowRig.transform.rotation,
                targetRotation,
                ArrowGeometry.rotationSmoothingFactor
            )
        }

        private func updateMaterialIfNeeded(isCloseRangeEmerald: Bool) {
            guard lastEmeraldState != isCloseRangeEmerald else { return }
            lastEmeraldState = isCloseRangeEmerald
            let material = makeMetallicMaterial(isEmerald: isCloseRangeEmerald)
            shaftModel?.model?.materials = [material]
            tipModel?.model?.materials = [material]
        }

        private func makeMetallicMaterial(isEmerald: Bool) -> SimpleMaterial {
            let baseColor = isEmerald ? PulseFindTheme.emeraldUIColor : PulseFindTheme.ionCyanUIColor
            return SimpleMaterial(
                color: baseColor,
                roughness: .float(ArrowGeometry.metallicRoughness),
                isMetallic: true
            )
        }
    }
}
