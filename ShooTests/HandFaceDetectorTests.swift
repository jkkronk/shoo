import CoreVideo
import ImageIO
import XCTest
@testable import Shoo

/// A scripted ``FrameAnalyzing`` so the coordinator (`HandFaceDetector`) can be tested
/// without a camera or Vision: it returns canned observations regardless of the buffer.
final class MockFrameAnalyzer: FrameAnalyzing {
    var observation: FrameObservation
    /// Runs inside each `analyze` call, e.g. to simulate slow analysis.
    var onAnalyze: (() -> Void)?
    private(set) var analyzeCount = 0

    init(observation: FrameObservation) {
        self.observation = observation
    }

    func analyze(_ pixelBuffer: CVPixelBuffer,
                 orientation: CGImagePropertyOrientation) -> FrameObservation {
        analyzeCount += 1
        onAnalyze?()
        return observation
    }
}

/// Coordinator-level tests: frames go in, a ``DetectionResult`` comes out per analyzed frame,
/// config swaps take effect, and Vision isn't run more often than it's useful.
final class HandFaceDetectorTests: XCTestCase {
    private let buffer = MockFrameSource.makePixelBuffer()
    private var time: TimeInterval = 1000

    private let mouthContact = FrameObservation(
        face: SyntheticFixture.face, hands: [SyntheticFixture.pointingHand(0.5, 0.3)])

    /// Feed `count` frames at 12 fps, one at a time, and return the verdict for the last one
    /// (nil if it was skipped).
    @discardableResult
    private func feed(_ detector: HandFaceDetector, frames count: Int) -> DetectionResult? {
        var last: DetectionResult?
        for _ in 0..<count {
            time += 1.0 / 12
            last = nil
            detector.process(buffer, orientation: .up, timestamp: time) { last = $0 }
            detector.waitUntilIdle()
        }
        return last
    }

    func testSustainedMouthContactEmitsContact() {
        let detector = HandFaceDetector(analyzer: MockFrameAnalyzer(observation: mouthContact))
        XCTAssertEqual(feed(detector, frames: 3), DetectionResult.none)
        XCTAssertEqual(feed(detector, frames: 12)?.region, .mouth)
    }

    func testDisabledMouthGestureSuppressesContact() {
        // Same mouth-contact frames, but the user only watches nose-picking → mouth is gated.
        let detector = HandFaceDetector(
            analyzer: MockFrameAnalyzer(observation: mouthContact),
            config: DetectorConfig.default.applying(gestures: [.nosePicking]))
        XCTAssertEqual(feed(detector, frames: 24), DetectionResult.none)
    }

    func testConfigChangeTakesEffect() {
        let detector = HandFaceDetector(
            analyzer: MockFrameAnalyzer(observation: mouthContact),
            config: DetectorConfig.default.applying(gestures: [.nosePicking]))
        feed(detector, frames: 12)
        detector.updateConfig(.default)
        XCTAssertEqual(feed(detector, frames: 12)?.region, .mouth)
    }

    func testSecondHandAloneDrivesContact() {
        // Vision reports up to two hands; fingertips are pooled across all of them, so a
        // contact from the second hand must register even when the first hand is far away.
        let analyzer = MockFrameAnalyzer(observation: FrameObservation(
            face: SyntheticFixture.face,
            hands: [SyntheticFixture.pointingHand(-0.8, -0.5), SyntheticFixture.pointingHand(0.5, 0.3)]))
        XCTAssertEqual(feed(HandFaceDetector(analyzer: analyzer), frames: 15)?.region, .mouth)
    }

    func testNoFaceEmitsNone() {
        let analyzer = MockFrameAnalyzer(observation: FrameObservation(hands: mouthContact.hands))
        XCTAssertEqual(feed(HandFaceDetector(analyzer: analyzer), frames: 24), DetectionResult.none)
    }

    /// The hand at the mouth can hide so much of the face that Vision loses it.
    func testLastKnownFaceIsUsedBrieflyThenDropped() {
        let analyzer = MockFrameAnalyzer(observation: mouthContact)
        let detector = HandFaceDetector(analyzer: analyzer)
        feed(detector, frames: 2)
        analyzer.observation.face = nil
        XCTAssertEqual(feed(detector, frames: 12)?.region, .mouth)
        XCTAssertEqual(feed(detector, frames: 24), DetectionResult.none)
    }

    func testResetForgetsTheGestureAndTheFace() {
        let analyzer = MockFrameAnalyzer(observation: mouthContact)
        let detector = HandFaceDetector(analyzer: analyzer)
        XCTAssertEqual(feed(detector, frames: 15)?.region, .mouth)
        detector.reset()
        XCTAssertEqual(feed(detector, frames: 1), DetectionResult.none)
        detector.reset()
        analyzer.observation.face = nil
        XCTAssertEqual(feed(detector, frames: 15), DetectionResult.none)
    }

    // MARK: - Pacing

    func testAnalyzesFewerFramesWhileNoHandIsAround() {
        let analyzer = MockFrameAnalyzer(observation: FrameObservation())
        feed(HandFaceDetector(analyzer: analyzer), frames: 120)  // 10 s
        XCTAssertEqual(analyzer.analyzeCount, 50, accuracy: 2)
    }

    func testAnalyzesEveryFrameWhileAHandIsAroundAndShortlyAfter() {
        let analyzer = MockFrameAnalyzer(observation: mouthContact)
        let detector = HandFaceDetector(analyzer: analyzer)
        feed(detector, frames: 24)
        XCTAssertEqual(analyzer.analyzeCount, 24)
        // Vision loses the hand: keep looking at full rate for a while.
        analyzer.observation = FrameObservation()
        feed(detector, frames: 20)
        XCTAssertEqual(analyzer.analyzeCount, 44)
        // It's really gone: slow down again.
        feed(detector, frames: 124)
        XCTAssertLessThan(analyzer.analyzeCount, 44 + 60)
    }

    /// A Mac too slow to analyze every frame must work on the newest one, not on a growing
    /// backlog of old ones.
    func testFramesArrivingDuringAnalysisReplaceEachOther() {
        let analyzer = MockFrameAnalyzer(observation: mouthContact)
        let detector = HandFaceDetector(analyzer: analyzer)
        let started = expectation(description: "first frame is being analyzed")
        let finish = DispatchSemaphore(value: 0)
        analyzer.onAnalyze = { [weak analyzer] in
            guard analyzer?.analyzeCount == 1 else { return }
            started.fulfill()
            finish.wait()
        }
        var completed: [Int] = []
        detector.process(buffer, orientation: .up, timestamp: 0) { _ in completed.append(0) }
        wait(for: [started], timeout: 5)
        for frame in 1...10 {
            detector.process(buffer, orientation: .up, timestamp: Double(frame) / 12) { _ in
                completed.append(frame)
            }
        }
        finish.signal()
        detector.waitUntilIdle()
        XCTAssertEqual(completed, [0, 10])
        XCTAssertEqual(analyzer.analyzeCount, 2)
    }
}
