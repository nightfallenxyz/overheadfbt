import OverheadCore
import SwiftUI

/// The rectangle an aspect-fitted camera image occupies inside a view.
func fittedRect(aspect: CGFloat, in size: CGSize) -> CGRect {
    var w = size.width, h = w / aspect
    if h > size.height { h = size.height; w = h * aspect }
    return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
}

func screenPoint(_ p: SIMD2<Float>, in rect: CGRect) -> CGPoint {
    CGPoint(x: rect.minX + CGFloat(p.x) * rect.width, y: rect.minY + CGFloat(p.y) * rect.height)
}

func confidenceColor(_ c: Float) -> Color { c > 0.6 ? .green : (c > 0.35 ? .yellow : .orange) }

struct SkeletonOverlay: View {
    let skeleton: Skeleton

    var body: some View {
        Canvas { context, size in
            let rect = fittedRect(aspect: 9.0 / 16.0, in: size)
            for (a, b) in skeletonBones {
                guard let p = skeleton.joints[a]?.position2D, let q = skeleton.joints[b]?.position2D else { continue }
                var path = Path()
                path.move(to: screenPoint(p, in: rect))
                path.addLine(to: screenPoint(q, in: rect))
                let c = min(skeleton.joints[a]?.confidence ?? 0, skeleton.joints[b]?.confidence ?? 0)
                context.stroke(path, with: .color(confidenceColor(c)), lineWidth: 3)
            }
            for joint in skeleton.joints.values {
                guard let p = joint.position2D else { continue }
                let c = screenPoint(p, in: rect)
                let dot = Path(ellipseIn: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
                if joint.isPredicted || !joint.isTracked {
                    // Occluded or predicted joints are drawn hollow.
                    context.stroke(dot, with: .color(.red), lineWidth: 2)
                } else {
                    context.fill(dot, with: .color(confidenceColor(joint.confidence)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
