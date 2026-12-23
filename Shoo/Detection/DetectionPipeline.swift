import Foundation

/// Everything the detector decides, minus Vision and threading: geometry → per-frame score →
/// temporal model, for a stream of ``FrameObservation``s.
///
/// Pure and synchronous, so tests can replay whole sessions through the same code that runs in
/// the app. ``HandFaceDetector`` drives it from the detection queue.
struct DetectionPipeline {
    /// How long to keep using the last known face when Vision loses it. A hand at the mouth
    /// covers much of the face, so this happens during exactly the gestures we look for.
    static let faceHold: TimeInterval = 1.5

    /// Settings-derived tunables. Swapping them keeps the temporal state.
    var config: DetectorConfig {
        get { gesture.config }
        set { gesture.config = newValue }
    }

    private var gesture: GestureDetector
    private var lastFace: (geometry: FaceGeometry, time: TimeInterval)?

    init(config: DetectorConfig = .default) {
        gesture = GestureDetector(config: config)
    }

    /// Feed what Vision saw at `time` (seconds, monotonic); returns the current verdict.
    mutating func ingest(_ observation: FrameObservation, at time: TimeInterval) -> DetectionResult {
        if let face = observation.face {
            lastFace = (FaceGeometry(landmarks: face), time)
        }
        return gesture.ingest(score(observation, at: time), at: time)
    }

    /// Forget everything seen so far.
    mutating func reset() {
        self = DetectionPipeline(config: config)
    }

    private func score(_ observation: FrameObservation, at time: TimeInterval) -> FrameScore {
        guard let lastFace, time - lastFace.time <= Self.faceHold else { return .zero }
        let analyzer = ProximityAnalyzer(
            contactDistance: config.contactDistance, minimumConfidence: config.minimumConfidence)
        return analyzer
            .frameScore(geometry: lastFace.geometry, fingertips: observation.allFingertips)
            // Suppress regions the user isn't watching so a disabled gesture can't arm.
            .masked(mouthEnabled: config.mouthEnabled, noseEnabled: config.noseEnabled)
    }
}
