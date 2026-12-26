import XCTest
@testable import Shoo

/// Target extraction from authored landmark fixtures, face-unit distances, and the fallback for
/// a face without landmarks.
final class FaceGeometryTests: XCTestCase {
    private let box = CGRect(x: 0.35, y: 0.35, width: 0.30, height: 0.40)

    func testImageNormalizedMath() {
        let box = CGRect(x: 0.2, y: 0.1, width: 0.4, height: 0.6)
        let p = FaceGeometry.imageNormalized(CGPoint(x: 0.5, y: 0.5), in: box)
        XCTAssertEqual(p.x, 0.2 + 0.5 * 0.4, accuracy: 1e-9)
        XCTAssertEqual(p.y, 0.1 + 0.5 * 0.6, accuracy: 1e-9)
    }

    func testBoundingBoxOfPoints() {
        let pts = [CGPoint(x: 0.2, y: 0.3), CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.4, y: 0.6)]
        let bb = FaceGeometry.boundingBox(of: pts)
        XCTAssertEqual(bb, CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.5))
        XCTAssertNil(FaceGeometry.boundingBox(of: []))
    }

    func testTargetsFromLandmarks() {
        let g = FaceGeometry(landmarks: FaceLandmarks(
            boundingBox: box,
            outerLips: [CGPoint(x: 0.45, y: 0.42), CGPoint(x: 0.55, y: 0.46)],
            nose: [CGPoint(x: 0.47, y: 0.52), CGPoint(x: 0.53, y: 0.62)]))
        XCTAssertEqual(g.mouth.x, 0.50, accuracy: 1e-9)
        XCTAssertEqual(g.mouth.y, 0.44, accuracy: 1e-9)
        // The nose target sits in the lower half: nostrils and tip, not the bridge.
        XCTAssertEqual(g.nose.x, 0.50, accuracy: 1e-9)
        XCTAssertGreaterThan(g.nose.y, 0.52)
        XCTAssertLessThan(g.nose.y, 0.57)
    }

    func testDistanceIsInFaceUnitsOnBothAxes() {
        let g = FaceGeometry(landmarks: FaceLandmarks(boundingBox: box))
        let start = CGPoint(x: 0.4, y: 0.4)
        // Half a face across and half a face up are the same distance, although they differ in
        // image-normalized coordinates (the frame isn't square).
        XCTAssertEqual(g.distance(from: start, to: CGPoint(x: 0.55, y: 0.4)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(g.distance(from: start, to: CGPoint(x: 0.4, y: 0.6)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(g.distance(from: start, to: CGPoint(x: 0.55, y: 0.6)), 0.5.squareRoot(), accuracy: 1e-9)
    }

    func testFallbackWhenLandmarksMissing() {
        // No landmark points at all → targets at typical positions in the face box.
        let g = FaceGeometry(landmarks: FaceLandmarks(boundingBox: box))
        XCTAssertTrue(box.contains(g.mouth))
        XCTAssertTrue(box.contains(g.nose))
        XCTAssertLessThan(g.mouth.y, g.nose.y)
        // Close to where the landmarks would have put them.
        let real = FaceGeometry(landmarks: SyntheticFixture.face(in: box))
        XCTAssertLessThan(g.distance(from: g.mouth, to: real.mouth), 0.05)
        XCTAssertLessThan(g.distance(from: g.nose, to: real.nose), 0.05)
    }

    func testDegenerateFaceBoxGivesFiniteDistances() {
        let g = FaceGeometry(landmarks: FaceLandmarks(boundingBox: .zero))
        XCTAssertTrue(g.distance(from: .zero, to: CGPoint(x: 1, y: 1)).isFinite)
    }
}
