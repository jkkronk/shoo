import Foundation
import QuartzCore

/// Cheap timestamp gate that admits frames at up to a target rate and drops the rest, so Vision
/// processes at a fixed cap (≤12 fps) regardless of the camera's native rate.
///
/// Frames are admitted against a fixed schedule of slots rather than "at least one interval
/// since the last one". The camera's own rate is rarely a multiple of ours, so the simpler rule
/// loses the remainder every time: a 30 fps camera would give 10 fps instead of 12, and a
/// 12 fps camera, whose frames often arrive a hair early, only about 7.5.
///
/// Pure logic (clock injected) so it's unit-testable. Not thread-safe on its own — the
/// caller drives it from a single serial queue.
final class FrameThrottle {
    /// Average seconds between accepted frames (e.g. `1.0 / 12`).
    private(set) var minInterval: CFTimeInterval
    /// The slot the last accepted frame filled: at or up to one interval before it arrived.
    private var lastSlot: CFTimeInterval = -.greatestFiniteMagnitude

    init(targetFPS: Int) {
        self.minInterval = 1.0 / Double(max(1, targetFPS))
    }

    /// Update the cap (e.g. on thermal backoff). Does not reset the schedule.
    func setTargetFPS(_ fps: Int) {
        minInterval = 1.0 / Double(max(1, fps))
    }

    /// Returns true (and fills the slot) if this frame should be processed.
    func shouldProcess(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        let sinceSlot = now - lastSlot
        guard sinceSlot >= minInterval else { return false }
        // More than a whole slot behind (first frame, a pause, a slow camera): start over from
        // now instead of letting a burst of frames through to catch up.
        lastSlot = sinceSlot < 2 * minInterval ? lastSlot + minInterval : now
        return true
    }
}
