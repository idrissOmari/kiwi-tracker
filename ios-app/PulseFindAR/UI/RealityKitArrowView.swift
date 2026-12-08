import ARKit
import RealityKit
import SwiftUI

/// Live ARKit camera backdrop view (`ARView`).
/// The directional guidance is rendered as a crisp 360° Compass Arrow HUD (`CompassArrowDialView`)
/// instead of a foreshortened 3D box ("tag") floating in front of the lens.
@MainActor
public struct RealityKitArrowView: UIViewRepresentable {
    public let session: ARSession

    public init(session: ARSession) {
        self.session = session
    }

    public func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        arView.session = session
        arView.renderOptions.insert(.disableMotionBlur)
        return arView
    }

    public func updateUIView(_ uiView: ARView, context: Context) {}
}
