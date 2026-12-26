import XCTest
@testable import Shoo

/// Tests for the pure per-frame proximity scorer. This is the piece most worth covering
/// since it encodes the core "is a fingertip at the mouth/nose" decision independent of
/// camera/Vision.
final class ProximityAnalyzerTests: XCTestCase {
    private let analyzer = ProximityAnalyzer(contactDistance: 0.18, minimumConfidence: 0.1)
    private let geometry = FaceGeometry(landmarks: SyntheticFixture.face)

    private func score(_ tips: (CGFloat, CGFloat)..., confidence: Float = 0.9) -> FrameScore {
        analyzer.frameScore(geometry: geometry, fingertips: tips.map {
            HandPoint(location: SyntheticFixture.onFace($0.0, $0.1), confidence: confidence)
        })
    }

    private func isContact(_ score: FrameScore) -> Bool {
        max(score.mouthScore, score.noseScore) >= ProximityAnalyzer.contactScore
    }

    // MARK: - Falloff

    func testScoreFallsFromTargetToTwiceTheContactDistance() {
        XCTAssertEqual(analyzer.score(at: 0), 1, accuracy: 1e-9)
        XCTAssertEqual(analyzer.score(at: 0.09), 0.75, accuracy: 1e-9)
        XCTAssertEqual(analyzer.score(at: 0.18), ProximityAnalyzer.contactScore, accuracy: 1e-9)
        XCTAssertEqual(analyzer.score(at: 0.36), 0, accuracy: 1e-9)
        XCTAssertEqual(analyzer.score(at: 5), 0, accuracy: 1e-9)
    }

    func testZeroContactDistanceDoesNotProduceNaN() {
        let strictest = ProximityAnalyzer(contactDistance: 0, minimumConfidence: 0)
        XCTAssertEqual(strictest.score(at: 0), 1)
        XCTAssertEqual(strictest.score(at: 0.1), 0)
    }

    // MARK: - Regions

    func testFingertipOnTargetScoresThatRegion() {
        let atMouth = analyzer.frameScore(geometry: geometry, fingertips: [
            HandPoint(location: geometry.mouth, confidence: 0.9)])
        XCTAssertEqual(atMouth.mouthScore, 1, accuracy: 1e-9)
        XCTAssertLessThan(atMouth.noseScore, ProximityAnalyzer.contactScore)

        let atNose = analyzer.frameScore(geometry: geometry, fingertips: [
            HandPoint(location: geometry.nose, confidence: 0.9)])
        XCTAssertEqual(atNose.noseScore, 1, accuracy: 1e-9)
        XCTAssertLessThan(atNose.mouthScore, ProximityAnalyzer.contactScore)
    }

    func testFingertipOnTheLipsAnywhereIsContact() {
        for x in stride(from: 0.36, through: 0.64, by: 0.04) {
            XCTAssertTrue(isContact(score((CGFloat(x), 0.28))), "at x = \(x)")
        }
    }

    func testFingersElsewhereOnTheFaceAreNotContact() {
        XCTAssertFalse(isContact(score((0.50, 0.02))), "chin")
        XCTAssertFalse(isContact(score((0.20, 0.05), (0.35, -0.05), (0.50, -0.08))), "chin on a fist")
        XCTAssertFalse(isContact(score((0.10, 0.35), (0.12, 0.50))), "cheek")
        XCTAssertFalse(isContact(score((0.50, 0.74), (0.42, 0.76))), "bridge of the nose, glasses")
        XCTAssertFalse(isContact(score((0.28, 0.72))), "eye")
        XCTAssertFalse(isContact(score((0.50, 1.05))), "forehead")
    }

    func testNoFingertipsScoresZero() {
        XCTAssertEqual(score(), .zero)
    }

    // MARK: - Fingertips

    /// Only the nearest fingertip counts: several that are merely close must not add up.
    func testFingertipsDoNotAddUp() {
        let one = score((0.75, 0.28))
        let many = score((0.75, 0.28), (0.76, 0.24), (0.77, 0.32), (0.78, 0.20), (0.79, 0.36))
        XCTAssertGreaterThan(one.mouthScore, 0)
        XCTAssertEqual(one.mouthScore, many.mouthScore, accuracy: 1e-9)
    }

    /// A finger at the mouth is half hidden, so Vision is unsure of it. That must not weaken the
    /// score, only rule out fingertips Vision is guessing at.
    func testConfidenceIsAGateNotAWeight() {
        XCTAssertEqual(score((0.5, 0.3), confidence: 0.2), score((0.5, 0.3), confidence: 1.0))
        XCTAssertEqual(score((0.5, 0.3), confidence: 0.05), .zero)
    }

    // MARK: - Invariance

    /// Front cameras can deliver a mirrored image. Detection stays correct because scoring is
    /// symmetric about the face's vertical axis; see ``ProximityAnalyzer/frameScore``.
    func testScoreIsHorizontalMirrorSymmetric() {
        let right = score((0.62, 0.40))
        let left = score((0.38, 0.40))
        XCTAssertGreaterThan(right.mouthScore, 0)
        XCTAssertEqual(right.mouthScore, left.mouthScore, accuracy: 1e-9)
        XCTAssertEqual(right.noseScore, left.noseScore, accuracy: 1e-9)
    }

    /// The same pose must score the same whether the user leans in, sits back, or has a
    /// widescreen camera.
    func testScoreIsIndependentOfFaceSizeAndAspectRatio() {
        let boxes = [
            CGRect(x: 0.45, y: 0.50, width: 0.09, height: 0.12),  // far away, 4:3
            CGRect(x: 0.10, y: 0.05, width: 0.60, height: 0.80),  // close up, 4:3
            CGRect(x: 0.40, y: 0.30, width: 0.18, height: 0.32)   // 16:9
        ]
        let reference = score((0.62, 0.36))
        XCTAssertGreaterThan(reference.mouthScore, 0)
        for box in boxes {
            let tip = FaceGeometry.imageNormalized(CGPoint(x: 0.62, y: 0.36), in: box)
            let scaled = analyzer.frameScore(
                geometry: FaceGeometry(landmarks: SyntheticFixture.face(in: box)),
                fingertips: [HandPoint(location: tip, confidence: 0.9)])
            XCTAssertEqual(scaled.mouthScore, reference.mouthScore, accuracy: 1e-6)
            XCTAssertEqual(scaled.noseScore, reference.noseScore, accuracy: 1e-6)
        }
    }
}
