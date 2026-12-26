import XCTest
@testable import Shoo

/// Replays scripted ``FrameScore`` timelines and asserts when a gesture starts and ends: dwell,
/// tolerance of dropped frames, hysteresis, smoothing, region arbitration, and gaps.
final class GestureDetectorTests: XCTestCase {
    /// Runs a detector over scripted scores at a fixed frame rate.
    private struct Player {
        var detector: GestureDetector
        var fps: Double
        var time: TimeInterval = 100

        /// Near-zero smoothing by default, so dwell and hysteresis are easy to reason about.
        init(dwell: TimeInterval = 0.5, smoothing: TimeInterval = 0.0001, fps: Double = 10) {
            var config = DetectorConfig.from(sensitivity: 0.5)
            config.dwell = dwell
            config.smoothingTime = smoothing
            config.releaseTime = 0.4
            detector = GestureDetector(config: config)
            self.fps = fps
            _ = detector.ingest(.zero, at: time)
        }

        /// Feed `seconds` of a constant score; returns the last verdict.
        @discardableResult
        mutating func play(mouth: Double = 0, nose: Double = 0, for seconds: TimeInterval) -> DetectionResult {
            for _ in 0..<Int((seconds * fps).rounded()) {
                time += 1 / fps
                _ = detector.ingest(FrameScore(mouthScore: mouth, noseScore: nose), at: time)
            }
            return detector.active
        }
    }

    func testContactMustLastForTheDwellTime() {
        var player = Player(dwell: 0.5)
        XCTAssertEqual(player.play(mouth: 0.9, for: 0.4), .none)
        XCTAssertEqual(player.play(mouth: 0.9, for: 0.2).region, .mouth)
    }

    func testDwellIsInSecondsNotFrames() {
        for fps in [6.0, 12, 30] {
            var player = Player(dwell: 0.6, fps: fps)
            XCTAssertEqual(player.play(mouth: 0.9, for: 0.5), .none, "at \(fps) fps")
            XCTAssertTrue(player.play(mouth: 0.9, for: 0.34).isContact, "at \(fps) fps")
        }
    }

    func testADroppedFrameDelaysButDoesNotRestartTheDwell() {
        var player = Player(dwell: 0.5)
        player.play(mouth: 0.9, for: 0.4)
        player.play(mouth: 0, for: 0.1)
        // 0.4 s in contact less the 0.1 s without it leaves 0.2 s to go, not 0.5 s.
        XCTAssertEqual(player.play(mouth: 0.9, for: 0.1), .none)
        XCTAssertTrue(player.play(mouth: 0.9, for: 0.2).isContact)
    }

    func testSeparateBriefTouchesDoNotAddUp() {
        var player = Player(dwell: 0.5)
        for _ in 0..<10 {
            player.play(mouth: 0.9, for: 0.3)
            XCTAssertEqual(player.play(mouth: 0, for: 0.5), .none)
        }
    }

    func testHysteresisHoldsThroughDip() {
        var player = Player()
        XCTAssertTrue(player.play(mouth: 0.8, for: 1).isContact)
        // Dips below enter but stays above exit → still active, for as long as it lasts.
        XCTAssertTrue(player.play(mouth: 0.4, for: 5).isContact)
        // Drops below exit → released, and has to dwell again.
        XCTAssertEqual(player.play(mouth: 0.3, for: 0.5), .none)
        XCTAssertEqual(player.play(mouth: 0.8, for: 0.4), .none)
        XCTAssertTrue(player.play(mouth: 0.8, for: 0.2).isContact)
    }

    /// Losing sight of the hand for a moment must not end one touch and start another.
    func testABriefDropoutDoesNotEndTheGesture() {
        var player = Player()
        XCTAssertTrue(player.play(mouth: 0.8, for: 1).isContact)
        for _ in 0..<5 {
            XCTAssertTrue(player.play(mouth: 0, for: 0.3).isContact)
            XCTAssertTrue(player.play(mouth: 0.8, for: 0.2).isContact)
        }
        XCTAssertEqual(player.play(mouth: 0, for: 0.5), .none)
    }

    /// A score between exit and enter holds a gesture but never starts one.
    func testHoveringBelowEnterNeverStartsAGesture() {
        var player = Player()
        XCTAssertEqual(player.play(mouth: 0.45, for: 10), .none)
    }

    func testSmoothingAbsorbsASingleFrameSpike() {
        var player = Player(dwell: 0.05, smoothing: 0.2)
        XCTAssertEqual(player.play(mouth: 1.0, for: 0.1), .none)
        XCTAssertEqual(player.play(mouth: 0.0, for: 0.5), .none)
        XCTAssertTrue(player.play(mouth: 1.0, for: 0.5).isContact)
    }

    func testReportsTheStrongerRegion() {
        var player = Player()
        XCTAssertEqual(player.play(mouth: 0.7, nose: 0.9, for: 1).region, .nose)
        XCTAssertEqual(player.play(mouth: 0.9, nose: 0.6, for: 0.1).region, .mouth)
    }

    /// Moving between lips and nose is one continuous touch.
    func testDwellCarriesAcrossRegions() {
        var player = Player(dwell: 0.5)
        player.play(mouth: 0.9, for: 0.3)
        XCTAssertEqual(player.play(nose: 0.9, for: 0.3).region, .nose)
    }

    func testReleasesWhenTheHandLeaves() {
        var player = Player(smoothing: DetectorConfig.default.smoothingTime)
        XCTAssertTrue(player.play(mouth: 1.0, for: 2).isContact)
        XCTAssertEqual(player.play(for: 0.7), .none)
    }

    func testResetClearsState() {
        var player = Player(dwell: 0.5)
        XCTAssertTrue(player.play(mouth: 0.9, for: 1).isContact)
        player.detector.reset()
        XCTAssertEqual(player.detector.active, .none)
        XCTAssertEqual(player.play(mouth: 0.9, for: 0.4), .none)
    }

    /// Capture stopped mid-gesture (the Mac slept, say): what happened before doesn't count.
    func testALongGapStartsOver() {
        var player = Player(dwell: 0.5)
        XCTAssertTrue(player.play(mouth: 0.9, for: 1).isContact)
        player.time += 60
        XCTAssertEqual(player.play(mouth: 0.9, for: 0.1), .none)
        XCTAssertEqual(player.play(mouth: 0.9, for: 0.4), .none)
        XCTAssertTrue(player.play(mouth: 0.9, for: 0.2).isContact)
    }

    /// After a stall, one frame says little about the time since the last one.
    func testOneFrameAfterAStallIsNotEnough() {
        var player = Player(dwell: 0.3)
        player.time += 0.9
        XCTAssertEqual(player.play(mouth: 1.0, for: 0.1), .none)
    }

    func testClockGoingBackwardsIsHarmless() {
        var player = Player(dwell: 0.5)
        player.play(mouth: 0.9, for: 0.4)
        player.time -= 10
        XCTAssertEqual(player.play(mouth: 0.9, for: 0.1), .none)
        XCTAssertTrue(player.play(mouth: 0.9, for: 0.3).isContact)
    }
}
