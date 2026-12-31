import Foundation
import simd

/// VRChat leaves an unsent tracker where it was in the room, so it drifts away from the hips.
/// This keeps a briefly lost tracker where it was relative to the waist, for up to 1.5 seconds.
/// Output only: tracking results and recordings are not changed.
public struct TrackerBridge: Sendable {
    private var held: [TrackerPoint: (offset: SIMD3<Float>, pose: TrackerPose)] = [:]

    public init() {}

    public mutating func apply(_ skeleton: Skeleton, at time: TimeInterval) -> Skeleton {
        var s = skeleton
        let waist = s.tracker(.waist)?.position
        if let waist {
            for t in s.trackers {
                var pose = t
                pose.timestamp = time
                held[t.point] = (t.point == .waist ? t.position : t.position - waist, pose)
            }
        }
        guard let anchor = waist ?? held[.waist]?.pose.position else { return s }
        for (point, last) in held where s.tracker(point) == nil && time - last.pose.timestamp < 1.5 {
            var pose = last.pose
            pose.position = point == .waist ? last.offset : anchor + last.offset
            s.trackers.append(pose)
        }
        return s
    }
}
