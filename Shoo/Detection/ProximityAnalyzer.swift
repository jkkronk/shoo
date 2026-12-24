import CoreGraphics
import Foundation

/// Pure, dependency-free per-frame scorer: how close is the nearest fingertip to the mouth and
/// to the nose, *right now*.
///
/// Kept free of Vision/AVFoundation imports so it can be unit-tested in isolation (see
/// `ShooTests/ProximityAnalyzerTests`). Temporal smoothing/hysteresis lives in
/// ``GestureDetector``; this type only answers "this frame". `docs/DETECTION.md` has the
/// measurements behind the rule.
struct ProximityAnalyzer {
    /// The score at exactly `contactDistance`: scores at or above it mean contact.
    static let contactScore = 0.5

    /// How close, in face units, a fingertip must come to a target to count as touching it.
    /// Driven by ``DetectorConfig/contactDistance``.
    let contactDistance: CGFloat

    /// Fingertips Vision is less sure of than this are ignored. Confidence is only a gate, never
    /// part of the score: a finger at the mouth is partly hidden, so Vision is *least* sure of
    /// exactly the fingertips that matter.
    let minimumConfidence: Float

    init(contactDistance: CGFloat, minimumConfidence: Float) {
        self.contactDistance = max(contactDistance, 0.0001)  // avoid divide-by-zero
        self.minimumConfidence = minimumConfidence
    }

    /// Score one frame: for each target, how close the nearest fingertip is (see ``score(at:)``).
    ///
    /// Only the nearest fingertip counts. Adding fingertips up would let a loosely curled hand
    /// near the face (holding a phone, propping up the chin) outscore one finger in the mouth.
    ///
    /// INVARIANT: scoring is symmetric about the face's vertical axis, so a mirrored frame (as a
    /// front camera can deliver) scores the same. Keep any future target horizontally symmetric,
    /// or handle mirroring explicitly.
    func frameScore(geometry: FaceGeometry, fingertips: [HandPoint]) -> FrameScore {
        let tips = fingertips.filter { $0.confidence >= minimumConfidence }
        func best(_ target: CGPoint) -> Double {
            tips.map { score(at: geometry.distance(from: $0.location, to: target)) }.max() ?? 0
        }
        return FrameScore(mouthScore: best(geometry.mouth), noseScore: best(geometry.nose))
    }

    /// 1 on the target, falling linearly to ``contactScore`` at `contactDistance` and to 0 at
    /// twice that.
    func score(at distance: CGFloat) -> Double {
        max(0, 1 - Double(distance / contactDistance) * (1 - Self.contactScore))
    }
}
