import XCTest
@testable import Shoo

/// Verifies the sensitivity→config mapping: monotonicity, end-stops, and the hysteresis
/// invariant. This is the contract the Settings slider drives.
final class DetectorConfigTests: XCTestCase {
    private let samples = [0.0, 0.25, 0.5, 0.75, 1.0].map(DetectorConfig.from(sensitivity:))

    func testExitAlwaysBelowEnter() {
        for config in samples {
            XCTAssertLessThan(config.exitThreshold, config.enterThreshold)
        }
    }

    func testHigherSensitivityReachesFartherAndReactsSooner() {
        for (a, b) in zip(samples, samples.dropFirst()) {
            XCTAssertLessThan(a.contactDistance, b.contactDistance)
            XCTAssertGreaterThan(a.dwell, b.dwell)
        }
    }

    /// The distances measured in `docs/DETECTION.md`. Change them together.
    func testContactDistances() {
        XCTAssertEqual(samples[0].contactDistance, 0.10, accuracy: 1e-6)
        XCTAssertEqual(samples[2].contactDistance, 0.18, accuracy: 1e-6)
        XCTAssertEqual(samples[4].contactDistance, 0.26, accuracy: 1e-6)
    }

    /// One frame, however long it stands for, must never be enough to declare a gesture.
    func testDwellNeedsMoreThanOneFrame() {
        for config in samples {
            XCTAssertGreaterThan(config.dwell, GestureDetector.maximumStep)
        }
    }

    func testGesturesGateRegions() {
        let config = DetectorConfig.default
        XCTAssertTrue(config.applying(gestures: .all).mouthEnabled)
        XCTAssertTrue(config.applying(gestures: .all).noseEnabled)
        XCTAssertFalse(config.applying(gestures: [.nosePicking]).mouthEnabled)
        XCTAssertFalse(config.applying(gestures: [.nailBiting]).noseEnabled)
        XCTAssertTrue(config.applying(gestures: [.lipBiting]).mouthEnabled)
    }

    func testClampsOutOfRangeInput() {
        XCTAssertEqual(DetectorConfig.from(sensitivity: -5), DetectorConfig.from(sensitivity: 0))
        XCTAssertEqual(DetectorConfig.from(sensitivity: 5), DetectorConfig.from(sensitivity: 1))
    }

    func testDefaultMatchesHalfSensitivity() {
        XCTAssertEqual(DetectorConfig.default, DetectorConfig.from(sensitivity: 0.5))
    }
}
