import XCTest
@testable import Shoo

/// The fps gate admits at most `targetFPS` frames/sec and drops the rest, using an
/// injected clock for determinism.
final class FrameThrottleTests: XCTestCase {
    func testAdmitsFirstFrame() {
        let throttle = FrameThrottle(targetFPS: 12)
        XCTAssertTrue(throttle.shouldProcess(now: 100.0))
    }

    func testDropsFramesWithinInterval() {
        let throttle = FrameThrottle(targetFPS: 10)  // 0.1s interval
        XCTAssertTrue(throttle.shouldProcess(now: 0.0))
        XCTAssertFalse(throttle.shouldProcess(now: 0.05))  // too soon
        XCTAssertFalse(throttle.shouldProcess(now: 0.099))
        XCTAssertTrue(throttle.shouldProcess(now: 0.10))   // exactly at interval
        XCTAssertFalse(throttle.shouldProcess(now: 0.15))
        XCTAssertTrue(throttle.shouldProcess(now: 0.20))
    }

    func testAcceptedRateNeverExceedsTarget() {
        let throttle = FrameThrottle(targetFPS: 12)
        var accepted = 0
        // Simulate 60 fps delivery over 1 second.
        for i in 0..<60 where throttle.shouldProcess(now: Double(i) / 60.0) {
            accepted += 1
        }
        XCTAssertLessThanOrEqual(accepted, 13)  // ≤ 12 fps (+1 for the boundary frame)
        XCTAssertGreaterThanOrEqual(accepted, 11)
    }

    func testSetTargetFPSChangesInterval() {
        let throttle = FrameThrottle(targetFPS: 30)
        XCTAssertTrue(throttle.shouldProcess(now: 0.0))
        XCTAssertTrue(throttle.shouldProcess(now: 0.034))  // ~30 fps spacing ok
        throttle.setTargetFPS(2)  // 0.5s interval
        XCTAssertFalse(throttle.shouldProcess(now: 0.10))
        XCTAssertTrue(throttle.shouldProcess(now: 0.55))
    }

    /// How many of one minute's frames get through for a camera running at `cameraFPS`.
    private func acceptedPerSecond(target: Int, cameraFPS: Double, jitter: Double = 0) -> Double {
        let throttle = FrameThrottle(targetFPS: target)
        var random = SeededGenerator(state: 1)
        let accepted = (0..<Int(cameraFPS * 60)).filter { frame in
            let wobble = jitter == 0 ? 0 : Double.random(in: -jitter...jitter, using: &random)
            return throttle.shouldProcess(now: Double(frame) / cameraFPS + wobble)
        }
        return Double(accepted.count) / 60
    }

    /// The camera's rate is rarely a multiple of the target; the average must still come out right.
    func testReachesTargetRateWhateverTheCameraRate() {
        for cameraFPS in [15.0, 24, 25, 29.97, 30, 60] {
            XCTAssertEqual(acceptedPerSecond(target: 12, cameraFPS: cameraFPS), 12, accuracy: 0.2,
                           "camera at \(cameraFPS) fps")
        }
    }

    /// With the device itself capped at our target, frames arrive a hair early as often as late.
    func testDoesNotDropFramesFromAJitteryCameraAtTheTargetRate() {
        XCTAssertGreaterThan(acceptedPerSecond(target: 12, cameraFPS: 12, jitter: 0.004), 11.5)
    }

    func testAdmitsEverythingFromASlowCamera() {
        XCTAssertEqual(acceptedPerSecond(target: 12, cameraFPS: 8), 8, accuracy: 0.05)
    }

    func testDoesNotBurstAfterAPause() {
        let throttle = FrameThrottle(targetFPS: 10)
        XCTAssertTrue(throttle.shouldProcess(now: 0))
        XCTAssertTrue(throttle.shouldProcess(now: 60))
        XCTAssertFalse(throttle.shouldProcess(now: 60.05))
    }
}
