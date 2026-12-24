import Combine
import XCTest
@testable import Shoo

/// When the camera may run: snooze and active hours must turn it off (light included), and it
/// must come back when they end. Uses an isolated settings suite and an injected clock.
@MainActor
final class AppStateCaptureTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settings: AppSettings!
    private var camera: MockFrameSource!
    private var detector: HandFaceDetector!
    /// The injected clock. Starts on Wednesday 3 June 2026 at 12:00 local time.
    private var now = Date()

    override func setUp() {
        super.setUp()
        suiteName = "AppStateCaptureTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        settings = AppSettings(defaults: defaults)
        camera = MockFrameSource()
        detector = HandFaceDetector(analyzer: MockFrameAnalyzer(observation: FrameObservation()))
        now = at(day: 3, hour: 12)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func at(day: Int, hour: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour))!
    }

    /// An authorized app that is watching.
    private func watchingState() async -> AppState {
        let state = AppState(
            frameSource: camera, detector: detector, settings: settings, now: { [unowned self] in self.now })
        state.permissionProvider = { .authorized }
        state.isWatching = true
        await state.ensurePermissionThenStart()
        return state
    }

    /// Let work queued on the main queue (settings observers) run.
    private func settle() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    // MARK: - Snooze

    func testSnoozeTurnsTheCameraOffAndResumeTurnsItOn() async {
        let state = await watchingState()
        XCTAssertEqual(camera.pauseReasons, [])
        state.snooze(for: 15)
        XCTAssertEqual(camera.pauseReasons, [.snoozed])
        state.resume()
        XCTAssertEqual(camera.pauseReasons, [])
    }

    func testCameraComesBackWhenTheSnoozeExpires() async {
        let state = await watchingState()
        state.snooze(for: 15)
        now += 16 * 60
        state.refreshTimedState()
        XCTAssertEqual(camera.pauseReasons, [])
        XCTAssertEqual(state.effectiveState, .watching)
    }

    /// `stop()` clears the pause reasons, so starting again has to put them back.
    func testRestartingWhileSnoozedKeepsTheCameraOff() async {
        let state = await watchingState()
        state.snooze(for: 15)
        state.stopWatching()
        XCTAssertEqual(camera.pauseReasons, [])
        state.isWatching = true
        await state.ensurePermissionThenStart()
        XCTAssertEqual(camera.pauseReasons, [.snoozed])
    }

    // MARK: - Active hours

    func testCameraIsOffOutsideActiveHours() async {
        settings.scheduleEnabled = true  // 09:00–17:00, every day
        let state = await watchingState()
        XCTAssertEqual(camera.pauseReasons, [])

        now = at(day: 3, hour: 18)
        state.refreshTimedState()
        XCTAssertEqual(camera.pauseReasons, [.outsideSchedule])
        XCTAssertEqual(state.effectiveState, .outsideSchedule)

        now = at(day: 4, hour: 10)
        state.refreshTimedState()
        XCTAssertEqual(camera.pauseReasons, [])
        XCTAssertEqual(state.effectiveState, .watching)
    }

    func testLaunchingOutsideActiveHoursKeepsTheCameraOff() async {
        settings.scheduleEnabled = true
        now = at(day: 3, hour: 20)
        _ = await watchingState()
        XCTAssertEqual(camera.pauseReasons, [.outsideSchedule])
    }

    func testWatchAnywayLastsUntilTheNextBoundary() async {
        settings.scheduleEnabled = true
        now = at(day: 3, hour: 20)
        let state = await watchingState()

        state.overrideSchedule()
        XCTAssertEqual(camera.pauseReasons, [])
        XCTAssertEqual(state.effectiveState, .watching)

        // The next morning the schedule takes over again: on during the day, off after it.
        now = at(day: 4, hour: 9)
        state.refreshTimedState()
        XCTAssertNil(state.scheduleOverrideUntil)
        XCTAssertEqual(camera.pauseReasons, [])
        now = at(day: 4, hour: 17)
        state.refreshTimedState()
        XCTAssertEqual(camera.pauseReasons, [.outsideSchedule])
    }

    /// On a day off, the override must not run out at the hour the schedule would have started.
    func testWatchAnywayOnAnInactiveDaySurvivesTheUsualStartTime() async {
        settings.scheduleEnabled = true
        settings.activeWeekdays = .weekdays
        now = at(day: 6, hour: 8)  // Saturday
        let state = await watchingState()
        state.overrideSchedule()
        now = at(day: 6, hour: 11)
        state.refreshTimedState()
        XCTAssertEqual(state.effectiveState, .watching)
    }

    func testWatchAnywayStartsWatching() async {
        settings.scheduleEnabled = true
        now = at(day: 3, hour: 20)
        let state = await watchingState()
        state.stopWatching()
        state.overrideSchedule()
        XCTAssertTrue(state.isWatching)
    }

    // MARK: - Settings take effect

    /// `@Published` announces a change before making it; the observers must act on the new value.
    func testScheduleChangesApplyImmediately() async {
        let state = await watchingState()
        now = at(day: 3, hour: 20)
        settings.scheduleEnabled = true
        await settle()
        XCTAssertEqual(camera.pauseReasons, [.outsideSchedule])
        settings.activeEndMinutes = 22 * 60
        await settle()
        XCTAssertEqual(camera.pauseReasons, [])
        XCTAssertEqual(state.nextBoundaryDate(), at(day: 3, hour: 22))
    }

    func testWatchedGestureChangesReachTheDetector() async {
        let state = await watchingState()
        await settle()
        XCTAssertTrue(detector.currentConfig.mouthEnabled)
        settings.watchedGestures = [.nosePicking]
        await settle()
        XCTAssertFalse(detector.currentConfig.mouthEnabled)
        XCTAssertTrue(detector.currentConfig.noseEnabled)
        withExtendedLifetime(state) {}
    }

    func testPickedCameraReachesTheFrameSource() async {
        settings.preferredCameraID = "webcam"
        let state = await watchingState()
        XCTAssertEqual(camera.selectedCameraID, "webcam")
        settings.preferredCameraID = nil
        XCTAssertNil(camera.selectedCameraID)
        withExtendedLifetime(state) {}
    }
}
