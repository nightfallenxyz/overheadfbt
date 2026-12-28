import CoreImage
import CoreMedia
import Foundation
import ImageIO
import OverheadCore
import Vision
import simd

/// Apple Vision 2D body pose, plus the 3D request as a height hint.
final class PoseEstimator {
    private let request2D = VNDetectHumanBodyPoseRequest()
    private let request3D = VNDetectHumanBodyPose3DRequest()

    /// Rotates the frame so the calibrated head end is at the top; Vision is most reliable upright.
    static func orientation(headDirection d: SIMD2<Float>) -> CGImagePropertyOrientation {
        if abs(d.y) >= abs(d.x) { return d.y <= 0 ? .up : .down }
        return d.x < 0 ? .right : .left
    }

    /// Maps a point in the rotated image (top-left origin) back to the camera buffer.
    private static func toBuffer(_ p: SIMD2<Float>, _ o: CGImagePropertyOrientation) -> SIMD2<Float> {
        switch o {
        case .down: return [1 - p.x, 1 - p.y]
        case .right: return [p.y, 1 - p.x]
        case .left: return [1 - p.y, p.x]
        default: return p
        }
    }

    /// - Parameters:
    ///   - crop: only this part of the frame is analysed, so the person is larger to the model.
    ///   - enhance: brighten and remove colour first, for dim or strongly tinted light.
    ///   - previous: where the hips were, so the same person is followed.
    func detect2D(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, lowerBody: Bool = false,
                  crop: CropRegion = .full, enhance: Bool = false, previous: SIMD2<Float>? = nil) -> [JointName: Observation2D] {
        var image = CIImage(cvPixelBuffer: buffer)
        let width = image.extent.width, height = image.extent.height
        if crop != .full {
            let rect = CGRect(x: CGFloat(crop.origin.x) * width, y: CGFloat(1 - crop.origin.y - crop.size.y) * height,
                              width: CGFloat(crop.size.x) * width, height: CGFloat(crop.size.y) * height)
            image = image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        }
        if enhance {
            // Brightest channel as grey, so a red-lit room keeps its detail, then lift the shadows.
            image = image.applyingFilter("CIMaximumComponent")
                .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.55])
        }
        func inFrame(_ p: CGPoint) -> SIMD2<Float> {
            crop.toFrame(Self.toBuffer([Float(p.x), Float(1 - p.y)], orientation))
        }
        func rank(_ body: VNHumanBodyPoseObservation) -> Float {
            var value = Self.score(body, lowerBody)
            if let previous, let root = try? body.recognizedPoint(.root), root.confidence > 0.1 {
                value -= 4 * simd_distance(inFrame(root.location), previous)
            }
            return value
        }
        let handler = VNImageRequestHandler(ciImage: image, orientation: orientation)
        guard (try? handler.perform([request2D])) != nil,
              // With several people in view, lower-body mode picks the one whose legs are clearest.
              let body = request2D.results?.max(by: { rank($0) < rank($1) }),
              let points = try? body.recognizedPoints(.all) else { return [:] }

        func observation(_ name: VNHumanBodyPoseObservation.JointName) -> Observation2D? {
            guard let p = points[name], p.confidence > 0.1 else { return nil }
            return Observation2D(inFrame(p.location), p.confidence)
        }
        let map: [JointName: VNHumanBodyPoseObservation.JointName] = [
            .neck: .neck, .pelvis: .root,
            .leftShoulder: .leftShoulder, .rightShoulder: .rightShoulder,
            .leftElbow: .leftElbow, .rightElbow: .rightElbow,
            .leftWrist: .leftWrist, .rightWrist: .rightWrist,
            .leftHip: .leftHip, .rightHip: .rightHip,
            .leftKnee: .leftKnee, .rightKnee: .rightKnee,
            .leftAnkle: .leftAnkle, .rightAnkle: .rightAnkle
        ]
        var result: [JointName: Observation2D] = [:]
        for (ours, theirs) in map { if let o = observation(theirs) { result[ours] = o } }

        let face = [.nose, .leftEye, .rightEye, .leftEar, .rightEar].compactMap { (n: VNHumanBodyPoseObservation.JointName) in observation(n) }
        if !face.isEmpty {
            let sum = face.reduce(SIMD2<Float>.zero) { $0 + $1.point }
            result[.head] = Observation2D(sum / Float(face.count), face.map(\.confidence).max() ?? 0)
        }
        return result
    }

    private static func score(_ body: VNHumanBodyPoseObservation, _ lowerBody: Bool) -> Float {
        guard lowerBody else { return body.confidence }
        let names: [VNHumanBodyPoseObservation.JointName] = [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        return names.reduce(0) { $0 + ((try? body.recognizedPoint($1))?.confidence ?? 0) }
    }

    /// Height of joints above the pelvis, judged by how much closer to the overhead camera they are.
    func detectHeights(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> [JointName: Float] {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation)
        guard (try? handler.perform([request3D])) != nil, let body = request3D.results?.first else { return [:] }
        func distance(_ n: VNHumanBodyPose3DObservation.JointName) -> Float? {
            guard let m = try? body.cameraRelativePosition(n) else { return nil }
            return simd_length(SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z))
        }
        guard let root = distance(.root) else { return [:] }
        let map: [JointName: VNHumanBodyPose3DObservation.JointName] = [
            .leftElbow: .leftElbow, .rightElbow: .rightElbow, .leftWrist: .leftWrist, .rightWrist: .rightWrist,
            .leftKnee: .leftKnee, .rightKnee: .rightKnee, .leftAnkle: .leftAnkle, .rightAnkle: .rightAnkle
        ]
        var result: [JointName: Float] = [:]
        for (ours, theirs) in map {
            if let d = distance(theirs) { result[ours] = max(-0.3, min(0.6, root - d)) }
        }
        return result
    }
}
