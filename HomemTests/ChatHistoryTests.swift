import XCTest
@testable import Homem

@MainActor final class ChatHistoryTests: XCTestCase {
    override func tearDown() { StubURLProtocol.handler = nil; super.tearDown() }

    private func model(approvalWriter: (@MainActor (JSONValue) async throws -> Void)? = nil) -> ChatModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return ChatModel(api: APIClient(baseURL: URL(string: "https://history.invalid/api")!, session: URLSession(configuration: config)), botID: "bot", sessionID: "session", approvalWriter: approvalWriter)
    }
    private func turn(_ id: Int, text: String = "Original") -> JSONValue {
        ["id": .number(Double(id)), "turn_id": .string("turn-\(id)"), "role": "user", "turn_position": .number(Double(id)), "text": .string(text)]
    }
    func testRecentAndEarlierRetriesReplayOnlyTheFailedHistoryGET() async throws {
        let chat = model()
        chat.draft = "Compare Friday too"
        chat.error = "Attachment failed"
        chat.queue.items = [ChatQueuedMessage(value: ["item_id": "queued"], kind: .followUp)]
        let recent = (3...52).map { turn($0) }
        let earlier = [turn(1), turn(2), turn(3, text: "Stale overlap")]
        let recentData = try JSONValue.object(["items": .array(recent)]).encoded
        let earlierData = try JSONValue.object(["items": .array(earlier)]).encoded
        var requests: [URLRequest] = []
        StubURLProtocol.handler = { request in
            requests.append(request)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/bots/bot/messages")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "session_id" }?.value, "session")
            XCTAssertEqual(query.first { $0.name == "limit" }?.value, "50")
            let older = [3, 4].contains(requests.count)
            XCTAssertEqual(query.first { $0.name == "before_message_id" }?.value, older ? "3" : nil)
            switch requests.count {
            case 2: return (200, recentData)
            case 4: return (200, earlierData)
            default: return (503, Data("{}".utf8))
            }
        }

        await chat.loadHistory()
        XCTAssertFalse(chat.historyLoaded)
        XCTAssertNotNil(chat.historyFailure)
        XCTAssertNil(chat.earlierFailure)
        XCTAssertEqual(chat.draft, "Compare Friday too")
        await chat.retryHistory(older: false)
        XCTAssertTrue(chat.historyLoaded)
        XCTAssertNil(chat.historyFailure)
        XCTAssertEqual(chat.history, recent)
        XCTAssertTrue(chat.hasMore)

        await chat.loadHistory(older: true)
        XCTAssertNotNil(chat.earlierFailure)
        XCTAssertNil(chat.historyFailure)
        XCTAssertEqual(chat.history, recent)
        XCTAssertTrue(chat.hasMore)
        XCTAssertEqual(chat.draft, "Compare Friday too")
        await chat.retryHistory(older: true)
        XCTAssertNil(chat.earlierFailure)
        XCTAssertFalse(chat.hasMore)
        let all = [turn(1), turn(2)] + recent
        XCTAssertEqual(chat.history, all)

        await chat.retryHistory(older: true) // stale buttons cannot start another read
        await chat.retryHistory(older: false)
        await chat.loadHistory() // later background refresh fails
        XCTAssertTrue(chat.historyLoaded)
        XCTAssertNotNil(chat.historyFailure)
        XCTAssertEqual(chat.history, all)
        XCTAssertEqual(chat.error, "Attachment failed")
        XCTAssertEqual(chat.draft, "Compare Friday too")
        XCTAssertTrue(chat.pending.isEmpty)
        XCTAssertEqual(chat.queue.items.map(\.itemID), ["queued"])
        XCTAssertEqual(chat.localSendRevision, 0)
        XCTAssertFalse(chat.loading)
        XCTAssertEqual(requests.count, 5)
        guard requests.count == 5 else { return }
        XCTAssertEqual(requests[0].url, requests[1].url)
        XCTAssertEqual(requests[2].url, requests[3].url)
    }
    func testWaitingOrLostSubscriptionDoesNotClaimWorkingInSidebar() {
        var state = ConversationRunState()
        _ = state.apply(["type": "runtime_snapshot", "snapshot": ["epoch": "one", "seq": 1, "current_run_view": ["status": "running"]]])
        XCTAssertTrue(state.working)
        _ = state.apply(["type": "runtime_delta", "epoch": "one", "seq": 2, "delta": ["run": ["status": "waiting_decision"]]])
        XCTAssertTrue(state.active)
        XCTAssertFalse(state.working)
        _ = state.apply(["type": "runtime_delta", "epoch": "one", "seq": 3, "delta": ["current_run_view": ["status": "running"]]])
        XCTAssertTrue(state.working)
        _ = state.apply(["type": "runtime_dropped"])
        XCTAssertFalse(state.working)
    }
    func testActionableStatusNeedsLivePermissionAndARealDecision() {
        let chat = model()
        chat.connection = "Connected"
        chat.pending = [["turn_id": "outbox"]]
        XCTAssertNil(chat.activityLabel)
        chat.runtime.run = ["status": "running"]
        XCTAssertEqual(chat.activityLabel, "Working…".localized)
        chat.runtime.run = ["status": "waiting_decision", "messages": [["approval": ["status": "pending", "approval_id": "a", "can_approve": false]]]]
        XCTAssertEqual(chat.activityLabel, "Waiting for a response".localized)
        chat.runtime.run["messages"] = [["approval": ["status": "pending", "approval_id": "a", "can_approve": true]]]
        XCTAssertEqual(chat.activityLabel, "Waiting for your response".localized)
        chat.runtime.run["messages"] = [["user_input": ["status": "pending", "user_input_id": "q", "can_respond": true, "questions": []]]]
        XCTAssertEqual(chat.activityLabel, "Waiting for a response".localized)
        chat.runtime.run["messages"] = [["user_input": ["status": "pending", "user_input_id": "q", "can_respond": true, "questions": [["id": "choice"]]]]]
        XCTAssertEqual(chat.activityLabel, "Waiting for your response".localized)
        chat.connection = "Reconnecting"
        XCTAssertNil(chat.activityLabel)
        chat.connection = "Connected"
        chat.runtime.needsSnapshot = true
        XCTAssertNil(chat.activityLabel)
    }
    private var permission: JSONValue { ["approval_id": "permission", "status": "pending", "can_approve": true] }
    func testPermissionIsNotACompletedToolResult() {
        var write: JSONValue = ["type": "tool", "name": "write", "running": false, "approval": permission]
        XCTAssertEqual(ToolActivityStatus.resolve(write), .pending)
        write["approval"]["status"] = "approved"
        XCTAssertEqual(ToolActivityStatus.resolve(write), .unconfirmed)
        write["running"] = true
        XCTAssertEqual(ToolActivityStatus.resolve(write), .running)
        write["output"] = ["ok": true]
        XCTAssertEqual(ToolActivityStatus.resolve(write), .running)
        write["running"] = false
        XCTAssertEqual(ToolActivityStatus.resolve(write), .succeeded)

        let command: JSONValue = ["type": "tool", "name": "exec", "running": false, "output": ["exit_code": 0]]
        XCTAssertEqual(ToolActivityStatus.group([write, command]), .succeeded)
        XCTAssertEqual(ToolActivityStatus.group([]), .unconfirmed)
        let cases: [(JSONValue, ToolActivityStatus)] = [
            (["approval": permission], .pending), (["approval": ["status": "rejected"]], .failed),
            (["user_input": ["status": "pending"]], .pending), (["status": "waiting_decision"], .pending),
            (["running": .null], .unconfirmed), (["running": true], .running), (["partial": true], .unconfirmed),
            (["output": [:]], .unconfirmed), (["output": "Saved"], .unconfirmed), (["output": ["content": "Saved"]], .unconfirmed),
            (["output": ["isError": false]], .unconfirmed), (["output": ["structuredContent": ["ok": true]]], .succeeded),
            (["output": ["ok": true, "isError": true]], .failed),
            (["output": ["ok": true, "structuredContent": ["isError": true]]], .failed),
            (["output": ["ok": true, "is_error": true]], .failed),
            (["output": ["ok": true, "status": "failed"]], .failed), (["status": "cancelled"], .failed)
        ]
        for (changes, expected) in cases {
            var other = write
            for (key, value) in changes.object { other[key] = value }
            XCTAssertEqual(ToolActivityStatus.resolve(other), expected, changes.pretty)
            XCTAssertEqual(ToolActivityStatus.group([command, other]), expected, changes.pretty)
        }
    }
    private func snapshot(_ approval: JSONValue, run: String = "run") -> JSONValue {
        ["type": "runtime_snapshot", "session_id": "session", "snapshot": ["epoch": "epoch", "seq": 1,
         "current_run_view": ["run_id": .string(run), "status": "waiting_decision", "messages": [["approval": approval]]]]]
    }
    func testApprovalNeedsFreshSnapshotCurrentPermissionAndValidOption() async {
        var frames: [JSONValue] = []
        let chat = model { frames.append($0) }
        defer { chat.queue.stop() }
        var request = permission
        request["options"] = [["id": "no", "kind": "reject_once"]]
        chat.connection = "Connected"
        chat.runtime.run = snapshot(request)["snapshot"]["current_run_view"]
        XCTAssertFalse(chat.canRespond(to: request))
        await chat.handle(snapshot(request))
        XCTAssertTrue(chat.canRespond(to: request))
        XCTAssertFalse(chat.canRespond(to: permission))
        await chat.respond(to: request, decision: "approve", option: "no")
        await chat.respond(to: request, decision: "reject", option: "other")
        await chat.respond(to: request, decision: "approve")
        XCTAssertTrue(frames.isEmpty)
        await chat.respond(to: request, decision: "reject", option: "no")
        XCTAssertEqual(frames.first?["option_id"], "no")
        XCTAssertEqual(frames.first?["run_id"], "run")
        chat.connection = "Reconnecting"
        chat.connection = "Connected"
        XCTAssertFalse(chat.canRespond(to: request))
        await chat.handle(snapshot(request, run: "new"))
        XCTAssertEqual(frames.count, 1)
        var forbidden = request
        forbidden["can_approve"] = false
        await chat.handle(snapshot(forbidden))
        XCTAssertFalse(chat.canRespond(to: forbidden))
        XCTAssertFalse(chat.canRespond(to: request))
        chat.stop()
        XCTAssertTrue(chat.runtime.needsSnapshot)
    }
    func testReconnectTapIsNeverEnqueuedAndDoubleTapWritesOnlyOnce() async {
        var frames: [JSONValue] = []
        let chat = model { frames.append($0) }
        defer { chat.queue.stop() }
        chat.connection = "Connected"
        await chat.handle(snapshot(permission))
        XCTAssertTrue(chat.canRespond(to: permission))
        chat.connection = "Reconnecting"
        await chat.respond(to: permission, decision: "approve")
        chat.connection = "Connected"
        await chat.respond(to: permission, decision: "approve") // no fresh snapshot yet
        await chat.handle(snapshot(permission))
        XCTAssertTrue(frames.isEmpty)
        XCTAssertTrue(chat.canRespond(to: permission))
        await chat.respond(to: permission, decision: "reject")
        await chat.respond(to: permission, decision: "reject")
        await chat.respond(to: permission, decision: "approve")
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?["type"], "tool_approval_response")
        XCTAssertEqual(frames.first?["decision"], "reject")
    }
    func testApprovalLocksBothActionsAndReplaysOnlyAfterMatchingSnapshot() async throws {
        var frames: [JSONValue] = []
        let chat = model { frames.append($0) }
        defer { chat.queue.stop() }
        chat.connection = "Connected"
        await chat.handle(snapshot(permission))
        await chat.respond(to: permission, decision: "approve")
        await chat.respond(to: permission, decision: "reject")
        XCTAssertFalse(chat.canRespond(to: permission))
        let first = try XCTUnwrap(frames.first)
        chat.connection = "Reconnecting"
        chat.connection = "Connected"
        XCTAssertEqual(frames.count, 1)
        await chat.handle(snapshot(permission))
        await chat.handle(snapshot(permission))
        XCTAssertEqual(frames, [first, first])
        await chat.handle(["type": "control_ack", "control_id": first["control_id"], "applied": false, "code": "rejected"])
        XCTAssertTrue(chat.canRespond(to: permission))
        await chat.respond(to: permission, decision: "reject")
        let retry = try XCTUnwrap(frames.last)
        XCTAssertNotEqual(retry["control_id"], first["control_id"])
        await chat.handle(["type": "control_ack", "control_id": retry["control_id"], "applied": true])
        chat.connection = "Reconnecting"
        chat.connection = "Connected"
        await chat.handle(snapshot(permission))
        XCTAssertFalse(chat.canRespond(to: permission))
        XCTAssertEqual(frames.count, 3)
        var resolved = permission
        resolved["status"] = "rejected"
        await chat.handle(snapshot(resolved))
        XCTAssertFalse(chat.canRespond(to: permission))
    }
    func testFailedApprovalUnlocksButStaleErrorAfterStopDoesNotSurface() async {
        let chat = model { _ in throw URLError(.cannotConnectToHost) }
        chat.connection = "Connected"
        await chat.handle(snapshot(permission))
        await chat.respond(to: permission, decision: "approve")
        XCTAssertTrue(chat.canRespond(to: permission))
        XCTAssertNotNil(chat.error)
        chat.queue.stop()
        var disconnect: (() -> Void)?
        let stopped = model { _ in disconnect?(); throw URLError(.cancelled) }
        disconnect = { [weak stopped] in stopped?.stop() }
        stopped.connection = "Connected"
        await stopped.handle(snapshot(permission))
        await stopped.respond(to: permission, decision: "approve")
        XCTAssertFalse(stopped.canRespond(to: permission))
        XCTAssertNil(stopped.error)
    }
    func testOnlySuccessfulEmptyListCountsAsLoaded() async {
        let chat = model()
        StubURLProtocol.handler = { _ in (200, Data("{}".utf8)) }
        await chat.loadHistory()
        XCTAssertFalse(chat.historyLoaded)
        XCTAssertNotNil(chat.historyFailure)
        XCTAssertNil(chat.error)
        StubURLProtocol.handler = { _ in XCTFail("No cursor or explicit retry yet"); return (500, Data()) }
        await chat.loadHistory(older: true)
        await chat.retryHistory(older: true)
        let snapshot: JSONValue = ["type": "runtime_snapshot", "snapshot": ["epoch": "e", "seq": 1]]
        await chat.handle(snapshot)
        await chat.handle(snapshot)
        chat.queue.stop()
        XCTAssertEqual(chat.runtime.snapshotRevision, 2)
        XCTAssertNotNil(chat.historyFailure)
        StubURLProtocol.handler = { _ in (200, Data(#"{"items":[]}"#.utf8)) }
        await chat.retryHistory(older: false)
        XCTAssertTrue(chat.historyLoaded)
        XCTAssertTrue(chat.visibleTurns.isEmpty)
        XCTAssertNil(chat.historyFailure)
    }
    func testCompletedReplySurvivesRefreshFailureAndNextRun() async throws {
        let chat = model()
        defer { chat.queue.stop() }
        let first = turn(1), second = turn(2)
        let edited: JSONValue = ["turn_id": "turn-1", "turn_position": 1, "role": "assistant", "messages": [["type": "text", "content": "Edited"]]]
        let recovered = try JSONValue.array([first, edited, second]).encoded
        var reads = 0
        StubURLProtocol.handler = { request in
            if request.url?.path.hasSuffix("/queue") == true { return (200, Data("{}".utf8)) }
            XCTAssertEqual(request.url?.path, "/api/bots/bot/messages")
            reads += 1
            switch reads {
            case 1, 4: return (200, Data("[]".utf8))
            case 2: return (503, Data("{}".utf8))
            default: return (200, recovered)
            }
        }
        await chat.loadHistory()
        let answer: JSONValue = ["id": 1, "type": "text", "content": "First reply"]
        let result: JSONValue = ["id": 2, "type": "tool", "running": false, "output": ["ok": true]]
        let file: JSONValue = ["id": 3, "type": "attachments", "attachments": [["name": "note.txt"]]]
        await chat.handle(["type": "runtime_snapshot", "snapshot": ["epoch": "e", "seq": 1, "current_run_view": [
            "run_id": "one", "status": "running", "turn_id": "turn-1", "request_user_turn": first,
            "messages": [answer, result, file, ["id": 4, "type": "tool", "approval": permission],
                         ["id": 5, "type": "tool", "user_input": ["status": "pending"]]]
        ]]])
        await chat.handle(["type": "runtime_delta", "epoch": "e", "seq": 2, "delta": ["run": ["status": "completed"]]])
        XCTAssertNotNil(chat.historyFailure)
        XCTAssertTrue(chat.history.isEmpty)
        XCTAssertEqual(chat.visibleTurns.last?["messages"], .array([answer, result, file]))

        await chat.handle(["type": "runtime_delta", "epoch": "e", "seq": 3, "delta": ["run": [
            "run_id": "two", "status": "running", "turn_id": "turn-2", "request_user_turn": second
        ]]])
        XCTAssertEqual(chat.visibleTurns.map(\.chatTurnID), ["turn-1|user", "turn-1|assistant", "turn-2|user"])
        XCTAssertEqual(chat.visibleTurns.first { $0["role"] == "assistant" }?["messages"], .array([answer, result, file]))
        await chat.handle(["type": "runtime_delta", "epoch": "e", "seq": 4, "delta": ["run": ["status": "completed"],
            "message_appends": [["id": 1, "type": "text", "content": "Second reply"]]]])
        XCTAssertEqual(reads, 3)
        XCTAssertNil(chat.historyFailure)
        XCTAssertEqual(chat.visibleTurns, [first, edited, second])
        await chat.loadHistory()
        XCTAssertTrue(chat.visibleTurns.isEmpty)
    }
    func testFailedReplyRetainsErrorButNotAnUnfinishedAnswer() async {
        let chat = model()
        defer { chat.queue.stop() }
        StubURLProtocol.handler = { _ in (503, Data("{}".utf8)) }
        let error: JSONValue = ["id": 2, "type": "error", "content": "Run failed"]
        await chat.handle(["type": "runtime_snapshot", "snapshot": ["seq": 1, "current_run_view": [
            "run_id": "one", "status": "running", "turn_id": "turn-1",
            "messages": [["id": 1, "type": "text", "content": "Not final"]]
        ]]])
        await chat.handle(["type": "runtime_delta", "seq": 2, "delta": ["run": ["status": "failed"], "message_upserts": [error]]])
        XCTAssertNotNil(chat.historyFailure)
        XCTAssertEqual(chat.visibleTurns.last?["messages"], .array([error]))
    }
    func testLoadingOlderMessagesDoesNotChangeLatestTurnOrDuplicateBoundary() async throws {
        let chat = model()
        chat.history = [turn(3), turn(4)]
        let latest = chat.latestTurnID
        StubURLProtocol.handler = { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "before_message_id" }?.value, "3")
            return (200, try JSONValue.array([self.turn(3), self.turn(2), self.turn(1), self.turn(1)]).encoded)
        }
        await chat.loadHistory(older: true)
        XCTAssertEqual(chat.history.map { $0["turn_id"].string }, ["turn-1", "turn-2", "turn-3", "turn-4"])
        XCTAssertEqual(chat.latestTurnID, latest)
        XCTAssertFalse(chat.hasMore)
    }
    func testRecentPageDeduplicatesRowsButKeepsBothRolesForATurn() async throws {
        let chat = model()
        let user = turn(1)
        var duplicate = user
        duplicate["id"] = "other-message-id"
        var assistant = user
        assistant["role"] = "assistant"
        let data = try JSONValue.array([user, duplicate, assistant, assistant]).encoded
        StubURLProtocol.handler = { _ in (200, data) }
        await chat.loadHistory()
        await chat.loadHistory()
        XCTAssertEqual(chat.visibleTurns.map(\.chatTurnID), ["turn-1|user", "turn-1|assistant"])
    }
    func testReconnectPreservesEarlierPagesAndReplacesEditedTail() async throws {
        let chat = model()
        chat.history = (1...60).map { turn($0) }
        chat.hasMore = true
        StubURLProtocol.handler = { _ in (200, try JSONValue.array((11...61).map { self.turn($0, text: "Updated") }).encoded) }
        await chat.loadHistory()
        XCTAssertEqual(chat.history.count, 61)
        XCTAssertEqual(chat.history.first?["turn_id"], "turn-1")
        XCTAssertEqual(chat.history[10]["text"], "Updated")
        XCTAssertEqual(chat.history.last?["turn_id"], "turn-61")
        XCTAssertTrue(chat.hasMore)
    }
    func testReconnectReplacesChangedFirstTurnBeforeOverlap() async throws {
        let chat = model()
        chat.history = (1...6).map { turn($0) }
        var replacement = turn(3)
        replacement["turn_id"] = "replacement"
        let data = try JSONValue.array([replacement, turn(4), turn(5)]).encoded
        StubURLProtocol.handler = { _ in (200, data) }
        await chat.loadHistory()
        XCTAssertEqual(chat.history, [turn(1), turn(2), replacement, turn(4), turn(5)])
    }
    func testRefreshRemovesTurnsTruncatedByRetry() async throws {
        let chat = model()
        chat.history = (1...6).map { turn($0) }
        StubURLProtocol.handler = { _ in (200, try JSONValue.array([self.turn(3), self.turn(4, text: "Retried")]).encoded) }
        await chat.loadHistory()
        XCTAssertEqual(chat.history.map { $0["turn_id"].string }, ["turn-1", "turn-2", "turn-3", "turn-4"])
        XCTAssertEqual(chat.history.last?["text"], "Retried")
    }
    func testRefreshWithNoOverlapReplacesHistory() async throws {
        let chat = model()
        chat.history = [turn(1)]
        StubURLProtocol.handler = { _ in (200, try JSONValue.array([self.turn(100)]).encoded) }
        await chat.loadHistory()
        XCTAssertEqual(chat.history, [turn(100)])
        XCTAssertFalse(chat.loading)
        XCTAssertFalse(chat.hasMore)
    }
    func testEarlierFailureSurvivesRecentRetryOnlyWhileItsBoundaryMatches() async throws {
        let chat = model()
        var first = turn(3)
        first["id"] = .null
        chat.history = [first, turn(4)]
        chat.hasMore = true
        StubURLProtocol.handler = { request in
            XCTAssertTrue(request.url!.query!.contains("before_message_id=turn-3"))
            return (503, Data("{}".utf8))
        }
        await chat.loadHistory(older: true)
        XCTAssertEqual(chat.history, [first, turn(4)])
        XCTAssertNotNil(chat.earlierFailure)
        XCTAssertNil(chat.error)
        XCTAssertFalse(chat.loading)
        StubURLProtocol.handler = { _ in (503, Data("{}".utf8)) }
        await chat.loadHistory()
        XCTAssertNotNil(chat.historyFailure)
        XCTAssertNotNil(chat.earlierFailure)
        let tail = try JSONValue.array([turn(4), turn(5)]).encoded
        StubURLProtocol.handler = { _ in (200, tail) }
        await chat.retryHistory(older: false)
        XCTAssertNil(chat.historyFailure)
        XCTAssertNotNil(chat.earlierFailure)
        XCTAssertEqual(chat.history.first, first)
        let changedCursor = try JSONValue.array([turn(3), turn(4), turn(5)]).encoded
        StubURLProtocol.handler = { _ in (200, changedCursor) }
        await chat.loadHistory()
        XCTAssertNil(chat.earlierFailure)
        StubURLProtocol.handler = { _ in XCTFail("Must not replay a stale boundary"); return (500, Data()) }
        await chat.retryHistory(older: true)
    }
    private func withPausedRead(_ chat: ChatModel, older: Bool = false, perform: (Task<Void, Never>) -> Void) async throws {
        let started = expectation(description: "History GET started")
        let release = DispatchSemaphore(value: 0)
        let stale = try JSONValue.array([turn(1)]).encoded
        StubURLProtocol.handler = { _ in
            started.fulfill()
            guard release.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
            return (200, stale)
        }
        let read = Task { await chat.loadHistory(older: older) }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(chat.loading)
        XCTAssertEqual(chat.loadingEarlier, older)
        XCTAssertEqual(chat.loadingRecent, !older)
        perform(read)
        release.signal()
        await read.value
        XCTAssertFalse(chat.loading)
        XCTAssertFalse(chat.historyLoaded)
        XCTAssertNil(chat.historyFailure)
        XCTAssertNil(chat.earlierFailure)
    }
    func testLateReadsAfterBoundaryChangeCancellationOrStopCannotPublish() async throws {
        let chat = model()
        chat.history = [turn(3)]
        try await withPausedRead(chat, older: true) { _ in chat.history = [turn(4)] }
        XCTAssertEqual(chat.history, [turn(4)])
        try await withPausedRead(chat) { read in read.cancel() }
        XCTAssertEqual(chat.history, [turn(4)])
        try await withPausedRead(chat) { _ in chat.stop(); XCTAssertFalse(chat.loading) }
        XCTAssertEqual(chat.history, [turn(4)])
        StubURLProtocol.handler = { _ in XCTFail("A stopped model cannot load again"); return (500, Data()) }
        await chat.loadHistory()
        await chat.loadHistory(older: true)
    }
    func testOfflinePendingMessageQueueAndDeltasDoNotConfirmLocalSend() async {
        let chat = model()
        chat.draft = "   "
        let ignored = await chat.send()
        XCTAssertFalse(ignored)
        XCTAssertEqual(chat.localSendRevision, 0)
        chat.draft = "Compare these options"
        let sent = await chat.send()
        XCTAssertTrue(sent)
        XCTAssertEqual(chat.localSendRevision, 0)
        XCTAssertEqual(chat.pending.count, 1)

        StubURLProtocol.handler = { request in
            if request.httpMethod == "POST" { return (200, Data(#"{"item_id":"next","status":"accepted"}"#.utf8)) }
            if request.url!.path.hasSuffix("/queue") { return (200, Data(#"{"follow_up":[{"item_id":"next","status":"accepted"}]}"#.utf8)) }
            return (200, Data("[]".utf8))
        }
        chat.draft = "Compare Friday too"
        let queued = await chat.send()
        XCTAssertTrue(queued)
        XCTAssertEqual(chat.queue.items.map(\.itemID), ["next"])
        await chat.loadHistory()
        chat.runtime.run = ["status": "running", "turn_id": "reply", "user_turns": [], "steer_turns": []]
        await chat.handle(["type": "runtime_delta", "seq": 1, "delta": ["message_appends": [["id": 1, "content": "Madrid"]]]])
        XCTAssertEqual(chat.runtime.messages.first?["content"], "Madrid")
        XCTAssertEqual(chat.runtime.snapshotRevision, 0)
        XCTAssertEqual(chat.localSendRevision, 0)
    }
    func testLocalSendRequiresMatchingAcceptanceAndIgnoresReplays() async throws {
        let chat = model()
        chat.draft = "Compare these options"
        _ = await chat.send()
        let pending = try XCTUnwrap(chat.pending.first)
        let id = pending["turn_id"]
        await chat.handle(["type": "run_accepted", "session_id": "other", "invocation_id": id, "turn_id": id])
        await chat.handle(["type": "run_accepted", "invocation_id": "unrelated", "turn_id": id])
        XCTAssertEqual(chat.localSendRevision, 0)
        let accepted: JSONValue = ["type": "run_accepted", "session_id": "session", "invocation_id": id, "turn_id": id]
        await chat.handle(accepted)
        XCTAssertEqual(chat.localSendRevision, 1)
        await chat.handle(accepted)
        await chat.handle(["type": "runtime_snapshot", "snapshot": ["current_run_view": ["status": "running", "request_user_turn": pending]]])
        chat.queue.stop()
        XCTAssertTrue(chat.pending.isEmpty)
        XCTAssertEqual(chat.localSendRevision, 1)
    }
    func testRejectedInvocationCannotConfirmThisOrTheNextSend() async throws {
        let chat = model()
        chat.draft = "First"
        _ = await chat.send()
        let rejected = try XCTUnwrap(chat.pending.first)["turn_id"]
        await chat.handle(["type": "run_rejected", "invocation_id": rejected, "message": "Rejected"])
        XCTAssertTrue(chat.pending.isEmpty)
        chat.draft = "Second"
        _ = await chat.send()
        let next = try XCTUnwrap(chat.pending.first)["turn_id"]
        await chat.handle(["type": "run_accepted", "invocation_id": rejected, "turn_id": "wrong"])
        XCTAssertEqual(chat.localSendRevision, 0)
        await chat.handle(["type": "run_accepted", "invocation_id": next, "turn_id": "server-id"])
        XCTAssertEqual(chat.pending.first?["turn_id"], "server-id")
        XCTAssertEqual(chat.localSendRevision, 1)
    }
    func testRuntimeUserTurnCanConfirmBeforeTheReceipt() async throws {
        let chat = model()
        chat.draft = "Compare these options"
        _ = await chat.send()
        let user = try XCTUnwrap(chat.pending.first)
        let snapshot: JSONValue = ["type": "runtime_snapshot", "snapshot": ["current_run_view": ["status": "running", "user_turns": [user]]]]
        await chat.handle(snapshot)
        await chat.handle(snapshot)
        chat.queue.stop()
        XCTAssertTrue(chat.pending.isEmpty)
        XCTAssertEqual(chat.localSendRevision, 1)
        await chat.handle(["type": "run_accepted", "invocation_id": user["turn_id"], "turn_id": user["turn_id"]])
        XCTAssertEqual(chat.localSendRevision, 1)
    }
    func testRecentUserTurnConfirmsOnceEvenIfReceiptWasLost() async throws {
        let chat = model()
        chat.draft = "Compare these options"
        _ = await chat.send()
        let user = try XCTUnwrap(chat.pending.first)
        let id = user["turn_id"]
        let assistant: JSONValue = ["turn_id": id, "role": "assistant"]
        let unrelated = try JSONValue.array([assistant]).encoded
        StubURLProtocol.handler = { _ in (200, unrelated) }
        await chat.loadHistory()
        XCTAssertEqual(chat.localSendRevision, 0)
        XCTAssertEqual(chat.pending, [user])
        let settled = try JSONValue.array([user, assistant]).encoded
        StubURLProtocol.handler = { _ in (200, settled) }
        await chat.loadHistory()
        XCTAssertEqual(chat.localSendRevision, 1)
        XCTAssertTrue(chat.pending.isEmpty)
        await chat.loadHistory()
        await chat.handle(["type": "run_accepted", "invocation_id": id, "turn_id": id])
        XCTAssertEqual(chat.localSendRevision, 1)
    }
    func testEmptyRefreshClearsRemovedConversation() async throws {
        let chat = model()
        chat.history = [turn(1)]
        StubURLProtocol.handler = { _ in (200, try JSONValue.array([]).encoded) }
        await chat.loadHistory()
        XCTAssertTrue(chat.history.isEmpty)
        XCTAssertNil(chat.latestTurnID)
        XCTAssertFalse(chat.hasMore)
    }
}
