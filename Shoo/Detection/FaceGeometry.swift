import CoreGraphics
import Foundation

/// Pure geometry: turns `FaceLandmarks` into the two points the analyzer measures fingertips
/// against, and measures distance **in face units** (1.0 = the width of the face box).
///
/// Working in face units makes detection independent of how far you sit from the camera and of
/// the frame's aspect ratio. Vision's face box is square in pixels, so dividing x by the box's
/// normalized width and y by its normalized height gives the same scale on both axes.
///
/// No Vision/AVFoundation imports; fully unit-tested with hand-authored landmark fixtures.
struct FaceGeometry: Equatable {
    /// Center of the lips.
    let mouth: CGPoint
    /// Center of the lower nose (nostrils and tip), not the bridge: a finger up at the bridge
    /// is adjusting glasses or rubbing an eye.
    let nose: CGPoint
    /// Size of the face box: one face unit along each axis.
    let faceSize: CGSize

    /// How far up the nose's landmarks the nose target sits (0 = base, 1 = top).
    private static let noseTargetHeight: CGFloat = 0.35

    /// Where the targets sit in the face box when Vision reports a face without landmarks
    /// (typical positions, measured on real Vision output).
    private static let fallbackMouth = CGPoint(x: 0.5, y: 0.28)
    private static let fallbackNose = CGPoint(x: 0.5, y: 0.51)

    init(landmarks: FaceLandmarks) {
        let box = landmarks.boundingBox
        faceSize = CGSize(width: max(box.width, 0.0001), height: max(box.height, 0.0001))
        mouth = FaceGeometry.boundingBox(of: landmarks.outerLips)
            .map { CGPoint(x: $0.midX, y: $0.midY) }
            ?? FaceGeometry.imageNormalized(FaceGeometry.fallbackMouth, in: box)
        nose = FaceGeometry.boundingBox(of: landmarks.nose)
            .map { CGPoint(x: $0.midX, y: $0.minY + $0.height * FaceGeometry.noseTargetHeight) }
            ?? FaceGeometry.imageNormalized(FaceGeometry.fallbackNose, in: box)
    }

    /// Distance between two image-normalized points, in face units.
    func distance(from a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = (a.x - b.x) / faceSize.width
        let dy = (a.y - b.y) / faceSize.height
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Convert a face-box-normalized landmark point (0…1 within the box) to
    /// image-normalized space.
    static func imageNormalized(_ p: CGPoint, in box: CGRect) -> CGPoint {
        CGPoint(x: box.minX + p.x * box.width,
                y: box.minY + p.y * box.height)
    }

    /// The axis-aligned bounding box of a set of points, or nil if empty.
    static func boundingBox(of points: [CGPoint]) -> CGRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
