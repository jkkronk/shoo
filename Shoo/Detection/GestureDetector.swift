import Foundation

/// Pure, stateful temporal model that turns a noisy stream of per-frame ``FrameScore``s
/// into a stable ``DetectionResult``.
///
/// Applies, in order:
///  - **Smoothing** of each region's score, to absorb single-frame Vision jitter.
///  - **Dwell:** time in contact adds up and time out of contact drains it again; a gesture is
///    declared once it reaches `dwell`. A dropped frame therefore costs a moment rather than
///    starting over, and a finger moving between lips and nose keeps counting.
///  - **Hysteresis:** once active, the gesture persists until the smoothed scores have been at
///    or below `exitThreshold` (< `enterThreshold`) for `releaseTime`, so neither hovering at the
///    boundary nor losing the hand for a moment ends one touch and starts another.
///
/// Everything is measured in seconds, not frames, so the feel is the same at 12 fps and at the
/// reduced rate used in Low Power Mode.
///
/// A `struct` with `mutating` methods → deterministic and testable by replaying a sequence of
/// `FrameScore`s. No Vision/AVFoundation imports.
struct GestureDetector {
    /// Tunables (smoothing, thresholds, dwell). Hot-swappable from the detection queue.
    var config: DetectorConfig

    /// A gap between frames longer than this means we stopped looking (capture paused, the Mac
    /// slept), so nothing from before it counts.
    static let maximumGap: TimeInterval = 1
    /// The most time a single frame can stand for. After a stall we only know what one instant
    /// looked like, which isn't enough to declare a gesture.
    static let maximumStep: TimeInterval = 0.25

    private var mouth = 0.0
    private var nose = 0.0
    /// Seconds of contact accumulated toward `dwell`.
    private var contactTime: TimeInterval = 0
    private var lastTime: TimeInterval?
    /// When the active gesture's score was last above `exitThreshold`.
    private var lastHeld: TimeInterval = 0
    /// The current verdict. `.none` until we declare a gesture.
    private(set) var active: DetectionResult = .none

    init(config: DetectorConfig = .default) {
        self.config = config
    }

    /// Feed one frame's score, taken at `time` (any monotonic clock, in seconds); returns the
    /// current verdict after smoothing, dwell and hysteresis.
    mutating func ingest(_ score: FrameScore, at time: TimeInterval) -> DetectionResult {
        if let lastTime, time - lastTime > Self.maximumGap { reset() }
        // The first frame after a reset has no "since last frame", so it only starts the clock.
        let elapsed = min(max(0, time - (lastTime ?? time)), Self.maximumStep)
        lastTime = time

        let alpha = 1 - exp(-elapsed / config.smoothingTime)
        mouth += alpha * (score.mouthScore - mouth)
        nose += alpha * (score.noseScore - nose)
        let strongest = max(mouth, nose)

        if active.isContact {
            guard strongest > config.exitThreshold else {
                if time - lastHeld >= config.releaseTime {
                    contactTime = 0
                    active = .none
                }
                return active
            }
        } else {
            let inContact = strongest >= config.enterThreshold
            contactTime = max(0, contactTime + (inContact ? elapsed : -elapsed))
            guard inContact, contactTime >= config.dwell else { return active }
        }
        lastHeld = time
        active = mouth >= nose ? .mouthContact(confidence: mouth) : .noseContact(confidence: nose)
        return active
    }

    /// Forget everything (e.g. when watching stops).
    mutating func reset() {
        self = GestureDetector(config: config)
    }
}
