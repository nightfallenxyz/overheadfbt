import CoreVideo
import Foundation
import ImageIO
import OverheadCore
import simd

/// Frame-to-frame detection strategy, used by whichever phone runs Vision. Not thread safe.
final class PoseRunner {
    private let estimator = PoseEstimator()
    private var crop = CropRegion.full
    private var previous: SIMD2<Float>?
    private var misses = 0
    private var turn = 0
    private var frame = 0
    private var hint: [JointName: Float] = [:]
    private var hintTime: TimeInterval = 0

    func run(_ buffer: CVPixelBuffer, preferred: CGImagePropertyOrientation, lowerBody: Bool,
             use3D: Bool, now: TimeInterval) -> (observations: [JointName: Observation2D], hints: [JointName: Float]) {
        frame += 1
        var orientation = preferred
        if lowerBody {
            // At an angle the calibrated rotation may not be the one Vision reads best.
            let all: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
            orientation = all[((all.firstIndex(of: preferred) ?? 0) + turn) % all.count]
        }
        // Look at the whole frame now and then, so the zoom cannot stay on the wrong thing.
        let region = frame % 45 == 0 ? .full : crop
        var observations = estimator.detect2D(buffer, orientation: orientation, lowerBody: lowerBody, crop: region,
                                              enhance: misses >= 5 && misses % 2 == 1, previous: previous)
        func legCount() -> Int {
            TrackingEngine.lowerBodyJoints.filter { (observations[$0]?.confidence ?? 0) > 0.2 }.count
        }
        if legCount() < 4 {
            // Legs lost (often bent knees): look again differently and keep the surer leg points.
            let second = estimator.detect2D(buffer, orientation: orientation, lowerBody: true, crop: .full,
                                            enhance: region == .full, previous: previous)
            for n in TrackingEngine.lowerBodyJoints {
                if let o = second[n], o.confidence > (observations[n]?.confidence ?? 0) { observations[n] = o }
            }
        }
        let confident = observations.filter { $0.value.confidence > 0.2 }
        let good = legCount() >= 4
        if good {
            misses = 0
            // Keep the zoom still unless the body nears its edge or has become much smaller.
            let points = confident.values.map(\.point)
            let needed = CropRegion.around(points, margin: 0.3, minimum: 0.65)
            let tight = CropRegion.around(points, margin: 0.08, minimum: 0)
            let inside = simd_reduce_min(tight.origin - crop.origin) >= 0
                && simd_reduce_max(tight.origin + tight.size - crop.origin - crop.size) <= 0
            if !inside || crop.size.x * crop.size.y > needed.size.x * needed.size.y * 1.6 || crop == .full { crop = needed }
            if let l = confident[.leftHip], let r = confident[.rightHip] { previous = (l.point + r.point) / 2 }
        } else {
            misses += 1
            if misses >= 3 { crop = .full }
            if misses >= 30 { previous = nil }
            if lowerBody && misses % 8 == 0 { turn = (turn + 1) % 4 }
        }
        if use3D && !lowerBody && frame % 6 == 0 && !observations.isEmpty {
            hint = estimator.detectHeights(buffer, orientation: orientation)
            hintTime = now
        }
        if now - hintTime > 0.5 || lowerBody { hint = [:] }
        return (observations, hint)
    }
}
