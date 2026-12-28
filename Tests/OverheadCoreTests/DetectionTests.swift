import XCTest
import simd
@testable import OverheadCore

final class DetectionTests: XCTestCase {
    private func legs(leftX: Float, rightX: Float) -> [JointName: Observation2D] {
        [.leftKnee: Observation2D([leftX, 0.6], 0.9), .rightKnee: Observation2D([rightX, 0.6], 0.9),
         .leftAnkle: Observation2D([leftX, 0.8], 0.9), .rightAnkle: Observation2D([rightX, 0.8], 0.9)]
    }

    func testSuddenSwapIsUndoneButALastingOneIsAccepted() {
        var corrector = LegSwapCorrector()
        _ = corrector.correct(legs(leftX: 0.6, rightX: 0.4), at: 0)
        let once = corrector.correct(legs(leftX: 0.4, rightX: 0.6), at: 0.03)
        XCTAssertEqual(once[.leftKnee]!.point.x, 0.6)
        var last = once
        for i in 2..<20 { last = corrector.correct(legs(leftX: 0.4, rightX: 0.6), at: Double(i) * 0.03) }
        XCTAssertEqual(last[.leftKnee]!.point.x, 0.4)
    }

    func testCropStaysInsideTheFrameAndMapsBack() {
        let crop = CropRegion.around([[0.9, 0.9], [0.98, 0.95]])
        XCTAssertEqual(crop.origin.x + crop.size.x, 1, accuracy: 1e-5)
        XCTAssertEqual(crop.size.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(crop.toFrame([1, 1]).y, 1, accuracy: 1e-5)
        XCTAssertEqual(CropRegion.around([]), .full)
    }
}
