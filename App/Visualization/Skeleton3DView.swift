import OverheadCore
import SceneKit
import simd
import SwiftUI

enum SkeletonViewpoint: String, CaseIterable, Identifiable {
    case free = "3D", top = "Top", side = "Side", front = "Front"
    var id: String { rawValue }
}

/// The estimated skeleton in bed space. Drag to rotate, pinch to zoom, two fingers to pan.
struct Skeleton3DView: View {
    let skeleton: Skeleton
    let bedSize: CGSize
    @State private var viewpoint = SkeletonViewpoint.free

    var body: some View {
        VStack(spacing: 4) {
            Picker("View", selection: $viewpoint) {
                ForEach(SkeletonViewpoint.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            SceneContainer(skeleton: skeleton, bedSize: bedSize, viewpoint: viewpoint)
        }
    }
}

private struct SceneContainer: UIViewRepresentable {
    let skeleton: Skeleton
    let bedSize: CGSize
    let viewpoint: SkeletonViewpoint

    final class Coordinator {
        let scene = SCNScene()
        let camera = SCNNode()
        let bed = SCNNode()
        var joints: [JointName: SCNNode] = [:]
        var bones: [SCNNode] = []
        var viewpoint: SkeletonViewpoint?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let c = context.coordinator
        c.camera.camera = SCNCamera()
        c.scene.rootNode.addChildNode(c.camera)
        c.scene.rootNode.addChildNode(c.bed)
        for n in JointName.allCases {
            let sphere = SCNSphere(radius: n == .head ? 0.09 : 0.035)
            sphere.firstMaterial = material(.green)
            let node = SCNNode(geometry: sphere)
            c.joints[n] = node
            c.scene.rootNode.addChildNode(node)
        }
        for _ in skeletonBones {
            let cylinder = SCNCylinder(radius: 0.016, height: 1)
            cylinder.firstMaterial = material(.white)
            let node = SCNNode(geometry: cylinder)
            c.bones.append(node)
            c.scene.rootNode.addChildNode(node)
        }
        let view = SCNView()
        view.scene = c.scene
        view.pointOfView = c.camera
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.backgroundColor = .black
        return view
    }

    private func material(_ color: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = color
        return m
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        let plane = SCNBox(width: bedSize.width, height: 0.02, length: bedSize.height, chamferRadius: 0.02)
        plane.firstMaterial = material(UIColor(white: 0.25, alpha: 0.8))
        c.bed.geometry = plane
        c.bed.position = SCNVector3(0, -0.02, 0)

        if c.viewpoint != viewpoint {
            c.viewpoint = viewpoint
            let position: SCNVector3
            switch viewpoint {
            case .free: position = SCNVector3(1.9, 1.7, 2.0)
            case .top: position = SCNVector3(0, 3.2, 0.001)
            case .side: position = SCNVector3(3.0, 0.3, 0)
            case .front: position = SCNVector3(0, 0.5, 3.0)
            }
            c.camera.position = position
            c.camera.look(at: SCNVector3(0, 0.1, 0), up: viewpoint == .top ? SCNVector3(0, 0, -1) : SCNVector3(0, 1, 0),
                          localFront: SCNVector3(0, 0, -1))
            view.pointOfView = c.camera
        }

        for (name, node) in c.joints {
            if let p = skeleton.point(name) {
                node.isHidden = false
                node.simdPosition = p
                node.opacity = skeleton.joints[name]?.isPredicted == true ? 0.35 : 1
            } else {
                node.isHidden = true
            }
        }
        for (i, (a, b)) in skeletonBones.enumerated() {
            let node = c.bones[i]
            guard let p = skeleton.point(a), let q = skeleton.point(b), simd_distance(p, q) > 0.001 else {
                node.isHidden = true
                continue
            }
            node.isHidden = false
            node.simdPosition = (p + q) / 2
            node.simdScale = [1, simd_distance(p, q), 1]
            let d = simd_normalize(q - p)
            node.simdOrientation = d.y < -0.999 ? simd_quatf(angle: .pi, axis: [1, 0, 0]) : simd_quatf(from: [0, 1, 0], to: d)
        }
    }
}
