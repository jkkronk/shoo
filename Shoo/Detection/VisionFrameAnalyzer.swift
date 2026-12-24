import CoreVideo
import Foundation
import ImageIO
import Vision

/// Seam over the frame→geometry extraction step. Production uses ``VisionFrameAnalyzer``;
/// tests inject a mock returning scripted ``FrameObservation``s, so the coordinator's
/// throttle/mailbox/config logic is testable without a camera.
protocol FrameAnalyzing: AnyObject {
    /// Pure extraction: run Vision (or return canned data) and yield geometry only — no
    /// decision making.
    func analyze(_ pixelBuffer: CVPixelBuffer,
                 orientation: CGImagePropertyOrientation) -> FrameObservation
}

/// Runs the on-device Vision requests (hand pose, then face landmarks) for one frame and
/// translates the observations into the neutral ``FrameObservation`` shape.
///
/// Stays on the classic `VN*` request API (the Swift-native async surface is macOS 15+;
/// our floor is macOS 14). Requests are reused so the models load once; revisions are
/// pinned for reproducible behavior across OS updates.
final class VisionFrameAnalyzer: FrameAnalyzing {
    private let faceRequest: VNDetectFaceLandmarksRequest = {
        let request = VNDetectFaceLandmarksRequest()
        // 76-point constellation gives richer mouth/nose traces + per-point precision.
        request.constellation = .constellation76Points
        request.revision = VNDetectFaceLandmarksRequestRevision3
        return request
    }()

    private let handRequest: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        request.revision = VNDetectHumanHandPoseRequestRevision1
        return request
    }()

    private static let fingertips: [VNHumanHandPoseObservation.JointName] = [
        .thumbTip, .indexTip, .middleTip, .ringTip, .littleTip
    ]

    func analyze(_ pixelBuffer: CVPixelBuffer,
                 orientation: CGImagePropertyOrientation) -> FrameObservation {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            // Hands first: most of the day there is none in view, and then the face doesn't
            // matter, so skipping it halves the work.
            try handler.perform([handRequest])
            let hands = extractHands()
            guard !hands.isEmpty else { return FrameObservation() }
            try handler.perform([faceRequest])
            return FrameObservation(face: extractFace(), hands: hands)
        } catch {
            AppLogger.detection.error("Vision perform failed: \(error.localizedDescription, privacy: .public)")
            return FrameObservation()
        }
    }

    // MARK: - Face

    /// Largest detected face, translated to image-normalized landmark regions.
    private func extractFace() -> FaceLandmarks? {
        let faces = faceRequest.results ?? []
        guard let face = faces.max(by: {
            $0.boundingBox.width * $0.boundingBox.height
                < $1.boundingBox.width * $1.boundingBox.height
        }) else { return nil }

        let box = face.boundingBox
        let landmarks = face.landmarks
        return FaceLandmarks(
            boundingBox: box,
            outerLips: imageNormalizedPoints(landmarks?.outerLips, in: box),
            nose: imageNormalizedPoints(landmarks?.nose, in: box))
    }

    /// Convert a face-box-normalized region's points to image-normalized space.
    private func imageNormalizedPoints(_ region: VNFaceLandmarkRegion2D?, in box: CGRect) -> [CGPoint] {
        guard let region else { return [] }
        return region.normalizedPoints.map { FaceGeometry.imageNormalized($0, in: box) }
    }

    // MARK: - Hands

    private func extractHands() -> [HandLandmarks] {
        (handRequest.results ?? []).map { observation in
            HandLandmarks(fingertips: Self.fingertips.compactMap { joint in
                guard let point = try? observation.recognizedPoint(joint) else { return nil }
                return HandPoint(location: point.location, confidence: point.confidence)
            })
        }
    }
}
