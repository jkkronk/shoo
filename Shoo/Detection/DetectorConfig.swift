import CoreGraphics
import Foundation

/// Linear interpolation between `a` and `b` by `t` (clamped 0…1). Pure helper used by
/// the sensitivity mapping.
@inline(__always)
func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
    let t = min(max(t, 0), 1)
    return a + (b - a) * t
}

/// All tunables that drive the detector's eagerness, derived deterministically from the
/// single user-facing `sensitivity` (0…1) setting.
///
/// Pure (CoreGraphics/Foundation only) so the mapping is unit-tested directly.
/// Higher sensitivity ⇒ triggers from farther away and sooner.
struct DetectorConfig: Equatable {
    /// How close a fingertip must come to the mouth or nose, in face units (1 = face width).
    var contactDistance: CGFloat
    /// Seconds of contact before a gesture is declared.
    var dwell: TimeInterval
    /// Smoothed score at which contact starts.
    var enterThreshold: Double = ProximityAnalyzer.contactScore
    /// Smoothed score at which contact ends. Below `enterThreshold`, so a finger hovering at the
    /// edge doesn't flicker: it has to move about 1.3× `contactDistance` away.
    var exitThreshold: Double = 0.35
    /// Seconds without contact before a gesture is over.
    var releaseTime: TimeInterval = 0.4
    /// Time constant of the score smoothing, in seconds. Enough to absorb one bad frame.
    var smoothingTime: TimeInterval = 0.12
    /// Minimum Vision confidence for a fingertip to count. Deliberately low; see
    /// ``ProximityAnalyzer/minimumConfidence``.
    var minimumConfidence: Float = 0.1
    /// Whether the mouth region is watched (nail/lip biting). When false its score is zeroed.
    var mouthEnabled = true
    /// Whether the nose region is watched (nose-picking). When false its score is zeroed.
    var noseEnabled = true

    /// Apply the user's watched-gesture selection to region gating. The mouth region covers
    /// nail-biting and lip-biting; the nose region covers nose-picking. (Hair-pulling has no
    /// dedicated detector region yet, so it doesn't gate anything here.)
    func applying(gestures: GestureMask) -> DetectorConfig {
        var config = self
        config.mouthEnabled = gestures.contains(.nailBiting) || gestures.contains(.lipBiting)
        config.noseEnabled = gestures.contains(.nosePicking)
        return config
    }

    /// Map the 0…1 sensitivity slider to a concrete config.
    ///
    /// The distances come from running Vision on a few hundred labeled photos: 0.10 keeps false
    /// alarms rare, 0.18 (the middle) catches most touches, and 0.26 catches nearly every touch
    /// Vision can see, at the price of also reacting to hands that are merely close. The numbers
    /// are in `docs/DETECTION.md`.
    static func from(sensitivity s: Double) -> DetectorConfig {
        DetectorConfig(
            contactDistance: CGFloat(lerp(0.10, 0.26, s)),
            dwell: lerp(0.9, 0.3, s))
    }

    /// The default config matching `AppSettings.sensitivity`'s default of 0.5.
    static let `default` = DetectorConfig.from(sensitivity: 0.5)
}
