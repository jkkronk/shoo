import CoreVideo
import Foundation
import ImageIO
import QuartzCore

/// Runs detection on a serial queue: analyze (Vision) → ``DetectionPipeline`` →
/// ``DetectionResult``.
///
/// Frames arrive **already downscaled and owned** (the capture layer runs ``FrameDownscaler``
/// synchronously on the capture queue, where the source buffer is valid). This type is the
/// threading, coalescing and pacing glue. All detector state is touched **only** on
/// `detectionQueue`, except the mailbox, which has its own lock.
final class HandFaceDetector {
    /// Called on the detection queue with the verdict for a frame that was analyzed.
    typealias Completion = (DetectionResult) -> Void

    private struct Frame {
        let buffer: CVPixelBuffer
        let orientation: CGImagePropertyOrientation
        let timestamp: TimeInterval
        let completion: Completion
    }

    /// Analysis rate while no hand is in view. Nothing can happen until one shows up, and at
    /// this rate it's noticed within 0.2 s.
    static let idleFPS = 5
    /// How long after last seeing a hand to keep analyzing every frame.
    static let handLinger: TimeInterval = 2

    private let analyzer: FrameAnalyzing
    private let detectionQueue = DispatchQueue(label: AppInfo.bundleIdentifier + ".detection", qos: .userInitiated)

    /// Single-slot mailbox: only the newest frame waits while another is being analyzed, so a
    /// slow Mac drops frames instead of falling ever further behind. Guarded by `mailboxLock`.
    private var pendingFrame: Frame?
    private let mailboxLock = NSLock()

    // detectionQueue-only state ----------------------------------------------
    private var pipeline: DetectionPipeline
    private let idleThrottle = FrameThrottle(targetFPS: HandFaceDetector.idleFPS)
    private var lastHandTime = -TimeInterval.greatestFiniteMagnitude
    // ------------------------------------------------------------------------

    /// Injection point so tests can drive a `MockFrameAnalyzer`.
    init(analyzer: FrameAnalyzing = VisionFrameAnalyzer(),
         config: DetectorConfig = .default) {
        self.analyzer = analyzer
        self.pipeline = DetectionPipeline(config: config)
    }

    /// Swap the settings-derived tunables. Hops onto the detection queue so detector
    /// state isn't mutated cross-thread.
    func updateConfig(_ newConfig: DetectorConfig) {
        detectionQueue.async { [weak self] in
            self?.pipeline.config = newConfig
        }
    }

    /// Forget everything seen so far (e.g. when watching stops or pauses).
    func reset() {
        _ = takePendingFrame()
        detectionQueue.async { [weak self] in
            guard let self else { return }
            self.pipeline.reset()
            self.lastHandTime = -TimeInterval.greatestFiniteMagnitude
        }
    }

    /// Ingest one frame. `completion` is called on the detection queue for each frame that is
    /// analyzed; frames that are superseded, or skipped while no hand is around, don't call it.
    func process(_ pixelBuffer: CVPixelBuffer,
                 orientation: CGImagePropertyOrientation,
                 timestamp: TimeInterval = CACurrentMediaTime(),
                 completion: @escaping Completion) {
        let frame = Frame(
            buffer: pixelBuffer, orientation: orientation, timestamp: timestamp, completion: completion)
        mailboxLock.lock()
        let alreadyScheduled = pendingFrame != nil
        pendingFrame = frame
        mailboxLock.unlock()
        // The block queued for the frame we just replaced will pick this one up instead.
        guard !alreadyScheduled else { return }
        detectionQueue.async { [weak self] in
            guard let self, let frame = self.takePendingFrame() else { return }
            self.analyze(frame)
        }
    }

    /// The tunables in use, once every pending update has been applied. For tests.
    var currentConfig: DetectorConfig {
        detectionQueue.sync { pipeline.config }
    }

    /// Block until every frame handed over so far is done. For tests.
    func waitUntilIdle() {
        detectionQueue.sync {}
    }

    private func takePendingFrame() -> Frame? {
        mailboxLock.lock()
        defer { mailboxLock.unlock() }
        defer { pendingFrame = nil }
        return pendingFrame
    }

    // MARK: - Analysis (detectionQueue only)

    private func analyze(_ frame: Frame) {
        let handAround = frame.timestamp - lastHandTime < Self.handLinger
        // Always ask the throttle, so its schedule stays current while a hand is around too.
        let idleSlot = idleThrottle.shouldProcess(now: frame.timestamp)
        guard handAround || idleSlot else { return }

        let observation = analyzer.analyze(frame.buffer, orientation: frame.orientation)
        if !observation.hands.isEmpty { lastHandTime = frame.timestamp }
        frame.completion(pipeline.ingest(observation, at: frame.timestamp))
    }
}
