import Foundation
import Observation

extension JSONValue {
    var chatTurnID: String {
        let key = ["turn_id", "id", "timestamp"].first { !self[$0].isNull && !self[$0].scalar.isEmpty }
        return (key.map { self[$0].scalar } ?? "live") + "|" + self["role"].string
    }
}

enum ToolActivityStatus: Equatable {
    case pending, running, failed, succeeded, unconfirmed

    var symbol: String? {
        switch self {
        case .pending: return "clock"
        case .unconfirmed: return "wrench.and.screwdriver"
        case .running: return nil // Show a progress indicator.
        case .failed: return "exclamationmark.circle"
        case .succeeded: return "checkmark"
        }
    }

    static func group(_ messages: [JSONValue]) -> Self {
        let states = messages.map(resolve)
        if states.contains(.failed) { return .failed }
        if states.contains(.running) { return .running }
        if states.contains(.pending) { return .pending }
        return !states.isEmpty && states.allSatisfy { $0 == .succeeded } ? .succeeded : .unconfirmed
    }

    private static let failures: Set<String> = [
        "error", "failed", "failure", "rejected", "denied", "expired", "aborted", "killed",
        "cancelled", "canceled", "timeout", "timed_out"
    ]
    private static let success: Set<String> = ["ok", "success", "succeeded"]
    private static let terminal = success.union(["done", "complete", "completed", "submitted"])

    static func resolve(_ message: JSONValue) -> Self {
        let approval = message["approval"], input = message["user_input"]
        let output = message["output"]
        let results = [output, output["structuredContent"], output["structured_content"]]
        let fields = [message, message["background_task"]] + results
        func status(_ value: JSONValue) -> String {
            value["status"].string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        for field in fields + [approval, input] where !field.isNull {
            let error = field["error"]
            if failures.contains(status(field)) || field["isError"].bool || field["is_error"].bool
                || field["ok"] == false || field["success"] == false || field["exit_code"].number != 0
                || (!error.isNull && error != false && error != "") { return .failed }
        }

        // A permission or question pauses execution; resolving it isn't a tool result.
        if status(approval) == "pending" || status(input) == "pending" || status(message) == "waiting_decision" { return .pending }
        guard approval.isNull || status(approval) == "approved",
              input.isNull || status(input) == "submitted" else { return .unconfirmed }
        if fields.contains(where: { $0["running"].bool || status($0) == "running" }) { return .running }

        // Memoh also sends running:false for requests and unfinished history rows.
        // Require an affirmative result, never prose, a diff, or just a lack of errors.
        let name = message["name"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard message["type"] == "tool", !name.isEmpty, message["running"] == false else { return .unconfirmed }
        for field in fields where !field.isNull {
            guard field["status"].isNull || terminal.contains(status(field)),
                  !field["partial"].bool, !field["isPartial"].bool, !field["is_partial"].bool,
                  field["done"] != false, field["completed"] != false else { return .unconfirmed }
        }
        let command = ["exec", "shell", "terminal"].contains(name)
        let confirmed = results.contains {
            $0["ok"] == true || $0["success"] == true || success.contains(status($0))
                || (command && $0["exit_code"] == 0)
        }
        return confirmed ? .succeeded : .unconfirmed
    }
}

struct RuntimeState {
    private(set) var snapshotRevision = 0
    var epoch = ""
    var sequence: Double = 0
    var run: JSONValue = .null
    var needsSnapshot = false
    var messages: [JSONValue] { run["messages"].array }
    var active: Bool { Self.isActive(run["status"].string) }
    static func isActive(_ status: String) -> Bool { ["admitting", "running", "waiting_decision", "aborting", "finishing"].contains(status) }
    mutating func apply(_ event: JSONValue) {
        if event["type"] == "runtime_dropped" { needsSnapshot = true; return }
        if event["type"] == "runtime_snapshot" {
            snapshotRevision &+= 1
            needsSnapshot = false
            let snap = event["snapshot"]
            epoch = snap["epoch"].string.nonEmpty ?? event["epoch"].string
            sequence = snap["seq"].isNull ? event["seq"].number : snap["seq"].number
            run = snap["current_run_view"]; return
        }
        guard event["type"] == "runtime_delta" else { return }
        guard !needsSnapshot else { return }
        let next = event["seq"].number
        guard event["epoch"].string == epoch else { needsSnapshot = true; return }
        guard next > sequence else { return }
        guard next == sequence + 1 else { needsSnapshot = true; return }
        sequence = next
        let delta = event["delta"]
        if delta.object.keys.contains("current_run_view") { run = delta["current_run_view"] }
        // A partial update for a different run must not inherit the previous reply or controls.
        let update = delta["run"]
        let changedID = ["run_id", "turn_id"].contains { !update[$0].isNull && !run[$0].isNull && update[$0] != run[$0] }
        if changedID || (!active && !run["status"].isNull && Self.isActive(update["status"].string)) {
            run = .null
        }
        for (key, value) in update.object { run[key] = value }
        var messages = delta["reset_messages"].bool ? [] : run["messages"].array
        for append in delta["message_appends"].array {
            if let i = messages.firstIndex(where: { $0["id"] == append["id"] }) { messages[i]["content"] = .string(messages[i]["content"].string + append["content"].string) }
            else { messages.append(append) }
        }
        for append in delta["progress_appends"].array {
            if let i = messages.firstIndex(where: { $0["id"] == append["id"] }) {
                messages[i]["progress"] = .array(messages[i]["progress"].array + [append["progress"]])
                if !append["input"].isNull { messages[i]["input"] = append["input"] }
            }
        }
        // Full upserts are authoritative and must follow incremental appends.
        for var message in delta["message_upserts"].array {
            if let i = messages.firstIndex(where: { $0["id"] == message["id"] || !message["tool_call_id"].string.isEmpty && $0["tool_call_id"] == message["tool_call_id"] }) {
                message["id"] = messages[i]["id"]; messages[i] = message
            } else { messages.append(message) }
        }
        run["messages"] = .array(messages.sorted { $0["id"].number < $1["id"].number })
        for key in ["user", "steer"] {
            var turns = run[key + "_turns"].array
            let idKey = key == "user" ? "turn_id" : "item_id"
            for turn in delta[key + "_turn_upserts"].array {
                if let i = turns.firstIndex(where: { $0[idKey] == turn[idKey] }) { turns[i] = turn } else { turns.append(turn) }
            }
            let removals = delta[key + "_turn_removals"].array
            run[key + "_turns"] = .array(turns.filter { !removals.contains($0[idKey]) })
        }
    }
}

@MainActor @Observable final class ChatModel {
    let api: APIClient
    let botID: String
    let sessionID: String
    let queue: ChatQueue
    var history: [JSONValue] = []
    var runtime = RuntimeState()
    var pending: [JSONValue] = []
    var connection = "Connecting" {
        didSet {
            if connection != "Connected" {
                runtime.needsSnapshot = true
                approvalRunID = nil
                socketGeneration &+= 1
            }
        }
    }
    var error: String?
    private(set) var localSendRevision = 0
    private(set) var historyLoaded = false
    private(set) var historyFailure: String?
    var earlierFailure: String? { failedEarlier?.boundary == earlierBoundary ? failedEarlier?.message : nil }
    var loadingRecent: Bool { recentRead != nil }
    var loadingEarlier: Bool { earlierRead != nil }
    var loading: Bool { loadingRecent || loadingEarlier }
    var hasMore = false
    var models: [Record] = []
    var modelID = ""
    var effort = ""
    var workspaceTargetID = ""
    var draft = ""
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reliable: [String: JSONValue] = [:]
    private struct ApprovalResponse {
        let approval: JSONValue
        let frame: JSONValue
        var generation: Int
        var acknowledged = false
    }
    private var socketGeneration = 0
    private var approvalRunID: String?
    private var approvalResponses: [String: ApprovalResponse] = [:]
    private let approvalWriter: (@MainActor (JSONValue) async throws -> Void)?
    private var lifetime: UUID? = UUID()
    private var isStopped: Bool { lifetime == nil }
    private var recentRead: UUID?
    private var unreconciledTurns: [JSONValue] = []
    private var earlierRead: UUID?
    private struct HistoryBoundary: Equatable {
        let rowID: String
        let cursor: String
    }
    private var failedEarlier: (boundary: HistoryBoundary, message: String)?
    private var earlierBoundary: HistoryBoundary? {
        guard let first = history.first else { return nil }
        for key in ["id", "turn_id"] where !first[key].isNull && !first[key].scalar.isEmpty {
            return HistoryBoundary(rowID: first.chatTurnID, cursor: first[key].scalar)
        }
        return nil
    }
    private var canReadHistory: Bool { !isStopped && !api.signedOut && !Task.isCancelled }
    var active: Bool { runtime.active || !pending.isEmpty }
    /// A list subscription knows only that a run is active. A conversation
    /// needs a live, actionable request before it can ask *you* to respond.
    var activityLabel: String? {
        guard connection == "Connected", !runtime.needsSnapshot, runtime.active else { return nil }
        guard runtime.run["status"] == "waiting_decision" else { return "Working…".localized }
        let actionable = runtime.messages.contains { message in
            let approval = message["approval"]
            let input = message["user_input"]
            return (approval["status"] == "pending" && approval["can_approve"].bool && !approval["approval_id"].string.isEmpty)
                || (input["status"] == "pending" && input["can_respond"].bool
                    && !input["user_input_id"].string.isEmpty && !input["questions"].array.isEmpty)
        }
        return (actionable ? "Waiting for your response" : "Waiting for a response").localized
    }
    var prefix: String { "/bots/\(botID.pathComponent)" }
    var sessionPath: String { prefix + "/sessions/\(sessionID.pathComponent)" }
    init(api: APIClient, botID: String, sessionID: String, approvalWriter: (@MainActor (JSONValue) async throws -> Void)? = nil) {
        self.api = api; self.botID = botID; self.sessionID = sessionID
        self.approvalWriter = approvalWriter
        queue = ChatQueue(api: api, path: "/bots/\(botID.pathComponent)/sessions/\(sessionID.pathComponent)")
        draft = Keychain.read("draft|\(api.draftScope)|\(botID)|\(sessionID)") ?? queue.unconfirmedText ?? ""
    }
    func saveDraft() { if !api.signedOut { try? Keychain.save(draft.isEmpty ? nil : draft, account: "draft|\(api.draftScope)|\(botID)|\(sessionID)") } }
    func start() async {
        guard !Task.isCancelled, !api.signedOut else { return }
        let id = UUID()
        lifetime = id
        queue.start()
        if historyLoaded || historyFailure == nil { await loadHistory() }
        guard lifetime == id, canReadHistory else { return }
        await loadModels()
        guard lifetime == id, canReadHistory else { return }
        connect()
    }
    func loadModels() async {
        do {
            models = try await api.call("/models").items.map(Record.init).filter { $0.value["type"] == "chat" && $0.value["enable"] != false && $0.value["config"]["catalog_available"] != false }
            if !modelID.isEmpty && !models.contains(where: { $0.id == modelID }) { modelID = ""; effort = "" }
        } catch { /* Keep the bot default usable without model-list permission. */ }
    }
    func stop() {
        saveDraft(); queue.stop()
        recentRead = nil; earlierRead = nil
        connection = "Connecting"
        lifetime = nil; receiveTask?.cancel(); pingTask?.cancel(); socket?.cancel(with: .goingAway, reason: nil); socket = nil
    }
    func connect() {
        connection = "Connecting"
        receiveTask?.cancel(); pingTask?.cancel(); socket?.cancel(with: .goingAway, reason: nil); socket = nil
        receiveTask = Task { [weak self] in
            guard let self else { return }
            var backoff: UInt64 = 1
            while !Task.isCancelled && !self.isStopped {
                do {
                    self.connection = backoff == 1 ? "Connecting" : "Reconnecting"
                    if backoff > 1 { _ = try await self.api.call("/users/me") }
                    let ws = try await self.api.socket(self.prefix + "/web/ws")
                    guard !Task.isCancelled, !self.isStopped else { ws.cancel(with: .goingAway, reason: nil); return }
                    self.socket = ws
                    try await self.write(["type": "runtime_subscribe", "session_id": .string(self.sessionID)])
                    for item in self.reliable.values {
                        guard !Task.isCancelled, self.socket === ws else { return }
                        try await self.write(item)
                    }
                    guard !Task.isCancelled, self.socket === ws else { return }
                    self.connection = "Connected"; backoff = 1
                    self.pingTask?.cancel()
                    self.pingTask = Task { [weak ws] in
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .seconds(20)); try Task.checkCancellation() } catch { return }
                            ws?.sendPing { [weak ws] error in if error != nil { ws?.cancel(with: .goingAway, reason: nil) } }
                        }
                    }
                    while !Task.isCancelled {
                        let frame = try await ws.receive()
                        guard !Task.isCancelled, self.socket === ws else { return }
                        let data: Data
                        switch frame { case .data(let d): data = d; case .string(let s): data = Data(s.utf8); @unknown default: continue }
                        let event = try JSONDecoder().decode(JSONValue.self, from: data)
                        await self.handle(event)
                    }
                } catch {
                    if Task.isCancelled || self.isStopped { return }
                    self.pingTask?.cancel(); self.socket?.cancel(with: .goingAway, reason: nil); self.socket = nil
                    self.connection = "Reconnecting"
                    do { try await Task.sleep(nanoseconds: backoff * 1_000_000_000) } catch { return }
                    backoff = min(backoff * 2, 30)
                }
            }
        }
    }
    private func write(_ value: JSONValue) async throws {
        guard let socket else { throw ClientError.message("The chat connection is not ready.".localized) }
        try await socket.send(.string(String(data: try value.encoded, encoding: .utf8)!))
    }
    func reliableSend(_ value: JSONValue) async throws {
        reliable[value.text("invocation_id", "control_id")] = value
        try await write(value)
    }
    func loadHistory(older: Bool = false) async {
        if older {
            guard let boundary = earlierBoundary else { return }
            await readHistory(before: boundary)
        } else {
            await readHistory(before: nil)
        }
    }
    func retryHistory(older: Bool) async {
        if older {
            guard let failedEarlier else { return }
            await readHistory(before: failedEarlier.boundary)
        } else {
            guard historyFailure != nil, !loadingRecent else { return }
            await readHistory(before: nil)
        }
    }
    private static let historyLimit = 50
    private func isCurrentRead(_ id: UUID, before boundary: HistoryBoundary?) -> Bool {
        guard canReadHistory else { return false }
        if let boundary { return earlierRead == id && boundary == earlierBoundary }
        return recentRead == id
    }
    private func readHistory(before boundary: HistoryBoundary?) async {
        guard canReadHistory else { return }
        let id = UUID()
        var query = ["session_id": sessionID, "limit": String(Self.historyLimit)]
        if let boundary {
            guard !loadingEarlier, boundary == earlierBoundary else { return }
            earlierRead = id
            query["before_message_id"] = boundary.cursor
        } else {
            recentRead = id
        }
        defer {
            if recentRead == id { recentRead = nil }
            if earlierRead == id { earlierRead = nil }
        }
        do {
            let response = try await api.call(prefix + "/messages", query: query)
            guard isCurrentRead(id, before: boundary) else { return }
            // An error body or a missing list isn't a successful empty conversation.
            guard case .array(let items) = response["items"].isNull ? response : response["items"] else {
                throw ClientError.invalidResponse
            }
            mergeHistory(items, older: boundary != nil)
            historyLoaded = true
        } catch {
            guard isCurrentRead(id, before: boundary), !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { return }
            if let boundary { failedEarlier = (boundary, error.localizedDescription) }
            else { historyFailure = error.localizedDescription }
        }
    }
    private func mergeHistory(_ items: [JSONValue], older: Bool) {
        // One row per turn and role. An earlier page cannot overwrite an already visible edit.
        var seen = older ? Set(history.map(\.chatTurnID)) : Set<String>()
        let page = items.sorted {
            if !$0["turn_position"].isNull && !$1["turn_position"].isNull { return $0["turn_position"].number < $1["turn_position"].number }
            return $0["timestamp"].string < $1["timestamp"].string
        }.filter { seen.insert($0.chatTurnID).inserted }
        let previousBoundary = earlierBoundary
        if older {
            history = page + history
            hasMore = items.count >= Self.historyLimit && earlierBoundary != nil && earlierBoundary?.cursor != previousBoundary?.cursor
            failedEarlier = nil
        } else {
            // Keep previously loaded pages before the overlap. Replace the entire tail
            // so edits, truncation and an authoritative empty response take effect.
            var prefix = history.prefix(0)
            if let first = page.first, let overlap = history.firstIndex(where: { seen.contains($0.chatTurnID) }) {
                if history[overlap].chatTurnID == first.chatTurnID {
                    prefix = history.prefix(overlap)
                } else if !first["turn_position"].isNull {
                    // The first turn itself was replaced. Only keep rows known to precede it.
                    prefix = history.prefix(overlap).prefix { !$0["turn_position"].isNull && $0["turn_position"].number < first["turn_position"].number }
                }
            }
            history = Array(prefix) + page
            if prefix.isEmpty { hasMore = items.count >= Self.historyLimit && earlierBoundary != nil }
            if earlierBoundary != previousBoundary {
                earlierRead = nil
                failedEarlier = nil
            }
            historyFailure = nil
            unreconciledTurns.removeAll()
            reconcilePending(with: page.filter { $0["role"] == "user" })
        }
    }
    var latestTurnID: String? {
        visibleTurns.last?.chatTurnID
    }
    func send(attachments: [JSONValue] = []) async -> Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return false }
        if active || queue.retryKind(for: text) != nil {
            return await enqueue(kind: queue.retryKind(for: text) ?? .followUp, attachments: attachments)
        }
        let invocation = UUID().uuidString.lowercased()
        let turn: JSONValue = ["turn_id": .string(invocation), "role": "user", "text": .string(text), "attachments": .array(attachments)]
        var request: JSONValue = ["type": "message", "invocation_id": .string(invocation), "session_id": .string(sessionID), "text": .string(text), "attachments": .array(attachments)]
        if !workspaceTargetID.isEmpty { request["workspace_target_id"] = .string(workspaceTargetID) }
        if !modelID.isEmpty { request["model_id"] = .string(modelID) }
        if !effort.isEmpty { request["reasoning_effort"] = .string(effort) }
        pending.append(turn); draft = ""
        if socket == nil {
            reliable[invocation] = request
            return true
        }
        do { try await reliableSend(request); return true }
        catch { self.error = "Connection interrupted. Your message is queued for reconnection."; return true }
    }
    func enqueue(kind: ChatQueueKind, attachments: [JSONValue] = []) async -> Bool {
        let sentDraft = draft
        guard await queue.enqueue(text: sentDraft, kind: kind, attachments: attachments) else { return false }
        if draft == sentDraft { draft = ""; saveDraft() }
        return true
    }
    // Consume the outstanding local message exactly once, even when the server
    // reuses its invocation ID as the accepted turn ID and replays the receipt.
    private func confirmMessage(_ invocation: String, turnID: JSONValue = .null) {
        guard reliable.removeValue(forKey: invocation)?["type"] == "message",
              let index = pending.firstIndex(where: { $0["turn_id"].string == invocation }) else { return }
        if !turnID.isNull { pending[index]["turn_id"] = turnID }
        localSendRevision &+= 1
    }
    private func reconcilePending(with users: [JSONValue]) {
        guard !pending.isEmpty else { return }
        let accepted = Set(users.compactMap { $0["turn_id"].string.nonEmpty })
        for turn in pending where accepted.contains(turn["turn_id"].string) {
            confirmMessage(turn["turn_id"].string)
        }
        pending.removeAll { accepted.contains($0["turn_id"].string) }
    }
    func handle(_ event: JSONValue) async {
        guard !isStopped, !api.signedOut, !Task.isCancelled else { return }
        let type = event["type"].string
        if !event["session_id"].string.isEmpty && event["session_id"].string != sessionID { return }
        if ["run_rejected", "error", "command_result", "command_error"].contains(type) {
            reliable.removeValue(forKey: event["invocation_id"].string)
        }
        if type == "run_accepted" {
            confirmMessage(event["invocation_id"].string, turnID: event["turn_id"])
            try? await write(["type": "runtime_subscribe", "session_id": .string(sessionID)])
        } else if ["error", "run_rejected", "command_error"].contains(type) {
            let controlID = event.text("control_id", "invocation_id")
            if let key = approvalResponses.first(where: { $0.value.frame["control_id"].string == controlID })?.key {
                approvalResponses[key] = nil
            }
            error = event["message"].string.nonEmpty ?? event["error"]["message"].string
            pending.removeAll { $0["turn_id"] == event["invocation_id"] }
        } else if type == "control_ack" {
            let controlID = event["control_id"].string
            if let key = approvalResponses.first(where: { $0.value.frame["control_id"].string == controlID })?.key {
                guard event["run_id"].isNull || event["run_id"] == approvalResponses[key]?.frame["run_id"] else { return }
                if event["applied"].bool { approvalResponses[key]?.acknowledged = true }
                else { approvalResponses[key] = nil }
            } else if reliable.removeValue(forKey: controlID) == nil { return }
            if !event["applied"].bool { error = event["code"].string.nonEmpty ?? "The control could not be applied." }
        } else if type.hasPrefix("runtime_") {
            let wasActive = runtime.active
            let previousSteers = runtime.run["steer_turns"]
            let previousUsers = runtime.run["user_turns"]
            let previousRun = runtime.run["run_id"]
            runtime.apply(event)
            if runtime.needsSnapshot { approvalRunID = nil; try? await write(["type": "runtime_subscribe", "session_id": .string(sessionID)]); return }
            if type == "runtime_snapshot" || event["delta"].object.keys.contains("current_run_view") {
                approvalRunID = connection == "Connected" ? runtime.run["run_id"].string.nonEmpty : nil
            }
            reconcileApprovals()
            if type == "runtime_snapshot" || wasActive != runtime.active || previousRun != runtime.run["run_id"] || previousSteers != runtime.run["steer_turns"] || previousUsers != runtime.run["user_turns"] { queue.scheduleRefresh() }
            reconcilePending(with: runtime.run["user_turns"].array + [runtime.run["request_user_turn"]])
            if type == "runtime_snapshot" {
                let generation = socketGeneration
                for response in approvalResponses.values where !response.acknowledged && response.generation != generation {
                    guard !Task.isCancelled, generation == socketGeneration else { return }
                    await writeApproval(response)
                }
            }
            // A run ending is a new read, not an idle subscription consuming the reader's retry.
            if wasActive && !runtime.active {
                if previousRun == runtime.run["run_id"] { retainTerminalReply() }
                await loadHistory()
            } else if type == "runtime_snapshot", !runtime.active, historyFailure == nil {
                await loadHistory()
            }
        }
    }
    private func currentApproval(_ approval: JSONValue) -> Bool {
        guard !isStopped, !api.signedOut, connection == "Connected", socket?.state == .running || approvalWriter != nil,
              !runtime.needsSnapshot, runtime.snapshotRevision != 0, runtime.active,
              runtime.run["status"] != "aborting", runtime.run["status"] != "finishing",
              let runID = approvalRunID, runtime.run["run_id"].string == runID,
              approval["run_id"].isNull || approval["run_id"].string == runID,
              approval["status"] == "pending", approval["can_approve"].bool,
              let id = approval["approval_id"].string.nonEmpty else { return false }
        if !approval["options"].isNull {
            guard case .array(let choices) = approval["options"] else { return false }
            let ids = Set(choices.compactMap { $0["id"].string.nonEmpty })
            guard ids.count == choices.count else { return false }
        }
        let matches = runtime.messages.filter { $0["approval"]["approval_id"].string == id }
        return matches.count == 1 && matches[0]["approval"] == approval
    }
    func canRespond(to approval: JSONValue) -> Bool {
        currentApproval(approval) && approvalResponses[approval["approval_id"].string] == nil
    }
    func respond(to approval: JSONValue, decision: String, option: String = "") async {
        guard !Task.isCancelled, canRespond(to: approval), ["approve", "reject"].contains(decision) else { return }
        let options = approval["options"].array
        if options.isEmpty {
            guard option.isEmpty else { return }
        } else {
            let choices = options.filter { $0["id"].string == option }
            guard !option.isEmpty, choices.count == 1,
                  choices[0]["kind"].string.hasPrefix("reject") == (decision == "reject") else { return }
        }
        let frame: JSONValue = ["type": "tool_approval_response", "session_id": .string(sessionID),
                                "run_id": runtime.run["run_id"], "control_id": .string(UUID().uuidString.lowercased()),
                                "decision_id": approval["approval_id"], "decision": .string(decision), "option_id": .string(option)]
        let response = ApprovalResponse(approval: approval, frame: frame, generation: socketGeneration)
        approvalResponses[approval["approval_id"].string] = response
        await writeApproval(response)
    }
    // Decisions are not in the generic reconnect outbox. Only replay the same
    // control ID after a new snapshot confirms this exact pending permission.
    private func writeApproval(_ response: ApprovalResponse) async {
        let id = response.frame["decision_id"].string
        guard currentApproval(response.approval), response.frame["run_id"] == runtime.run["run_id"],
              approvalResponses[id]?.frame == response.frame, approvalResponses[id]?.acknowledged == false else { return }
        let generation = socketGeneration
        approvalResponses[id]?.generation = generation
        do {
            if let approvalWriter { try await approvalWriter(response.frame) }
            else { try await write(response.frame) }
        } catch {
            guard generation == socketGeneration, approvalResponses[id]?.frame == response.frame,
                  approvalResponses[id]?.acknowledged == false else { return }
            approvalResponses[id] = nil
            if !Task.isCancelled, currentApproval(response.approval) { self.error = error.localizedDescription }
        }
    }
    private func reconcileApprovals() {
        guard !approvalResponses.isEmpty else { return }
        approvalResponses = approvalResponses.filter { id, response in
            runtime.active && response.frame["run_id"] == runtime.run["run_id"] && runtime.messages.contains {
                $0["approval"]["approval_id"].string == id && $0["approval"]["status"] == "pending"
            }
        }
    }
    func control(_ type: String, extra: [String: JSONValue] = [:]) async {
        guard type != "tool_approval_response" else { return }
        var value: JSONValue = ["type": .string(type), "session_id": .string(sessionID), "run_id": runtime.run["run_id"], "control_id": .string(UUID().uuidString.lowercased())]
        for (k, v) in extra { value[k] = v }
        do { try await reliableSend(value) } catch { self.error = error.localizedDescription }
    }
    func mutateTurn(_ turn: JSONValue, type: String, text: String? = nil) async {
        var value: JSONValue = ["type": .string(type), "invocation_id": .string(UUID().uuidString.lowercased()), "session_id": .string(sessionID), "turn_id": turn["turn_id"]]
        if let text { value["text"] = .string(text) }
        if !modelID.isEmpty { value["model_id"] = .string(modelID) }
        do { try await reliableSend(value) } catch { self.error = error.localizedDescription }
    }
    private var runtimeUsers: [JSONValue] {
        let users = runtime.run["user_turns"].array
        return users.isEmpty ? [runtime.run["request_user_turn"]].filter { !$0.isNull } : users
    }
    // Display only: never seed history, pagination, or send acknowledgments with live data.
    private func retainTerminalReply() {
        let id = runtime.run["turn_id"], status = runtime.run["status"]
        guard !id.string.isEmpty, status == "completed" || status == "failed" else { return }
        let messages = runtime.messages.filter {
            guard $0["approval"]["status"] != "pending", $0["user_input"]["status"] != "pending",
                  $0["status"] != "waiting_decision", !$0["running"].bool else { return false }
            return status == "completed" || $0["type"] == "error"
        }
        unreconciledTurns.removeAll { $0["turn_id"] == id }
        if let user = runtimeUsers.first(where: { $0["role"] == "user" && $0["turn_id"] == id }) {
            unreconciledTurns.append(user)
        }
        if !messages.isEmpty {
            unreconciledTurns.append(["turn_id": id, "role": "assistant", "messages": .array(messages)])
        }
    }
    var visibleTurns: [JSONValue] {
        var turns = history
        var overlay = unreconciledTurns
        if runtime.active { overlay += runtimeUsers }
        overlay += pending
        if runtime.active, !runtime.messages.isEmpty {
            overlay.append(["turn_id": runtime.run["turn_id"], "role": "assistant", "messages": .array(runtime.messages)])
        }
        for turn in overlay {
            if let i = turns.firstIndex(where: { $0["turn_id"] == turn["turn_id"] && $0["role"] == turn["role"] }) {
                if turn["role"] == "assistant" { turns[i] = turn }
            } else { turns.append(turn) }
        }
        return turns
    }
}


/// Wire answers differ for text questions and custom answers to a choice question.
struct UserInputDraft {
    var optionIDs: Set<String> = []
    var customSelected = false
    var text = ""

    static func questionID(_ question: JSONValue) -> String { question.text("id", "question_id") }
    mutating func select(_ optionID: String, question: JSONValue) {
        if question["kind"] == "multi_select" {
            if optionIDs.contains(optionID) { optionIDs.remove(optionID) }
            else {
                optionIDs.insert(optionID)
                if question["custom_exclusive"].bool { customSelected = false }
            }
        } else {
            optionIDs = optionIDs == [optionID] && question["required"] == false ? [] : [optionID]
            customSelected = false
        }
    }
    mutating func selectCustom(question: JSONValue) {
        guard question["allow_custom"].bool else { return }
        customSelected.toggle()
        if customSelected && (question["kind"] != "multi_select" || question["custom_exclusive"].bool) { optionIDs = [] }
    }
    func answer(for question: JSONValue) -> JSONValue? {
        let id = Self.questionID(question)
        guard !id.isEmpty else { return nil }
        let required = question["required"] != false
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if question["kind"] == "text" {
            if !text.isEmpty { return ["question_id": .string(id), "text": .string(text)] }
            return required ? nil : ["question_id": .string(id), "skipped": true]
        }
        let validIDs = Set(question["options"].array.map { $0["id"].string })
        let selected = optionIDs.intersection(validIDs).sorted()
        let custom = customSelected && question["allow_custom"].bool ? text : ""
        if customSelected && question["allow_custom"].bool && custom.isEmpty { return nil }
        if selected.isEmpty && custom.isEmpty { return required ? nil : ["question_id": .string(id), "skipped": true] }
        if question["kind"] != "multi_select" && selected.count + (custom.isEmpty ? 0 : 1) != 1 { return nil }
        if question["custom_exclusive"].bool && !selected.isEmpty && !custom.isEmpty { return nil }
        var answer: JSONValue = ["question_id": .string(id)]
        if !selected.isEmpty { answer["option_ids"] = .array(selected.map(JSONValue.string)) }
        if !custom.isEmpty { answer["custom_text"] = .string(custom) }
        return answer
    }
    static func answers(for questions: [JSONValue], drafts: [String: Self]) -> [JSONValue]? {
        guard !questions.isEmpty else { return nil }
        var answers: [JSONValue] = []
        for question in questions {
            guard let answer = drafts[questionID(question), default: Self()].answer(for: question) else { return nil }
            answers.append(answer)
        }
        return answers
    }
}

/// The list only needs run status, never a second copy of each transcript.
struct ConversationRunState {
    private var epoch = ""
    private var sequence: Double = 0
    private var hasSnapshot = false
    private var needsSnapshot = false
    private var status = ""
    var active: Bool { RuntimeState.isActive(status) }
    // A decision keeps a run active, but the agent is no longer working.
    var working: Bool { active && status != "waiting_decision" && !needsSnapshot }

    /// Returns true once when a lost frame requires a fresh subscription snapshot.
    mutating func apply(_ event: JSONValue) -> Bool {
        let type = event["type"].string
        if type == "runtime_snapshot" {
            let snapshot = event["snapshot"]
            epoch = snapshot["epoch"].string.nonEmpty ?? event["epoch"].string
            sequence = snapshot["seq"].isNull ? event["seq"].number : snapshot["seq"].number
            status = snapshot["current_run_view"]["status"].string
            hasSnapshot = true; needsSnapshot = false
            return false
        }
        guard !needsSnapshot else { return false }
        if type == "runtime_dropped" { needsSnapshot = true; return true }
        guard type == "runtime_delta" else { return false }
        guard hasSnapshot, event["epoch"].string == epoch else { needsSnapshot = true; return true }
        let next = event["seq"].number
        guard next > sequence else { return false }
        guard next == sequence + 1 else { needsSnapshot = true; return true }
        sequence = next
        let delta = event["delta"]
        if delta.object.keys.contains("current_run_view") {
            status = delta["current_run_view"]["status"].string
        }
        if delta["run"].object.keys.contains("status") {
            status = delta["run"]["status"].string
        }
        return false
    }
}

@MainActor @Observable final class ConversationActivity {
    private(set) var running: Set<String> = []
    @ObservationIgnored private var generation = UUID()

    /// One read-only socket for the listed sessions. Cancelling it never aborts a run.
    func watch(api: APIClient?, botID: String, sessionIDs: [String]) async {
        let generation = UUID()
        self.generation = generation
        running = []
        guard let api, !botID.isEmpty, !sessionIDs.isEmpty else { return }
        let ids = Set(sessionIDs)
        var backoff = 1
        while !Task.isCancelled, self.generation == generation, !api.signedOut {
            do {
                let socket = try await api.socket("/bots/\(botID.pathComponent)/web/ws")
                defer { socket.cancel(with: .goingAway, reason: nil) }
                try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    for id in ids { try await subscribe(id, on: socket) }
                    let heartbeat = Task {
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .seconds(20)); try Task.checkCancellation() }
                            catch { return }
                            socket.sendPing { error in if error != nil { socket.cancel(with: .goingAway, reason: nil) } }
                        }
                    }
                    defer { heartbeat.cancel() }
                    var states: [String: ConversationRunState] = [:]
                    while !Task.isCancelled {
                        let frame = try await socket.receive()
                        let data: Data
                        switch frame {
                        case .data(let value): data = value
                        case .string(let value): data = Data(value.utf8)
                        @unknown default: continue
                        }
                        guard self.generation == generation else { return }
                        let event = try JSONDecoder().decode(JSONValue.self, from: data)
                        let id = event["session_id"].string
                        guard ids.contains(id) else { continue }
                        var state = states[id] ?? ConversationRunState()
                        let refresh = state.apply(event)
                        states[id] = state
                        if state.working != running.contains(id) {
                            if state.working { running.insert(id) } else { running.remove(id) }
                        }
                        if event["type"] == "runtime_snapshot" { backoff = 1 }
                        if refresh { try await subscribe(id, on: socket) }
                    }
                } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
            } catch {
                guard !Task.isCancelled, self.generation == generation, !api.signedOut else { break }
                // Don't leave a stale spinner behind while the connection is offline.
                running = []
                do { try await Task.sleep(for: .seconds(backoff)) } catch { break }
                backoff = min(backoff * 2, 30)
            }
        }
        if self.generation == generation { running = [] }
    }

    private func subscribe(_ id: String, on socket: URLSessionWebSocketTask) async throws {
        let message: JSONValue = ["type": "runtime_subscribe", "session_id": .string(id)]
        try await socket.send(.string(String(decoding: try message.encoded, as: UTF8.self)))
    }
}
