import XCTest
@testable import Shoo

/// Records `present`/`dismiss` calls so the state-machine tests can assert fire counts and
/// escalation levels without any AppKit.
@MainActor
private final class StubPresenter: AlertPresenting {
    private(set) var presentedLevels: [EscalationLevel] = []
    private(set) var dismissCount = 0

    func present(level: EscalationLevel) { presentedLevels.append(level) }
    func dismiss() { dismissCount += 1 }
}

/// Exercises ``AlertManager``'s transitions with an injected, controllable clock.
@MainActor
final class AlertManagerStateMachineTests: XCTestCase {
    private var now = Date(timeIntervalSinceReferenceDate: 0)
    private var presenter: StubPresenter!
    private var stats: CatchStatsStore!
    private var manager: AlertManager!
    private let cooldown: TimeInterval = 5

    override func setUp() {
        super.setUp()
        now = Date(timeIntervalSinceReferenceDate: 0)
        presenter = StubPresenter()
        let defaults = UserDefaults(suiteName: "AlertManagerStateMachineTests-\(UUID())")!
        stats = CatchStatsStore(defaults: defaults, key: "catchStats", clock: { [unowned self] in self.now })
        manager = AlertManager(presenter: presenter, stats: stats, clock: { [unowned self] in self.now })
    }

    private func feed(_ contact: Bool, count: Int = 1) {
        let result: DetectionResult = contact ? .mouthContact(confidence: 0.9) : .none
        for _ in 0..<count {
            manager.handleDetection(result, cooldown: cooldown)
        }
    }

    private func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }

    // MARK: - Firing

    /// The detector only reports a contact once it has lasted, so there's nothing left to wait for.
    func testFiresAsSoonAsAContactIsReported() {
        feed(false, count: 5)
        XCTAssertTrue(presenter.presentedLevels.isEmpty)
        feed(true)
        XCTAssertEqual(presenter.presentedLevels, [.first])
    }

    func testOneTouchFiresOnceUntilTheCooldownEnds() {
        feed(true, count: 50)
        XCTAssertEqual(presenter.presentedLevels, [.first])
    }

    // MARK: - Cooldown

    func testCooldownSuppressesReFireUntilElapsed() {
        feed(true)  // fire #1
        XCTAssertEqual(presenter.presentedLevels.count, 1)

        advance(cooldown - 1)
        feed(true)  // still cooling down
        XCTAssertEqual(presenter.presentedLevels.count, 1, "should not re-fire during cooldown")

        advance(2)  // now past cooldown
        feed(true)  // first frame past cooldown re-fires
        XCTAssertEqual(presenter.presentedLevels.count, 2)
    }

    /// The reminder worked and the hand went away; touching again later is a new touch, not an
    /// ignored reminder, however soon it comes.
    func testANewTouchAfterAReleaseDuringCooldownIsNotAnIgnoredReminder() {
        manager.escalationThreshold = 1
        feed(true)
        advance(1)
        feed(false)
        advance(1)
        feed(true, count: 3)
        XCTAssertEqual(presenter.presentedLevels, [.first], "still cooling down")
        advance(cooldown)
        feed(true)
        XCTAssertEqual(presenter.presentedLevels, [.first, .first], "must not escalate")
    }

    func testReleaseDuringCooldownThenNothingReturnsToIdle() {
        feed(true)
        feed(false)
        advance(cooldown + 1)
        feed(false)
        XCTAssertEqual(manager.state, .idle)
        XCTAssertEqual(presenter.presentedLevels, [.first])
    }

    func testTickDrainsElapsedCooldownWithoutFrames() {
        feed(true)  // fire → enter cooldown
        XCTAssertEqual(presenter.presentedLevels, [.first])

        // Frames stop (e.g. watching stopped). Before cooldown elapses, tick keeps cooling.
        advance(2)
        manager.tick(now: now)
        guard case .cooldown = manager.state else {
            return XCTFail("should still be cooling down")
        }

        // Once elapsed, tick drains to idle so we don't stay stuck in cooldown.
        advance(cooldown)  // now well past the cooldown deadline
        manager.tick(now: now)
        XCTAssertEqual(manager.state, .idle)
    }

    func testEachFireRecordsExactlyOneCatch() {
        feed(true)
        XCTAssertEqual(stats.count(on: now), 1)
        advance(cooldown + 1)
        feed(true)
        XCTAssertEqual(stats.count(on: now), 2)
    }

    // MARK: - Snooze

    func testSnoozeIgnoresFramesUntilExpiryThenResumes() {
        manager.snooze(minutes: 5)
        XCTAssertEqual(presenter.dismissCount, 1, "snooze dismisses any current overlay")
        feed(true, count: 10)
        XCTAssertTrue(presenter.presentedLevels.isEmpty, "frames ignored while snoozed")

        advance(5 * 60 + 1)
        manager.tick()  // expire snooze → idle
        feed(true)
        XCTAssertEqual(presenter.presentedLevels, [.first], "resumes firing after snooze expiry")
    }

    // MARK: - Pause

    func testPauseIgnoresFramesUntilResume() {
        manager.pause()
        feed(true, count: 10)
        XCTAssertTrue(presenter.presentedLevels.isEmpty, "frames ignored while paused")

        manager.resume()
        feed(true)
        XCTAssertEqual(presenter.presentedLevels, [.first])
    }

    // MARK: - Escalation

    func testEscalatesToPersistentAfterIgnoredCycles() {
        manager.escalationThreshold = 2

        feed(true)  // fire #1 (.first), enter cooldown
        XCTAssertEqual(presenter.presentedLevels.last, .first)

        // Keep touching across the cooldown; the next frame past cooldown re-fires.
        advance(cooldown + 1)
        feed(true)  // ignoredCycles = 1, still .first
        XCTAssertEqual(presenter.presentedLevels.last, .first)

        advance(cooldown + 1)
        feed(true)  // ignoredCycles = 2 → .persistent
        XCTAssertEqual(presenter.presentedLevels.last, .persistent)
    }

    func testCleanReleaseResetsEscalation() {
        manager.escalationThreshold = 2

        feed(true)              // fire #1
        advance(cooldown + 1)
        feed(true)                        // ignoredCycles = 1
        advance(cooldown + 1)
        feed(true)                        // ignoredCycles = 2 → .persistent
        XCTAssertEqual(presenter.presentedLevels.last, .persistent)

        // A clean release resets escalation back to .first.
        advance(cooldown + 1)
        feed(false)                       // released → idle, escalation reset
        feed(true)              // fresh fire should be .first again
        XCTAssertEqual(presenter.presentedLevels.last, .first)
    }

    // MARK: - Debug fire

    func testDebugFirePresentsFirstLevel() {
        manager.fire()
        XCTAssertEqual(presenter.presentedLevels, [.first])
    }
}
