import XCTest
@testable import Shoo

/// Tests the pure pause-reason reference counting and basic state-machine semantics
/// that drive ``CameraController``'s run-only-when-empty policy — without hardware.
final class CameraSessionStateTests: XCTestCase {
    func testEmptySetIsNotPaused() {
        let set = PauseReasonSet()
        XCTAssertFalse(set.isPaused)
        XCTAssertNil(set.primaryReason)
    }

    func testOverlappingReasonsStayPausedUntilBothClear() {
        var set = PauseReasonSet()
        set.insert(.screenLocked)
        set.insert(.displayAsleep)
        XCTAssertTrue(set.isPaused)

        // Clearing one reason must NOT resume while the other remains.
        set.remove(.screenLocked)
        XCTAssertTrue(set.isPaused, "Should stay paused while display is still asleep")

        // Clearing the last reason resumes.
        set.remove(.displayAsleep)
        XCTAssertFalse(set.isPaused)
    }

    func testRemovingUnknownReasonIsHarmless() {
        var set = PauseReasonSet()
        set.insert(.thermal)
        set.remove(.lowPower)  // never inserted
        XCTAssertTrue(set.isPaused)
        set.remove(.thermal)
        XCTAssertFalse(set.isPaused)
    }

    func testInsertingSameReasonTwiceIsIdempotent() {
        var set = PauseReasonSet()
        set.insert(.systemAsleep)
        set.insert(.systemAsleep)
        set.remove(.systemAsleep)
        XCTAssertFalse(set.isPaused, "Single remove should clear an idempotent insert")
    }

    /// Callers repeat themselves (a thermal update that changes nothing, say); only a real change
    /// may touch the session.
    func testReportsWhetherAnythingChanged() {
        var set = PauseReasonSet()
        XCTAssertFalse(set.remove(.thermal))
        XCTAssertTrue(set.insert(.thermal))
        XCTAssertFalse(set.insert(.thermal))
        XCTAssertTrue(set.remove(.thermal))
        XCTAssertFalse(set.remove(.thermal))
    }

    func testClearRemovesAllReasons() {
        var set = PauseReasonSet()
        set.insert(.screenLocked)
        set.insert(.thermal)
        set.clear()
        XCTAssertFalse(set.isPaused)
    }

    /// The user's own choices explain a paused camera better than the state of the machine, and
    /// the answer mustn't depend on the order in which the reasons arrived.
    func testPrimaryReasonIsStableAndPrefersTheUsersOwn() {
        var set = PauseReasonSet()
        set.insert(.lowPower)
        set.insert(.screenLocked)
        XCTAssertEqual(set.primaryReason, .screenLocked)
        set.insert(.snoozed)
        XCTAssertEqual(set.primaryReason, .snoozed)
        set.remove(.snoozed)
        XCTAssertEqual(set.primaryReason, .screenLocked)
    }

    func testStateEquality() {
        XCTAssertEqual(CameraSessionState.running, .running)
        XCTAssertEqual(CameraSessionState.pausedAuto(.thermal), .pausedAuto(.thermal))
        XCTAssertNotEqual(CameraSessionState.pausedAuto(.thermal), .pausedAuto(.lowPower))
        XCTAssertEqual(CameraSessionState.noPermission(.denied), .noPermission(.denied))
        XCTAssertNotEqual(CameraSessionState.noPermission(.denied), .noPermission(.restricted))
        XCTAssertEqual(CameraSessionState.interrupted("x"), .interrupted("x"))
        XCTAssertNotEqual(CameraSessionState.interrupted("x"), .interrupted("y"))
    }

    func testPauseReasonDescriptionsAreNonEmpty() {
        for reason in CameraSessionState.PauseReason.allCases {
            XCTAssertFalse(reason.description.isEmpty)
        }
    }
}
