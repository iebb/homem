import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MacChat: View {
    let destination: ChatDestination
    @State private var model: ChatModel
    @State private var attachments: [JSONValue] = []
    @State private var importing = false
    @State private var locations: [RunLocation] = []
    @State private var voice = VoiceRecorder()
    @FocusState private var composing: Bool
    @State private var narrow = false
    @State private var reading = TranscriptPosition()
    @State private var compactTranscript = false
    init(api: APIClient, destination: ChatDestination) {
        self.destination = destination
        _model = State(initialValue: ChatModel(api: api, botID: destination.botID, sessionID: destination.sessionID))
    }
    private var chatGutter: CGFloat { narrow ? 16 : 24 }

    var body: some View {
        VStack(spacing: 0) {
            MacChatActivityHeader(model: model, agentName: destination.botName)
                .padding(.horizontal, chatGutter).frame(maxWidth: 820)
            TranscriptReader(model: model, spacing: 20, gutter: chatGutter, maxWidth: 820,
                             position: $reading, compact: compactTranscript) { turn in
                MacTurn(turn: turn, model: model, name: destination.botName)
                    .contextMenu {
                        Button("Copy".localized) {
                            let text = turn["role"] == "user"
                                ? turn["text"].string : turn["messages"].array.map { $0["content"].string }.joined(separator: "\n")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }
                        if !model.active {
                            Button("Retry from here".localized) { Task { await model.mutateTurn(turn, type: "retry_message") } }
                        }
                    }
            }
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.width < 420 } action: { narrow = $0 }
        .onGeometryChange(for: Bool.self) {
            $0.size.height < 460 || ($0.size.width < 380 && $0.size.height < 600)
        } action: { compactTranscript = $0 }
        .task {
            await model.start()
            locations = ((try? await model.api.call(model.prefix + "/workspace-targets"))?.items ?? []).map(RunLocation.init).filter(\.available)
        }
        .onDisappear { model.stop(); voice.cancel() }
        .onChange(of: model.draft) { _, _ in model.saveDraft() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            do { for url in try result.get() { attach(url) } } catch { model.error = error.localizedDescription }
        }
    }

    private var composer: some View {
        @Bindable var chat = model
        return VStack(spacing: 4) {
            if !model.queue.items.isEmpty { queuedMessages }
            if let error = model.queue.error { Text(error).font(.callout).foregroundStyle(.red) }
            if let error = voice.error { Text(error).font(.callout).foregroundStyle(.red) }
            if !attachments.isEmpty { attachmentStrip }
            // Keep the same editor across resizes. In short panes the side controls
            // share its height instead of consuming another line of the transcript.
            HStack(spacing: 4) {
                VStack(spacing: 4) { fileControls }
                TextEditor(text: $chat.draft).font(.system(size: 14)).scrollContentBackground(.hidden)
                    .frame(height: 70)
                    .focused($composing).accessibilityLabel("Message".localized).accessibilityIdentifier("nativeChatComposer")
                    .overlay(alignment: .topLeading) {
                        if model.draft.isEmpty {
                            Text(AppLocalization.format("Message %@…", destination.botName))
                                .font(.system(size: 14)).foregroundStyle(.secondary)
                                .padding(.top, 5).padding(.leading, 5).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                VStack(spacing: 6) { sendControls }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor)))
            HStack(spacing: narrow ? 4 : 8) {
                if !locations.isEmpty {
                    Picker("Run on".localized, selection: $chat.workspaceTargetID) {
                        Text("Agent default".localized).tag("")
                        ForEach(locations) { Text(verbatim: $0.name).tag($0.id) }
                    }
                    .labelsHidden().controlSize(.small).frame(maxWidth: 200)
                    .help("Run on".localized)
                } else {
                    Label("Memoh workspace".localized, systemImage: "shippingbox").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                modelControls
                if compactTranscript && reading.showsJump {
                    TranscriptJumpButton(position: $reading, compact: true)
                }
            }.frame(minHeight: 28)
        }
        .padding(.horizontal, chatGutter).padding(.vertical, 6)
        .frame(maxWidth: 820).frame(maxWidth: .infinity)
    }

    @ViewBuilder private var fileControls: some View {
        let recordingAction = (voice.recording ? "Attach" : "Record voice message").localized
        Button { importing = true } label: {
            Image(systemName: "paperclip").frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(attachments.count >= 5)
        .help("Attach a file".localized).accessibilityLabel("Attach a file".localized)
        Button {
            if voice.recording {
                if let url = voice.finish() { attach(url); try? FileManager.default.removeItem(at: url) }
            } else { Task { await voice.start() } }
        } label: {
            Image(systemName: voice.recording ? "stop.circle.fill" : "mic")
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(recordingAction).accessibilityLabel(recordingAction)
    }

    @ViewBuilder private var modelControls: some View {
        @Bindable var chat = model
        let selectedModel = model.models.first { $0.id == model.modelID }?.title ?? "Agent default".localized
        let effort = (model.effort.nonEmpty?.capitalized ?? "Default").localized
        let picker = Picker("Model".localized, selection: $chat.modelID) {
            Text("Agent default".localized).tag("")
            ForEach(model.models) { Text(verbatim: $0.title).tag($0.id) }
        }
        if narrow {
            Menu { picker.pickerStyle(.inline) } label: { Image(systemName: "sparkle") }
                .menuStyle(.borderlessButton).frame(width: 30, height: 28)
                .accessibilityLabel("Model".localized).accessibilityValue(selectedModel).help(selectedModel)
        } else {
            picker.labelsHidden().frame(maxWidth: 180).controlSize(.small).help(selectedModel)
        }
        Menu {
            Picker("Reasoning".localized, selection: $chat.effort) {
                Text("Default".localized).tag("")
                ForEach(["low", "medium", "high"], id: \.self) { Text($0.capitalized.localized).tag($0) }
            }
        } label: { Image(systemName: "brain") }
        .menuStyle(.borderlessButton).frame(width: 30, height: 28)
        .accessibilityLabel("Reasoning effort".localized).accessibilityValue(effort)
        .help("Reasoning effort".localized + ": " + effort)
    }

    @ViewBuilder private var sendControls: some View {
        let queue = model.active || model.queue.retryKind(for: model.draft) != nil
        let action = (queue ? "Queue message" : "Send message").localized
        if model.active {
            Button { Task { await model.control("abort") } } label: { Image(systemName: "stop.circle") }
                .help("Stop response".localized).accessibilityLabel("Stop response".localized)
        }
        Button(action: send) { Image(systemName: queue ? "text.badge.plus" : "arrow.up") }
            .buttonStyle(.borderedProminent).accessibilityLabel(action).help(action + " (⌘ Return)")
            .keyboardShortcut(composing ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .disabled(model.queue.submitting || (model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty))
    }

    @ViewBuilder private var queuedMessages: some View {
        if compactTranscript || model.queue.items.count > 2 {
            Menu {
                ForEach(model.queue.items) { item in
                    Button(AppLocalization.format("Remove %@", item.text)) { Task { await model.queue.remove(item) } }
                        .disabled(!item.editable || !model.queue.busy.isEmpty || model.queue.submitting)
                }
            } label: {
                HStack {
                    Text("Queued messages".localized)
                    Text(model.queue.items.count, format: .number).monospacedDigit()
                }
            }.menuStyle(.borderlessButton).help("Queued message actions".localized)
        } else {
            ForEach(model.queue.items) { item in
                HStack {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward").accessibilityHidden(true)
                    Text(verbatim: item.text).lineLimit(2)
                    Spacer(minLength: 0)
                    if item.editable {
                        Button("Remove from queue".localized) { Task { await model.queue.remove(item) } }
                            .controlSize(.small).disabled(!model.queue.busy.isEmpty || model.queue.submitting)
                    }
                }.font(.callout)
            }
        }
    }

    private var attachmentStrip: some View {
        HStack {
            ForEach(Array(attachments.enumerated()), id: \.offset) { index, file in
                let name = file["name"].string
                let remove = AppLocalization.format("Remove %@", name)
                HStack(spacing: 2) {
                    Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
                    Button { attachments.remove(at: index) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).help(remove).accessibilityLabel(remove)
                }.font(.callout)
            }
            Spacer(minLength: 0)
        }
    }

    private func attach(_ url: URL) { do { attachments.append(try ChatAttachment.read(url, existingCount: attachments.count)) } catch { model.error = error.localizedDescription } }
    private func send() {
        let files = attachments
        Task { if await model.send(attachments: files) { if attachments == files { attachments = [] }; model.saveDraft() } }
    }
}

private struct MacChatActivityHeader: View {
    let model: ChatModel
    let agentName: String

    var body: some View {
        let name = Text(verbatim: agentName).foregroundStyle(.secondary)
        let status = HStack(spacing: 6) {
            if let activity = model.activityLabel {
                Circle().fill(Color.accentColor).frame(width: 5, height: 5).accessibilityHidden(true)
                Text(verbatim: activity).fontWeight(.medium)
            } else if model.connection != "Connected" {
                Image(systemName: "network").accessibilityHidden(true)
                Text(model.connection.localized)
            }
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { name; status }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) { name.lineLimit(2); status }
        }
        .font(.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
        .help(model.connection.localized)
    }
}

struct MacTurn: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let turn: JSONValue
    let model: ChatModel
    let name: String
    private var user: Bool { turn["role"] == "user" }

    private var userAvatar: some View {
        MacAvatar(name: store.accountName, size: 30)
            .accessibilityElement(children: .ignore).accessibilityLabel("You".localized)
    }

    private func userText(_ text: String) -> some View {
        MacMarkdown(text: text)
            .padding(.horizontal, 15).padding(.vertical, 12)
            .background(Color.accentColor.opacity(scheme == .dark ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 18))
    }

    private func userMessage(_ text: String) -> some View {
        ViewThatFits(in: .horizontal) {
            if !text.isEmpty, text.utf8.count <= 180, !text.contains(where: \.isNewline) {
                HStack(alignment: .bottom, spacing: 8) {
                    Spacer(minLength: 12)
                    userText(text).fixedSize(horizontal: true, vertical: false)
                    userAvatar
                }
            }
            VStack(alignment: .trailing, spacing: 8) {
                userAvatar
                if !text.isEmpty { userText(text) }
            }.frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    var body: some View {
        VStack(alignment: user ? .trailing : .leading, spacing: 8) {
            if user {
                userMessage(turn["text"].string)
            } else if turn["role"] == "system" {
                Label("Workspace".localized, systemImage: "square.stack.3d.up")
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    MacAvatar(name: name, size: 30)
                    Text(verbatim: name).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                }
            }
            ForEach(Array(turn["attachments"].array.enumerated()), id: \.offset) { _, item in
                Label(item["name"].string, systemImage: "paperclip").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(turn["messages"].array.enumerated()), id: \.offset) { _, message in
                MacMessage(message: message, model: model, assistant: turn["role"] == "assistant", isFinal: model.isComplete(turn))
            }
        }.frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }
}

struct MacMessage: View {
    let message: JSONValue
    let model: ChatModel
    let assistant: Bool
    let isFinal: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch message["type"].string {
            case "text" where assistant: ChatReplyView(text: message["content"].string, isFinal: isFinal).equatable()
            case "reasoning": DisclosureGroup("Thinking".localized) { MacMarkdown(text: message["content"].string).foregroundStyle(.secondary) }.font(.callout)
            case "tool":
                let status = ToolActivityStatus.resolve(message)
                DisclosureGroup {
                    if !message["input"].isNull { MacCode(text: ToolCodeContent(message["input"]).text, language: "json") }
                    if !message["output"].isNull { MacCode(text: ToolCodeContent(message["output"]).text, language: "json") }
                } label: {
                    Label {
                        Text(message["name"].string.nonEmpty ?? "Tool activity".localized)
                    } icon: {
                        if let symbol = status.symbol { Image(systemName: symbol) }
                        else { ProgressView().controlSize(.mini) }
                    }.font(.caption).foregroundStyle(status == .failed ? .orange : .secondary)
                }
            case "error": Text(message["content"].string).foregroundStyle(.red)
            default: if !message["content"].string.isEmpty { MacMarkdown(text: message["content"].string) }
            }
            if message["approval"]["status"] == "pending" { MacApproval(approval: message["approval"], model: model) }
            if message["user_input"]["status"] == "pending" { MacQuestions(input: message["user_input"], model: model).id(message["user_input"]["user_input_id"]) }
        }
    }
}
struct MacApproval: View {
    let approval: JSONValue
    let model: ChatModel
    var body: some View {
        GroupBox("Permission requested".localized) {
            if approval["can_approve"].bool {
                if approval["options"].array.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack { decisions }
                        VStack(alignment: .leading) { decisions }
                    }
                } else {
                    ForEach(approval["options"].array, id: \.self) { option in
                        Button(option.text("name", "id")) {
                            respond(option["kind"].string.hasPrefix("reject") ? "reject" : "approve", option: option["id"].string)
                        }
                    }
                }
            } else {
                Text("A workspace manager must approve this action.".localized).font(.callout)
            }
        }.disabled(approval["can_approve"].bool && !model.canRespond(to: approval))
    }
    @ViewBuilder private var decisions: some View {
        Button("Allow once".localized) { respond("approve") }
        Button("Decline".localized) { respond("reject") }
    }
    private func respond(_ decision: String, option: String = "") {
        Task { await model.respond(to: approval, decision: decision, option: option) }
    }
}
struct MacQuestions: View {
    let input: JSONValue
    let model: ChatModel
    @State private var drafts: [String: UserInputDraft] = [:]
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(input["questions"].array, id: \.self) { question in
                    let id = UserInputDraft.questionID(question)
                    Text(question.text("text", "question", "title", "prompt")).fontWeight(.medium)
                    ForEach(question["options"].array, id: \.self) { option in
                        Button { drafts[id, default: UserInputDraft()].select(option["id"].string, question: question) } label: {
                            Label(option.text("label", "title", "id"), systemImage: drafts[id, default: UserInputDraft()].optionIDs.contains(option["id"].string) ? "checkmark.circle.fill" : "circle")
                        }.buttonStyle(.plain)
                    }
                    if question["allow_custom"].bool && question["kind"] != "text" {
                        Toggle("Write my own answer".localized, isOn: Binding(get: { drafts[id, default: UserInputDraft()].customSelected }, set: { enabled in drafts[id, default: UserInputDraft()].customSelected = enabled; if enabled && question["kind"] != "multi_select" { drafts[id]?.optionIDs = [] } }))
                    }
                    if question["kind"] == "text" || drafts[id, default: UserInputDraft()].customSelected {
                        TextField("Your answer".localized, text: Binding(get: { drafts[id, default: UserInputDraft()].text }, set: { drafts[id, default: UserInputDraft()].text = $0 })).textFieldStyle(.roundedBorder)
                    }
                }
                Button("Send answers".localized) { if let answers = UserInputDraft.answers(for: input["questions"].array, drafts: drafts) { Task { await model.control("user_input_response", extra: ["decision_id": input["user_input_id"], "answers": .array(answers)]) } } }
                    .disabled(!input["can_respond"].bool || UserInputDraft.answers(for: input["questions"].array, drafts: drafts) == nil)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }
}
struct MacMarkdown: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(MarkdownSegment.parse(text).enumerated()), id: \.offset) { _, segment in
                if segment.isCode { MacCode(text: segment.text, language: segment.language) }
                else { Text((try? AttributedString(markdown: segment.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(segment.text)).font(.system(size: 14)).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}
struct MacCode: View {
    let text: String
    var language: String?
    var copyAction = "Copy"
    @Environment(\.colorScheme) private var scheme
    private struct Request: Equatable {
        let text: String
        let language: String?
        let dark: Bool
    }
    private var request: Request { Request(text: text, language: language, dark: scheme == .dark) }
    @State private var rendered: Request?
    @State private var highlighted = AttributedString()
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text(language ?? "Code".localized); Spacer(); Button(copyAction.localized) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }.buttonStyle(.plain) }.font(.caption).foregroundStyle(.secondary).padding(10)
            Divider()
            ScrollView(.horizontal) { Text(rendered == request ? highlighted : AttributedString(text)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(12).frame(maxWidth: .infinity, alignment: .leading) }
        }.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .task(id: request) {
            let current = request
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let result = await CodeHighlighting.render(current.text, language: current.language, dark: current.dark)
            guard !Task.isCancelled else { return }
            highlighted = result
            rendered = current
        }
    }
}
struct MacError: View {
    var message: String
    var retry: (() -> Void)?
    var body: some View {
        HStack { Label(message, systemImage: "exclamationmark.circle").font(.callout).textSelection(.enabled); if let retry { Button("Retry".localized, action: retry) } }.foregroundStyle(.red).padding(12)
    }
}
