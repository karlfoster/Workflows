import XCTest

final class FollowUpGateTests: XCTestCase {
    let email = UUID()      // the workflow that waits (Option-Command-E)
    let dubai = UUID()      // the second shortcut (Option-Command-2)
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    func testNothingElsePressedMeansTheWaitingWorkflowRuns() {
        var gate = FollowUpGate()
        gate.pressed(email, at: t0)
        XCTAssertFalse(gate.followUp(after: gate.cutoff(for: email), besides: email))
    }

    func testASecondShortcutAfterTheFirstCancelsIt() {
        var gate = FollowUpGate()
        gate.pressed(email, at: t0)
        let cutoff = gate.cutoff(for: email)
        gate.pressed(dubai, at: t0.addingTimeInterval(0.3))   // E, let go, then 2
        XCTAssertTrue(gate.followUp(after: cutoff, besides: email))
    }

    func testBothPressedTogetherCancelsItInEitherOrder() {
        var gate = FollowUpGate()
        gate.pressed(dubai, at: t0.addingTimeInterval(-0.1))  // 2 a moment before E
        gate.pressed(email, at: t0)
        XCTAssertTrue(gate.followUp(after: gate.cutoff(for: email), besides: email))
    }

    func testAnOldPressOfTheOtherShortcutDoesNotCancelIt() {
        var gate = FollowUpGate()
        gate.pressed(dubai, at: t0.addingTimeInterval(-5))    // 2 on its own earlier
        gate.pressed(email, at: t0)
        XCTAssertFalse(gate.followUp(after: gate.cutoff(for: email), besides: email))
    }

    func testItsOwnPressesNeverCancelIt() {
        var gate = FollowUpGate()
        gate.pressed(email, at: t0)
        let cutoff = gate.cutoff(for: email)
        gate.pressed(email, at: t0.addingTimeInterval(0.2))   // E again
        XCTAssertFalse(gate.followUp(after: cutoff, besides: email))
    }

    func testTheCutoffFollowsTheLatestPress() {
        var gate = FollowUpGate()
        gate.pressed(email, at: t0)
        gate.pressed(dubai, at: t0.addingTimeInterval(0.3))
        gate.pressed(email, at: t0.addingTimeInterval(10))    // a fresh E, ten seconds on
        XCTAssertFalse(gate.followUp(after: gate.cutoff(for: email), besides: email))
    }

    func testTheWindowCoversATypicalSecondPress() {
        // E and 2 are tapped about a quarter of a second apart; the wait must outlast that.
        XCTAssertGreaterThan(FollowUpGate.window, 0.3)
        XCTAssertLessThan(FollowUpGate.window, 0.6)
    }
}
