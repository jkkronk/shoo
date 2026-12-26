import CoreGraphics
import Foundation
@testable import Shoo

/// A labeled, replayable sequence of ``FrameObservation``s used by the metrics harness.
struct LabeledFrame: Codable, Equatable {
    enum Label: String, Codable {
        /// A touch that should produce a reminder.
        case contact
        /// Anything else, including brief touches.
        case negative
    }
    /// What is going on, e.g. "nail biting"; shown when an assertion fails.
    var scene: String
    var label: Label
    /// Seconds since the start of the session.
    var time: TimeInterval
    var observation: FrameObservation
}

struct FrameObservationFixture: Codable, Equatable {
    var frames: [LabeledFrame]
}

// MARK: - Synthetic fixture builders

/// Deterministic geometry shared across tests: a face at desk distance in a 4:3 frame, with lips
/// and nose where Vision typically reports them (median positions measured on real photos), and
/// hands with the confidences it typically reports.
enum SyntheticFixture {
    /// Square in pixels, as Vision's face box always is.
    static let faceBox = CGRect(x: 0.35, y: 0.30, width: 0.30, height: 0.40)

    static var face: FaceLandmarks { face(in: faceBox) }

    static func face(in box: CGRect) -> FaceLandmarks {
        func points(_ rect: CGRect) -> [CGPoint] {
            [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)]
                .map { FaceGeometry.imageNormalized($0, in: box) }
        }
        return FaceLandmarks(
            boundingBox: box,
            outerLips: points(CGRect(x: 0.345, y: 0.205, width: 0.31, height: 0.156)),
            nose: points(CGRect(x: 0.40, y: 0.43, width: 0.20, height: 0.23)))
    }

    /// A point given in face units: (0, 0) is the bottom left of the face box, (1, 1) the top
    /// right.
    static func onFace(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        FaceGeometry.imageNormalized(CGPoint(x: x, y: y), in: faceBox)
    }

    static var mouth: CGPoint { FaceGeometry(landmarks: face).mouth }
    static var nose: CGPoint { FaceGeometry(landmarks: face).nose }

    /// A hand whose index finger points at (x, y) in face units, with the other fingertips
    /// curled away below it.
    static func pointingHand(_ x: CGFloat, _ y: CGFloat, confidence: Float = 0.6) -> HandLandmarks {
        let others: [(CGFloat, CGFloat)] = [(-0.25, -0.35), (0.10, -0.40), (0.20, -0.45), (0.30, -0.50)]
        return HandLandmarks(fingertips:
            [HandPoint(location: onFace(x, y), confidence: confidence)]
                + others.map { HandPoint(location: onFace(x + $0.0, y + $0.1), confidence: 0.5) })
    }

    /// A hand with fingertips at these positions, in face units.
    static func hand(_ tips: [(CGFloat, CGFloat)]) -> HandLandmarks {
        HandLandmarks(fingertips: tips.map { HandPoint(location: onFace($0.0, $0.1), confidence: 0.7) })
    }

    // MARK: - A session

    private struct Scene {
        let name: String
        let label: LabeledFrame.Label
        let seconds: TimeInterval
        /// What Vision sees this many seconds into the scene.
        let observe: (TimeInterval) -> FrameObservation
    }

    /// A few minutes at the desk: the touches Shoo is for, plus the everyday movements that must
    /// not set it off, with a gap after each. Deterministic for a given `seed`.
    static func session(fps: Double, seed: UInt64 = 1) -> FrameObservationFixture {
        let gap = Scene(name: "no hand in view", label: .negative, seconds: 4) { _ in FrameObservation() }
        var random = SeededGenerator(state: seed)
        var frames: [LabeledFrame] = []
        var start: TimeInterval = 0
        for scene in scenes.flatMap({ [gap, $0] }) + [gap] {
            for index in 0..<Int((scene.seconds * fps).rounded()) {
                let offset = Double(index) / fps
                frames.append(LabeledFrame(
                    scene: scene.name, label: scene.label, time: start + offset,
                    observation: jittered(scene.observe(offset), using: &random)))
            }
            start += scene.seconds
        }
        return FrameObservationFixture(frames: frames)
    }

    private static func still(_ hand: HandLandmarks) -> (TimeInterval) -> FrameObservation {
        { _ in FrameObservation(face: face, hands: [hand]) }
    }

    private static let scenes: [Scene] = [
        Scene(name: "nail biting", label: .contact, seconds: 3, observe: still(pointingHand(0.52, 0.30))),
        Scene(name: "nose picking", label: .contact, seconds: 3, observe: still(pointingHand(0.47, 0.48))),
        Scene(name: "biting with the hand lost now and then", label: .contact, seconds: 3) { time in
            // Vision misses the hand for the first tenth of every half second.
            let handMissing = time.truncatingRemainder(dividingBy: 0.5) < 0.1
            return FrameObservation(face: face, hands: handMissing ? [] : [pointingHand(0.45, 0.25)])
        },
        Scene(name: "biting with the hand covering the face", label: .contact, seconds: 3) { time in
            // Vision sees the face as the hand comes up, then loses it.
            FrameObservation(face: time < 0.2 ? face : nil, hands: [pointingHand(0.5, 0.28)])
        },
        Scene(name: "finger wandering between lips and nose", label: .contact, seconds: 3) { time in
            let atLips = time.truncatingRemainder(dividingBy: 0.8) < 0.4
            return FrameObservation(face: face, hands: [atLips ? pointingHand(0.5, 0.30) : pointingHand(0.5, 0.50)])
        },
        Scene(name: "chin resting on a fist", label: .negative, seconds: 5, observe: still(
            hand([(0.35, -0.05), (0.42, -0.08), (0.50, -0.08), (0.58, -0.06), (0.65, -0.02)]))),
        Scene(name: "cheek resting on a hand", label: .negative, seconds: 5, observe: still(
            hand([(0.08, 0.10), (0.02, 0.45), (0.00, 0.55), (-0.02, 0.60), (-0.05, 0.62)]))),
        Scene(name: "phone at the ear", label: .negative, seconds: 5, observe: still(
            hand([(1.02, 0.55), (0.88, 0.45), (0.86, 0.35), (0.87, 0.25), (0.90, 0.15)]))),
        Scene(name: "adjusting glasses", label: .negative, seconds: 2, observe: still(
            hand([(0.42, 0.78), (0.52, 0.80), (0.75, 1.00), (0.85, 0.95), (0.95, 0.90)]))),
        Scene(name: "quick scratch of the nose", label: .negative, seconds: 0.35, observe:
            still(pointingHand(0.5, 0.50))),
        Scene(name: "hand passing in front of the face", label: .negative, seconds: 1) { time in
            FrameObservation(face: face, hands: [pointingHand(CGFloat(time) * 3 - 1, 0.35)])
        }
    ]

    /// Real landmarks wobble a little from frame to frame.
    private static func jittered(
        _ observation: FrameObservation, using random: inout SeededGenerator
    ) -> FrameObservation {
        var result = observation
        for hand in result.hands.indices {
            for tip in result.hands[hand].fingertips.indices {
                let dx = CGFloat.random(in: -0.02...0.02, using: &random) * faceBox.width
                let dy = CGFloat.random(in: -0.02...0.02, using: &random) * faceBox.height
                result.hands[hand].fingertips[tip].location.x += dx
                result.hands[hand].fingertips[tip].location.y += dy
            }
        }
        return result
    }
}

/// SplitMix64, so the fixtures' jitter is the same on every run.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
