import XCTest
@testable import Homem

final class TranscriptPositionTests: XCTestCase {
    private let end = TranscriptViewport(height: 900, viewport: 460, gap: 1)
    private let earlier = TranscriptViewport(height: 900, viewport: 460, gap: 230)
    private func browsing() -> TranscriptPosition {
        var state = TranscriptPosition()
        state.measure(end, knownTurns: [])
        state.movement(true)
        state.measure(earlier, knownTurns: ["studio", "kyoto"])
        state.movement(false)
        return state
    }
    private func reply(_ id: String, _ number: Double, epoch: String? = "mock", snapshot: Int = 1, text: Bool = true) -> LiveReply {
        LiveReply(epoch: epoch, sequence: number, snapshotRevision: snapshot, id: id, hasText: text)
    }

    func testBrowsingSurvivesStreamingKeyboardAndOlderPages() {
        var state = browsing()
        XCTAssertFalse(state.following)
        let before = state.followRevision
        state.measure(.init(height: 1500, viewport: 460, gap: 830), knownTurns: [])
        state.measure(.init(height: 1500, viewport: 185, gap: 1105), knownTurns: [])
        state.measure(.init(height: 3900, viewport: 185, gap: 1105), knownTurns: [])
        state.measure(.init(height: 3900, viewport: 460, gap: 830), knownTurns: [])
        XCTAssertFalse(state.following)
        XCTAssertEqual(state.followRevision, before)
        XCTAssertFalse(state.newReply)
    }

    func testManualEndOrShortThreadClearsJump() {
        var state = browsing()
        state.observe(reply("later", 9), after: reply("studio", 8))
        XCTAssertTrue(state.newReply)
        state.measure(end, knownTurns: [])
        XCTAssertFalse(state.newReply)
        XCTAssertTrue(state.following)
        state.measure(.init(height: 70, viewport: 450, gap: 90), knownTurns: [])
        XCTAssertTrue(state.following)
        XCTAssertTrue(TranscriptPosition().following)
    }

    func testFollowGrowthAfterJumpWithoutAnimatingEachChunk() {
        var state = browsing()
        state.jump()
        XCTAssertTrue(state.following)
        let requested = state.jumpRevision
        XCTAssertEqual(requested, state.followRevision)
        state.measure(end, knownTurns: [])
        state.measure(.init(height: 1000, viewport: 460, gap: 100), knownTurns: [])
        XCTAssertGreaterThan(state.followRevision, requested)
        XCTAssertTrue(state.following)
        XCTAssertNotEqual(state.jumpRevision, state.followRevision)
    }

    func testLongJumpCoalescesIntermediateEstimatesAndFollowsSubsequentGrowth() {
        var state = browsing()
        state.measure(.init(height: 4512, viewport: 460, gap: 3900), knownTurns: [])
        state.jump()
        let target = state.followRevision
        XCTAssertEqual(state.longJumpRevision, target)
        for height in [4610, 4522, 4610, 4512] {
            state.measure(.init(height: CGFloat(height), viewport: 504, gap: 1020), knownTurns: [])
        }
        XCTAssertEqual(state.followRevision, target)
        XCTAssertTrue(state.following)
        state.measure(.init(height: 4512, viewport: 504, gap: 0), knownTurns: [])
        state.measure(.init(height: 4560, viewport: 504, gap: 48), knownTurns: [])
        XCTAssertEqual(state.followRevision, target + 1)
        XCTAssertTrue(state.following)
        state.movement(true)
        state.measure(.init(height: 4560, viewport: 504, gap: 3900), knownTurns: [])
        XCTAssertTrue(state.showsJump)
    }

    func testReaderCanInterruptDistantJump() {
        var state = browsing()
        state.measure(.init(height: 4300, viewport: 460, gap: 3750), knownTurns: [])
        state.jump()
        state.movement(true)
        state.measure(.init(height: 4310, viewport: 504, gap: 3620), knownTurns: [])
        state.movement(false)
        XCTAssertFalse(state.following)
        XCTAssertTrue(state.showsJump)
    }

    func testOnlyDistinctLiveTextTriggersNewReply() {
        var state = browsing()
        state.observe(reply("studio", 5), after: reply("studio", 4))
        state.observe(reply("kyoto", 6), after: reply("studio", 5))
        state.observe(reply("", 7), after: reply("kyoto", 6))
        state.observe(reply("tool", 8, text: false), after: reply("", 7))
        XCTAssertFalse(state.newReply)
        state.observe(reply("garden", 9), after: reply("tool", 8, text: false))
        XCTAssertTrue(state.newReply)
        state.resume()
        XCTAssertFalse(state.newReply)
        state.observe(reply("end", 10), after: reply("garden", 9))
        XCTAssertFalse(state.newReply)
    }

    func testSuppressSnapshotReconnectAndUncertainIdentity() {
        var state = browsing()
        state.observe(reply("synced", 20, snapshot: 2), after: reply("studio", 5))
        state.observe(reply("synced", 21, snapshot: 2), after: reply("synced", 20, snapshot: 2))
        state.observe(reply("reconnected", 22), after: reply("synced", 21, epoch: nil))
        state.observe(reply("reconnected", 23), after: reply("reconnected", 22))
        state.observe(reply("old", 7), after: reply("reconnected", 23))
        state.observe(reply("unknown", 2, epoch: nil), after: reply("old", 1, epoch: nil))
        XCTAssertFalse(state.newReply)
        XCTAssertFalse(state.following)
    }

    func testOrdinaryScrollOnOlderOSDetachesButResizeAloneDoesNot() {
        var state = TranscriptPosition()
        state.measure(end, knownTurns: [])
        state.measure(.init(height: 900, viewport: 240, gap: 220), knownTurns: [])
        XCTAssertTrue(state.following)
        state.measure(.init(height: 900, viewport: 240, gap: 0), knownTurns: [])
        state.measure(.init(height: 900, viewport: 240, gap: 120), knownTurns: ["studio"])
        XCTAssertFalse(state.following)
    }
}

extension TranscriptPositionTests {
    func testClosingKeyboardCanHideJumpWithoutResumingFollowing() {
        var state = browsing()
        XCTAssertTrue(state.showsJump)
        state.measure(.init(height: 900, viewport: 720, gap: -30), knownTurns: [])
        XCTAssertFalse(state.showsJump)
        XCTAssertFalse(state.following)
        state.measure(earlier, knownTurns: [])
        XCTAssertTrue(state.showsJump)
        XCTAssertFalse(state.following)
        state.movement(true)
        state.measure(end, knownTurns: [])
        state.movement(false)
        XCTAssertTrue(state.following)
    }

    func testPreserveOffsetInsideTallAnswerAndFallbackToNeighbor() {
        typealias Mark = TranscriptMark
        let old = ["studio": Mark(contentY: 250, screenY: -203, viewport: 560),
                   "next": Mark(contentY: 900, screenY: 447, viewport: 560)]
        let prepended = ["studio": Mark(contentY: 360, screenY: -93, viewport: 560)]
        XCTAssertEqual(Mark.correction(from: old, to: prepended), 563)
        XCTAssertEqual(Mark.correction(from: old, to: ["next": Mark(contentY: 960, screenY: 507, viewport: 560)]), 513)
        XCTAssertNil(Mark.correction(from: old, to: ["studio": Mark(contentY: 250, screenY: -320, viewport: 560)]))
        XCTAssertNil(Mark.correction(from: old, to: ["studio": Mark(contentY: 360, screenY: -203, viewport: 300)]))
        XCTAssertNil(Mark.correction(from: old, to: [:]))
    }
}
