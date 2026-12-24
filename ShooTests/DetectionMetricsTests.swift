import XCTest
@testable import Shoo

/// Replays a labeled session through the *real* ``DetectionPipeline`` (the production decision
/// path, minus Vision) and asserts what a user would notice: every touch caught, no reminders
/// for everyday movements, and a prompt reaction. This is the detector's CI regression gate; how
/// the thresholds were chosen on real photos is in `docs/DETECTION.md`.
final class DetectionMetricsTests: XCTestCase {
    /// One scene of the replayed session, and when (if ever) a gesture was declared in it.
    private struct Outcome {
        let scene: String
        let label: LabeledFrame.Label
        /// Seconds from the start of the scene to the declaration.
        var declaredAfter: TimeInterval?
    }

    private func replay(
        sensitivity: Double = 0.5, fps: Double = 12, seed: UInt64 = 1
    ) -> [Outcome] {
        var pipeline = DetectionPipeline(config: .from(sensitivity: sensitivity))
        var outcomes: [Outcome] = []
        var sceneStart: TimeInterval = 0
        var wasContact = false
        for frame in SyntheticFixture.session(fps: fps, seed: seed).frames {
            if outcomes.last?.scene != frame.scene {
                outcomes.append(Outcome(scene: frame.scene, label: frame.label))
                sceneStart = frame.time
            }
            let isContact = pipeline.ingest(frame.observation, at: frame.time).isContact
            // Only the rising edge counts: the tail of a gesture runs into the next scene.
            if isContact, !wasContact, outcomes.last?.declaredAfter == nil {
                outcomes[outcomes.count - 1].declaredAfter = frame.time - sceneStart
            }
            wasContact = isContact
        }
        return outcomes
    }

    func testFixtureCodableRoundTrip() throws {
        let fixture = SyntheticFixture.session(fps: 12)
        let data = try JSONEncoder().encode(fixture)
        let decoded = try JSONDecoder().decode(FrameObservationFixture.self, from: data)
        XCTAssertEqual(decoded, fixture)
    }

    /// 12 fps is the normal rate, 6 fps the reduced one under Low Power Mode or thermal pressure.
    func testCatchesEveryTouchAtBothFrameRates() {
        for fps in [12.0, 6.0] {
            for seed in 1...5 as ClosedRange<UInt64> {
                let touches = replay(fps: fps, seed: seed).filter { $0.label == .contact }
                XCTAssertEqual(touches.count, 5)
                for touch in touches {
                    XCTAssertNotNil(touch.declaredAfter, "missed \(touch.scene) at \(fps) fps, seed \(seed)")
                }
            }
        }
    }

    func testEverydayMovementsStayQuiet() {
        for fps in [12.0, 6.0] {
            for seed in 1...5 as ClosedRange<UInt64> {
                for other in replay(fps: fps, seed: seed) where other.label == .negative {
                    XCTAssertNil(other.declaredAfter, "\(other.scene) set it off at \(fps) fps, seed \(seed)")
                }
            }
        }
    }

    /// The reaction time is set in seconds, so it must not stretch when the frame rate halves.
    func testReactsWithinASecondAtBothFrameRates() throws {
        let delays = try [12.0, 6.0].map { fps in
            try XCTUnwrap(replay(fps: fps).first { $0.scene == "nail biting" }?.declaredAfter)
        }
        XCTAssertLessThan(try XCTUnwrap(delays.max()), 1.0)
        XCTAssertEqual(delays[0], delays[1], accuracy: 0.17, "more than one 6 fps frame apart")
    }

    func testHigherSensitivityReactsSooner() throws {
        let delays = try [0.0, 0.5, 1.0].map { sensitivity in
            try XCTUnwrap(replay(sensitivity: sensitivity).first { $0.scene == "nail biting" }?.declaredAfter)
        }
        XCTAssertGreaterThan(delays[0], delays[1])
        XCTAssertGreaterThan(delays[1], delays[2])
    }
}
