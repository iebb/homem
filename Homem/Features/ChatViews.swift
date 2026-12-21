import SwiftUI
import UniformTypeIdentifiers

struct ConversationsView: View {
    var macSection: Binding<HomeSection>? = nil
    @Environment(\.workspaceSceneID) private var workspaceSceneID
    #if os(visionOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.appAccent) private var accent
    @Environment(AppStore.self) private var store
    @State private var directory = ChatDirectory()
    @State private var selection: ChatDestination?
    @State private var selectionScope: ChatDirectory.Scope?
    @State private var newChat = false
    @State private var rename: Record?
    @State private var newTitle = ""
    @State private var deletion: Record?
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var macNavigationPath = NavigationPath()
    private var showsChats: Bool { (macSection?.wrappedValue ?? .chats) == .chats }
    private var currentConversation: ChatDestination? {
        guard let selection, selectionScope == scope else { return nil }
        return store.chatWorkspace(for: selection.botID, windowID: workspaceSceneID).snapshot.conversation ?? selection
    }
    private var macDetailTitle: String {
        showsChats ? (currentConversation?.title ?? "") : (macSection?.wrappedValue.title.localized ?? "")
    }
    private var scope: ChatDirectory.Scope? { ChatDirectory.Scope(store) }
    private var agentName: String { store.selectedBot?.title ?? "Choose an agent".localized }
    private var needsCompactBackControl: Bool {
        #if HOMEM_DUO_SDK
        if #available(iOS 27.1, *) { return sizeClass != .regular }
        #endif
        return false
    }
    private var usesSidebar: Bool {
        #if os(visionOS)
        false
        #else
        sizeClass == .regular
        #endif
    }
    private var conversationSelection: Binding<ChatDestination?> {
        Binding(get: {
            showsChats && selectionScope == scope ? selection : nil
        }, set: { value in
            selectionScope = scope
            selection = value
            if value != nil { macSection?.wrappedValue = .chats }
        })
    }
    var body: some View {
        let scope = scope
        navigation
            .modifier(ChatDirectoryActivity(directory: directory))
            .task(id: scope) {
                guard !Task.isCancelled, scope == ChatDirectory.Scope(store) else { return }
                if directory.scope != scope {
                    rename = nil; newTitle = ""; deletion = nil
                    // Preserve pane layout, but never restore an old selection into a
                    // different context. A just-created chat already has its new scope.
                    if selectionScope != scope {
                        selection = nil
                        compactColumn = .sidebar
                        columnVisibility = .all
                    }
                }
                await directory.activate(in: store)
            }
    }
    private var navigation: some View {
        #if os(visionOS)
        NavigationStack { conversationList }
            .accessibilityIdentifier("conversationLauncher")
        #else
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            conversationList
        } detail: {
            #if targetEnvironment(macCatalyst)
            NavigationStack(path: $macNavigationPath) {
                ZStack {
                    // Keep the chat alive while browsing another section, including
                    // its draft, attachments, pane layout, and active connection.
                    conversationDetail
                        .environment(\.homeChatVisible, showsChats)
                        .environment(\.homeSectionTitle, macSection?.wrappedValue.title.localized ?? "")
                        .opacity(showsChats ? 1 : 0)
                        .allowsHitTesting(showsChats)
                        .accessibilityHidden(!showsChats)
                    switch macSection?.wrappedValue ?? .chats {
                    case .chats: EmptyView()
                    case .agents: AgentsView()
                    case .library: LibraryView()
                    case .settings: SettingsView()
                    }
                }.navigationTitle(macDetailTitle)
            }
            #else
            conversationDetail
            #endif
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.expandChatWorkspace, { columnVisibility = .detailOnly })
        .onChange(of: selection) { _, value in
            if sizeClass != .regular { compactColumn = value == nil ? .sidebar : .detail }
            if value == nil { columnVisibility = .all }
        }
        .onChange(of: compactColumn) { _, column in
            if column == .sidebar { columnVisibility = .all }
        }
        .onChange(of: sizeClass) { _, value in
            if value == .compact { columnVisibility = .automatic }
        }
        #if targetEnvironment(macCatalyst)
        .background { WorkspaceWindowTitle(title: macDetailTitle.isEmpty ? "Homem" : "\(macDetailTitle) · Homem").frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true) }
        .modifier(WorkspaceWindowFocus(botID: store.selectedBot?.id ?? "", conversation: showsChats ? currentConversation : nil))
        .onChange(of: macSection?.wrappedValue) { _, _ in
            columnVisibility = .all
            macNavigationPath = NavigationPath()
        }
        #endif
        #endif
    }
    @ViewBuilder private var conversationDetail: some View {
        if let selection, selectionScope == scope {
            ChatScreen(destination: selection, showsAgentSwitcher: true).id(selection.botID)
                .navigationBarBackButtonHidden(needsCompactBackControl)
                .toolbar {
                    if needsCompactBackControl {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                self.selection = nil
                                compactColumn = .sidebar
                                columnVisibility = .all
                            } label: { Image(systemName: "chevron.backward") }
                                .accessibilityLabel("Chats".localized)
                                .accessibilityIdentifier("backToConversations")
                        }.adaptiveAvatarPlacement()
                    }
                }
        } else {
            EmptyState(title: "Choose a conversation", symbol: "bubble.left.and.bubble.right", detail: "Choose a conversation or start a new one.")
                .toolbar {
                    if sizeClass == .regular && showsChats {
                        ToolbarItem(placement: .topBarTrailing) {
                            AgentPickerMenu(selection: Binding(get: { store.selectedBot?.id ?? "" }, set: { store.selectedBotID = $0 }))
                        }.adaptiveAvatarPlacement()
                    }
                }
        }
    }
    private var drawsChatsTitle: Bool {
        #if os(visionOS)
        false
        #else
        !usesSidebar && macSection == nil
        #endif
    }
    private var conversationList: some View {
        // Keep the heading and search together, outside the list's scrolling
        // edge. A pinned top inset can be masked by a collapsing large title.
        VStack(spacing: 0) {
            directoryHeader
            directoryRows
        }
        .background(Theme.canvas)
        #if !os(visionOS)
        .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        #endif
        .navigationTitle(drawsChatsTitle ? "" : (macSection == nil ? "Chats".localized : "Homem"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                WorkspacePickerMenu()
            }.adaptiveAvatarPlacement()
            if !usesSidebar {
                ToolbarItem(placement: .topBarLeading) {
                    AgentPickerMenu(selection: Binding(get: { store.selectedBot?.id ?? "" }, set: { store.selectedBotID = $0 }))
                }.adaptiveAvatarPlacement()
            }
            ToolbarItem(placement: .topBarTrailing) { composeButton }
        }
    }
    private var directoryRows: some View {
        List(selection: conversationSelection) {
            #if targetEnvironment(macCatalyst)
            if let macSection {
                Section {
                    ForEach(HomeSection.allCases) { section in
                        Button { macSection.wrappedValue = section } label: {
                            Label(section.title.localized, systemImage: section.symbol)
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .listRowSeparator(.hidden)
                            .listRowBackground(RoundedRectangle(cornerRadius: 8).fill(macSection.wrappedValue == section ? accent.opacity(0.13) : .clear))
                            .accessibilityValue(macSection.wrappedValue == section ? "Selected".localized : "")
                            .accessibilityIdentifier("homeSection_" + section.rawValue)
                            .keyboardShortcut(section.shortcut, modifiers: .command)
                    }
                }
            }
            #endif
            if let error = store.error { ErrorBanner(message: error) { Task { await store.reload() } } }
            if let scope, directory.scope == scope, let bot = store.selectedBot {
                if let error = directory.mutationError { ErrorBanner(message: error) }
                let listing = directory.listing
                ForEach(listing.matches) { session in
                    conversationRow(session, bot: bot, scope: scope)
                }
                if listing.footer != .none {
                    ChatDirectoryFooter(directory: directory, state: listing.footer, hasRows: !listing.matches.isEmpty) {
                        newChat = true
                    }
                    .listRowSeparator(.hidden)
                }
            } else if store.loading || scope != nil {
                ChatDirectoryFooter(directory: directory, state: .loading, hasRows: false) {}
                    .listRowSeparator(.hidden)
            } else if store.error == nil {
                Text("No agents in this workspace.".localized).foregroundStyle(.secondary)
            }
        }
        .modifier(ConversationListStyle(isSidebar: usesSidebar))
        .tint(usesSidebar && (accent == Theme.accent(for: "system") || accent == .blue)
              ? Color(red: 0, green: 98/255, blue: 201/255) : accent)
        .scrollContentBackground(.hidden).background(Theme.canvas)
        .dismissKeyboardOnScroll()
        .refreshable {
            let original = scope
            await store.reload()
            if original == scope { await directory.refresh(in: store) }
        }
        .sheet(isPresented: $newChat) {
            NewConversationView(botID: store.selectedBot?.id ?? "") { route in
                guard scope == directory.scope, scope != nil else { return }
                store.selectedBotID = route.botID
                #if os(visionOS)
                openChat(route)
                #else
                macSection?.wrappedValue = .chats
                selectionScope = scope
                selection = route
                #endif
                if directory.scope == scope { Task { await directory.refresh(in: store) } }
            }
        }
        .alert("Rename conversation".localized, isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { record in
            TextField("Title".localized, text: $newTitle)
            Button("Save".localized) { update(record, title: newTitle) }
            Button("Cancel".localized, role: .cancel) { rename = nil }
        }
        .alert("Delete conversation?".localized, isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { record in
            Button("Delete".localized, role: .destructive) { update(record, title: nil) }
            Button("Cancel".localized, role: .cancel) { deletion = nil }
        } message: { record in
            Text(AppLocalization.format("“%@” will be permanently deleted.", record.title))
        }
    }

    private var directoryHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            if drawsChatsTitle {
                Text("Chats".localized).font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("chatsHeading")
            }
            // Native toolbars can collapse the labels to two initials even when
            // their ideal size fits. Keep a single readable line in the column.
            (Text(verbatim: store.pickerIdentity).foregroundColor(.replySecondary) + Text(" · ").foregroundColor(.replySecondary)
                + Text(verbatim: agentName).fontWeight(.semibold))
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true) // Each picker already speaks its current value.
            if let scope, scope == directory.scope {
                ChatTitleSearch(query: $directory.query)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, usesSidebar ? 16 : Theme.gutter)
        .padding(.vertical, 8)
        .background(Theme.canvas)
    }

    private func conversationRow(_ session: Record, bot: Record, scope: ChatDirectory.Scope) -> some View {
        let destination = ChatDestination(botID: bot.id, sessionID: session.id, title: session.title, botName: bot.title)
        let inset = usesSidebar ? 12 : Theme.gutter
        return conversationLink(destination) {
            ChatDirectoryRow(session: session, working: directory.activity.running.contains(session.id),
                             sidebar: usesSidebar, selected: conversationSelection.wrappedValue?.sessionID == session.id)
        }
        .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .accessibilityIdentifier("conversation_" + session.id)
        .contextMenu {
            if scope == self.scope {
                #if os(visionOS)
                Button("Open in new window".localized, systemImage: "macwindow.badge.plus") { openChat(destination) }
                #endif
                Button("Rename".localized, systemImage: "pencil") { rename = session; newTitle = session.title }
                Button("Delete".localized, systemImage: "trash", role: .destructive) { deletion = session }
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("Delete".localized) { deletion = session }.tint(.red)
        }
    }
    @ViewBuilder private func conversationLink<Label: View>(_ destination: ChatDestination, @ViewBuilder label: () -> Label) -> some View {
        #if os(visionOS)
        Button { openChat(destination) } label: { label() }
        #else
        NavigationLink(value: destination, label: label)
        #endif
    }
    #if os(visionOS)
    private func openChat(_ destination: ChatDestination) {
        if let route = store.chatWindowRoute(for: destination) {
            openWindow(id: "workspace-tool", value: route)
        }
    }
    #endif
    private var composeButton: some View {
        Button { newChat = true } label: {
            Image(systemName: "square.and.pencil").font(.title3)
                .frame(width: Theme.controlSize, height: Theme.controlSize)
        }
        .buttonStyle(.plain).foregroundStyle(accent)
        .accessibilityLabel("New chat".localized).accessibilityIdentifier("newConversation").disabled(scope == nil)
    }

    private func update(_ record: Record, title: String?) {
        Task { [scope] in
            guard scope == directory.scope,
                  await directory.update(record, title: title, in: store, windowID: workspaceSceneID),
                  selectionScope == scope, selection?.sessionID == record.id else { return }
            if title == nil { selection = nil }
            else if let route = currentConversation, route.sessionID == record.id {
                // Use the live route; the original selection may still carry a consumed first message.
                selection = route
            }
        }
    }
}

/// Let the system provide sidebar selection, insets, and compact window behavior.
private struct ConversationListStyle: ViewModifier {
    var isSidebar: Bool
    @ViewBuilder func body(content: Content) -> some View {
        #if os(visionOS)
        content.listStyle(.insetGrouped)
        #else
        if isSidebar { content.listStyle(.sidebar) }
        else { content.listStyle(.plain) }
        #endif
    }
}

struct ChatScreen: View {
    @Environment(\.workspaceSceneID) private var workspaceSceneID
    @Environment(AppStore.self) private var store
    let destination: ChatDestination
    var showsAgentSwitcher = false
    var onFirstMessageQueued: (() -> Void)? = nil
    var body: some View {
        if let api = store.api {
            AgentChatWorkspace(workspace: store.chatWorkspace(for: destination.botID, windowID: workspaceSceneID), api: api, destination: destination, showsAgentSwitcher: showsAgentSwitcher, onFirstMessageQueued: onFirstMessageQueued)
                .id(destination.botID)
        }
    }
}

private struct AgentChatWorkspace: View {
    @Environment(AppStore.self) private var store
    @Environment(\.expandChatWorkspace) private var expandWorkspace
    @Bindable var workspace: AgentWorkspaceState
    let api: APIClient
    let destination: ChatDestination
    let showsAgentSwitcher: Bool
    let onFirstMessageQueued: (() -> Void)?
    @State private var prepared = false
    @State private var titlesVisible = true
    @AppStorage("keepWorkspaceTitleBarsVisible") private var keepTitlesVisible = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.homeChatVisible) private var homeChatVisible
    @Environment(\.homeSectionTitle) private var homeSectionTitle
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var useReadingTitle: Bool {
        #if os(visionOS) || targetEnvironment(macCatalyst)
        false
        #else
        sizeClass == .compact && workspace.snapshot.panes.isEmpty
        #endif
    }
    private var route: ChatDestination { workspace.snapshot.conversation ?? destination }
    var body: some View {
        content
        .background { Theme.canvas.ignoresSafeArea(.container, edges: .bottom) }
        .navigationTitle(homeChatVisible ? (useReadingTitle ? "" : route.title) : homeSectionTitle).navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.canvas, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
        #if !os(visionOS)
        .toolbar(workspace.snapshot.panes.isEmpty ? .visible : .hidden, for: .tabBar)
        #endif
        .toolbar(.visible, for: .navigationBar)
        #if !os(visionOS)
        .onChange(of: keepTitlesVisible) { _, pinned in if pinned { titlesVisible = true } }
        .onChange(of: voiceOverEnabled) { _, enabled in if enabled { titlesVisible = true } }
        .onChange(of: workspace.snapshot.panes.isEmpty) { _, _ in titlesVisible = true }
        #endif
        .toolbar {
            if homeChatVisible {
                #if !os(visionOS)
                ToolbarItem(placement: .topBarTrailing) { paneMenu }
                #endif
                if showsAgentSwitcher {
                    ToolbarItem(placement: .topBarTrailing) {
                        AgentPickerMenu(selection: Binding(get: { destination.botID }, set: { store.selectedBotID = $0 }))
                    }.adaptiveAvatarPlacement()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        NavigationLink("Workspace".localized, systemImage: "folder") { WorkspaceView(botID: destination.botID, name: destination.botName) }
                        NavigationLink("Conversation settings".localized, systemImage: "slider.horizontal.3") { ConversationSettingsView(botID: route.botID, sessionID: route.sessionID) }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        #if os(visionOS)
        .ornament(attachmentAnchor: .scene(.bottom)) {
            SpatialWindowMenu(botID: route.botID, conversation: route)
            .labelStyle(.titleAndIcon)
            .controlSize(.large)
            .padding(12)
            .glassBackgroundEffect(in: Capsule())
        }
        #endif
        .onAppear {
            if !prepared { workspace.snapshot.conversation = destination; prepared = true }
        }
        .onChange(of: destination) { _, value in workspace.snapshot.conversation = value }
    }
    private var content: some View {
        #if os(visionOS)
        // Native windows own their content. Never instantiate saved split panes
        // (or their terminal/desktop connections) on visionOS.
        chat
        #else
        WorkspaceCanvas(workspace: $workspace.snapshot, titlesVisible: $titlesVisible, autoHideTitles: !keepTitlesVisible && !voiceOverEnabled, api: api, botID: destination.botID, botName: destination.botName) { chat }
        #endif
    }
    private var chat: some View {
        let currentRoute = route
        return ChatContent(model: ChatModel(api: api, botID: currentRoute.botID, sessionID: currentRoute.sessionID), destination: currentRoute, allowsWorkspace: false, showsReadingTitle: useReadingTitle,
                           onFirstMessageQueued: {
                               if workspace.snapshot.conversation?.sessionID == currentRoute.sessionID { workspace.snapshot.conversation?.firstMessage = nil }
                               onFirstMessageQueued?()
                           }).id(currentRoute.sessionID)
    }
    #if !os(visionOS)
    private var paneMenu: some View {
        Menu {
            #if targetEnvironment(macCatalyst)
            Section("New window".localized) {
                WorkspaceWindowButtons(botID: route.botID, conversation: route)
            }
            #endif
            Section("Add pane".localized) {
                ForEach(ChatWorkspaceTool.allCases) { tool in
                    Button(tool.title.localized, systemImage: tool.symbol) {
                        workspace.snapshot.panes.append(WorkspacePane(tool: tool, botID: destination.botID))
                        expandWorkspace()
                    }.accessibilityIdentifier("addPane_" + tool.rawValue)
                }
            }
            if !workspace.snapshot.panes.isEmpty {
                Toggle("Keep pane bars visible".localized, isOn: $keepTitlesVisible)
                Picker("Arrange panes".localized, selection: $workspace.snapshot.arrangement) {
                    ForEach(WorkspaceArrangement.allCases) { item in Text(item.title.localized).tag(item) }
                }
                Button("Chat only".localized, systemImage: "bubble.left") {
                    workspace.snapshot.panes = []
                    workspace.snapshot.primaryIndex = 0
                    workspace.snapshot.docking = nil
                }
            }
        } label: {
            Image(systemName: "rectangle.badge.plus")
        }
        #if targetEnvironment(macCatalyst)
        .accessibilityLabel("Workspace".localized)
        #else
        .accessibilityLabel("Add pane".localized)
        #endif
        .accessibilityIdentifier("chatSplitView")
    }
    #endif
}

private struct IdentifiedChat: Identifiable { let route: ChatDestination; var id: String { route.sessionID } }

struct ChatContent: View {
    @Environment(\.workspaceSceneID) private var workspaceSceneID
    #if os(visionOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @Environment(AppStore.self) private var store
    @Environment(\.expandChatWorkspace) private var expandWorkspace
    @State var model: ChatModel
    let destination: ChatDestination
    var allowsWorkspace = true
    var showsReadingTitle = false
    var onFirstMessageQueued: (() -> Void)? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var attachments: [JSONValue] = []
    @State private var filePicker = false
    @State private var editTurn: JSONValue?
    @State private var editText = ""
    @State private var forked: ChatDestination?
    @FocusState private var composerFocused: Bool
    @State private var voice = VoiceRecorder()
    @State private var sentFirstMessage = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var chatGutter = Theme.gutter
    @State private var reading = TranscriptPosition()
    @State private var compactTranscript = false
    @ScaledMetric(relativeTo: .body) private var decisionSpace: CGFloat = 130
    @State private var paneHeight: CGFloat = 0
    private var compactJump: Bool { compactTranscript || dockedApproval != nil }
    // Only move a choice out of the transcript if its full request can travel
    // with it. Never guess which text belongs to one of several tool calls.
    private var dockedApproval: (request: JSONValue, question: String)? {
        guard !reading.following, model.connection == "Connected", !model.runtime.needsSnapshot,
              model.runtime.run["status"] == "waiting_decision" else { return nil }
        let ancillary = (!attachments.isEmpty || voice.recording ? 68 : 0) + (!model.queue.items.isEmpty ? 84 : 0)
        guard paneHeight >= 166 + decisionSpace * 1.5 + CGFloat(ancillary) else { return nil }
        let messages = model.runtime.messages
        guard messages.count == 2, messages[0]["type"] == "text", messages[1]["type"] == "tool" else { return nil }
        let question = messages[0]["content"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        let approval = messages[1]["approval"]
        guard !question.isEmpty, question.count <= 65, !question.contains(where: \.isNewline),
              question.last == "?" || question.last == "？", approval["status"] == "pending",
              approval["can_approve"].bool, approval["options"].array.isEmpty,
              !approval["approval_id"].string.isEmpty else { return nil }
        return (approval, question)
    }
    private var presentedCanvas: some View {
        #if os(visionOS)
        transcript
        #else
        transcript.sheet(item: Binding(get: { forked.map(IdentifiedChat.init) }, set: { forked = $0?.route })) { item in
            NavigationStack { ChatScreen(destination: item.route) }
        }
        #endif
    }
    var body: some View {
        presentedCanvas
        .task {
            if !sentFirstMessage, let first = destination.firstMessage ?? store.takeWindowDraft(for: destination, windowID: workspaceSceneID) {
                sentFirstMessage = true
                model.workspaceTargetID = first.targetID
                model.draft = first.text
                // Queue before connecting, so navigation or reconnects cannot send twice.
                _ = await model.send(attachments: first.attachments)
                onFirstMessageQueued?()
            }
            await model.start()
        }.onDisappear { model.stop(); voice.cancel() }
        .task(id: model.draft) { do { try await Task.sleep(for: .milliseconds(600)); model.saveDraft() } catch {} }
        .onChange(of: store.modelCatalogRevision) { _, _ in Task { await model.loadModels() } }
        .onChange(of: scenePhase) { _, phase in if phase == .background { model.stop() }; if phase == .active { Task { await model.start() } } }
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            do { for url in try result.get() { try attach(url) } } catch { model.error = error.localizedDescription }
        }
        .alert("Edit message".localized, isPresented: Binding(get: { editTurn != nil }, set: { if !$0 { editTurn = nil } })) {
            TextField("Message".localized, text: $editText)
            Button("Send".localized) { if let turn = editTurn { Task { await model.mutateTurn(turn, type: "edit_message", text: editText) } } }
            Button("Cancel".localized, role: .cancel) { editTurn = nil }
        }
    }
    private var transcript: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if showsReadingTitle {
                    Text(verbatim: destination.title).font(.headline)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("chatReadingTitle")
                }
                ChatActivityHeader(model: model, agentName: destination.botName)
            }
            .padding(.horizontal, chatGutter).frame(maxWidth: 840)
            TranscriptReader(model: model, spacing: 20, gutter: chatGutter, maxWidth: 840,
                             position: $reading, compact: compactJump) { turn in
                TurnView(turn: turn, agentName: destination.botName, model: model)
                    .environment(\.dockedApprovalID, dockedApproval?.request["approval_id"].string)
                    .contextMenu { turnActions(turn) }
            }
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { geometry in
            let width = geometry.size.width
            return width < 375 ? 16 : width < 500 ? Theme.gutter : 22
        } action: { chatGutter = $0 }
        .onGeometryChange(for: Bool.self) {
            $0.size.height < 460 || ($0.size.width < 380 && $0.size.height < 600)
        } action: { compactTranscript = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { paneHeight = $0 }
    }

    @ViewBuilder private func turnActions(_ turn: JSONValue) -> some View {
        Button("Copy".localized, systemImage: "doc.on.doc") {
            UIPasteboard.general.string = turn["role"] == "user"
                ? turn["text"].string : turn["messages"].array.map { $0["content"].string }.joined(separator: "\n")
        }
        if turn["role"] == "assistant" {
            Button("Read aloud".localized, systemImage: "speaker.wave.2") {
                voice.speak(turn["messages"].array.filter { $0["type"] == "text" }.map { $0["content"].string }.joined(separator: "\n"))
            }
        }
        if !model.active {
            Button("Retry from here".localized, systemImage: "arrow.clockwise") {
                Task { await model.mutateTurn(turn, type: "retry_message") }
            }
            if turn["role"] == "user" {
                Button("Edit message".localized, systemImage: "pencil") { editTurn = turn; editText = turn["text"].string }
            }
            if turn["runtime_forkable"].bool {
                Button("Fork conversation".localized, systemImage: "arrow.triangle.branch") { Task { await fork(turn) } }
            }
        }
    }

    private var hasComposerInput: Bool {
        !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    private var composer: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                if !model.queue.items.isEmpty || model.queue.error != nil {
                    ChatQueueView(queue: model.queue)
                        .frame(maxHeight: compactTranscript && model.queue.error == nil ? 84 : nil)
                }
                if voice.recording { recordingControls }
                if let error = voice.error { Text(error).font(.footnote).foregroundStyle(.red) }
                if !attachments.isEmpty { attachmentStrip }
                if let decision = dockedApproval {
                    Divider()
                    ApprovalView(approval: decision.request, model: model, question: decision.question)
                        .id(decision.request["approval_id"].string)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 2)
                }
                HStack(spacing: 8) {
                    composerField
                    if compactJump && reading.showsJump {
                        TranscriptJumpButton(position: $reading, compact: true).layoutPriority(1)
                    }
                }
            }
            HStack(spacing: 6) {
                modelMenu
                Spacer(minLength: 0)
                if composerFocused {
                    Button { composerFocused = false } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .frame(width: Theme.controlSize, height: Theme.controlSize).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).spatialHoverEffect()
                    .accessibilityLabel("Hide keyboard".localized).accessibilityIdentifier("hideChatKeyboard")
                }
            }
            .frame(minHeight: Theme.controlSize)
        }
        .padding(.horizontal, 16).padding(.top, 8)
        .frame(maxWidth: 840).frame(maxWidth: .infinity)
        .background(Theme.canvas)
    }

    private var composerField: some View {
        HStack(alignment: .bottom, spacing: 4) {
            Menu {
                Button("Attach a file".localized, systemImage: "paperclip") { filePicker = true }
                Button("Record voice message".localized, systemImage: "mic") { Task { await voice.start() } }
                    .disabled(voice.recording)
            } label: {
                Image(systemName: "plus").font(.title3).frame(width: Theme.controlSize, height: Theme.controlSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).spatialHoverEffect().accessibilityLabel("Add attachment".localized)
            let destinationLabel = AppLocalization.format("Message %@…", destination.botName)
            let shortHint = chatGutter == 16 || typeSize.isAccessibilitySize || (compactJump && reading.showsJump)
            let hint = shortHint ? "Message".localized : destinationLabel
            TextField(destinationLabel, text: $model.draft,
                      prompt: Text(verbatim: hint).foregroundColor(.replySecondary), axis: .vertical)
                .accessibilityLabel(destinationLabel)
                .font(.body).lineLimit(1...(compactJump ? 2 : 7)).padding(.vertical, 8).frame(minHeight: Theme.controlSize)
                .focused($composerFocused).accessibilityIdentifier("messageComposer")
            if model.active {
                Menu {
                    Button("Stop response".localized, role: .destructive) { Task { await model.control("abort") } }
                    if hasComposerInput, model.queue.steerSupported {
                        Button("Steer current response".localized) {
                            Task { _ = await model.enqueue(kind: .steer, attachments: attachments) }
                        }.disabled(model.queue.submitting)
                    }
                } label: {
                    Image(systemName: "stop.circle").font(.title2).frame(width: Theme.controlSize, height: Theme.controlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).spatialHoverEffect().accessibilityLabel("Response controls".localized)
            }
            if !model.active || hasComposerInput { sendButton }
        }
        .padding(3)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.separator, lineWidth: 0.5))
    }

    private var sendButton: some View {
        // An unconfirmed queue request is retried on its original route, even after the run ends.
        let queue = model.active || model.queue.retryKind(for: model.draft) != nil
        return Button {
            let sentAttachments = attachments
            Task {
                if await model.send(attachments: sentAttachments) {
                    if attachments == sentAttachments { attachments = [] }
                    if model.draft.isEmpty { composerFocused = false }
                }
            }
        } label: {
            ChatSendIcon(queue: queue, submitting: model.queue.submitting)
        }
        .buttonStyle(.plain).spatialHoverEffect()
        .disabled(!hasComposerInput || model.queue.submitting)
        .accessibilityLabel((queue ? "Queue message" : "Send message").localized)
        .accessibilityIdentifier("sendMessage")
    }

    private var modelMenu: some View {
        let title = model.models.first { $0.id == model.modelID }?.title ?? "Agent default".localized
        return Menu {
            Picker("Model".localized, selection: $model.modelID) {
                Text("Agent default".localized).tag("")
                ForEach(model.models) { Text(verbatim: $0.title).tag($0.id) }
            }
            Picker("Reasoning".localized, selection: $model.effort) {
                ForEach(["", "none", "minimal", "low", "medium", "high", "xhigh", "max"], id: \.self) {
                    Text($0.isEmpty ? "Default reasoning".localized : $0.capitalized.localized).tag($0)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "sparkle").accessibilityHidden(true)
                if let effort = model.effort.nonEmpty {
                    let modelName = Text(verbatim: title)
                    let level = Text(effort.capitalized.localized).foregroundStyle(Color.replySecondary)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { modelName; level }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 0) { modelName.lineLimit(1); level }
                    }
                } else { Text(verbatim: title).lineLimit(2) }
            }
            .font(.footnote).padding(.horizontal, 6)
            .frame(minWidth: Theme.controlSize, minHeight: Theme.controlSize).contentShape(Rectangle())
        }
        .buttonStyle(.plain).spatialHoverEffect()
    }

    private var recordingControls: some View {
        let duration = Label("Recording · up to 5 minutes".localized, systemImage: "record.circle").foregroundStyle(.red)
        let actions = HStack {
            Button { voice.cancel() } label: {
                Text("Cancel".localized).frame(minWidth: Theme.controlSize, minHeight: Theme.controlSize)
            }
            Button {
                guard let url = voice.finish() else { return }
                defer { try? FileManager.default.removeItem(at: url) }
                do { try attach(url) } catch { model.error = error.localizedDescription }
            } label: {
                Text("Attach".localized).frame(minWidth: Theme.controlSize, minHeight: Theme.controlSize)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack { duration; Spacer(minLength: 0); actions }
            VStack(alignment: .leading, spacing: 0) { duration; actions }
        }.font(.footnote)
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(Array(attachments.enumerated()), id: \.offset) { index, item in
                    Button { attachments.remove(at: index) } label: {
                        Label(item["name"].string, systemImage: "xmark.circle.fill")
                            .font(.footnote).padding(8).background(.quaternary, in: Capsule())
                            .frame(minHeight: Theme.controlSize).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).spatialHoverEffect()
                    .accessibilityLabel(AppLocalization.format("Remove %@", item["name"].string))
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    func attach(_ url: URL) throws {
        attachments.append(try ChatAttachment.read(url, existingCount: attachments.count))
    }

    func fork(_ turn: JSONValue) async {
        do {
            let value = try await model.api.call(model.sessionPath + "/fork", method: "POST", body: ["turn_id": turn["turn_id"]])
            let destination = ChatDestination(botID: self.destination.botID, sessionID: value["id"].string, title: value["title"].string, botName: self.destination.botName)
            #if os(visionOS)
            if let route = store.chatWindowRoute(for: destination) { openWindow(id: "workspace-tool", value: route) }
            #else
            forked = destination
            #endif
        } catch { model.error = error.localizedDescription }
    }
}

private struct ChatSendIcon: View {
    @Environment(\.self) private var environment
    @Environment(\.appAccent) private var accent
    let queue: Bool
    let submitting: Bool

    var body: some View {
        // Keep the chosen accent and contrast the glyph against brighter colors like amber.
        let color = accent.resolve(in: environment)
        let luminance = 0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
        let foreground: Color = luminance > 0.179 ? .black : .white
        Group {
            if submitting { ProgressView().tint(foreground) }
            else { Image(systemName: queue ? "text.badge.plus" : "arrow.up").font(.body.weight(.semibold)) }
        }
        .foregroundStyle(foreground)
        .frame(width: Theme.controlSize, height: Theme.controlSize)
        .background(accent, in: Circle())
    }
}

private struct ChatActivityHeader: View {
    @Environment(\.appAccent) private var accent
    let model: ChatModel
    let agentName: String

    var body: some View {
        let name = Text(verbatim: agentName).foregroundStyle(Color.replySecondary)
            .accessibilityValue(model.connection == "Connected" && !model.runtime.active ? model.connection.localized : "")
        let status = HStack(spacing: 6) {
            if let activity = model.activityLabel {
                Circle().fill(accent).frame(width: 5, height: 5).accessibilityHidden(true)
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
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
    }
}

struct TurnView: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(AppStore.self) private var store
    let turn: JSONValue
    let agentName: String
    let model: ChatModel

    private var user: Bool { turn["role"] == "user" }
    private var userAvatar: some View {
        AgentAvatar(name: store.accountName, avatarURL: store.accountAvatarURL, size: 30)
            .accessibilityElement(children: .ignore).accessibilityLabel("You".localized)
    }

    private func userText(_ text: String) -> some View {
        MarkdownContent(text: text)
            .padding(.horizontal, 15).padding(.vertical, 12)
            .background(accent.opacity(scheme == .dark ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 18))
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
                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.replySecondary)
            } else {
                HStack(spacing: 8) {
                    AgentAvatar(name: agentName, avatarURL: store.bots.first { $0.id == model.botID }?.value.avatarURL ?? "", size: 30)
                    Text(verbatim: agentName).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                }
            }
            ForEach(Array(turn["attachments"].array.enumerated()), id: \.offset) { _, item in
                AttachmentView(item: item, model: model)
            }
            MessageSequence(messages: turn["messages"].array, model: model,
                            assistant: turn["role"] == "assistant", isFinal: model.isComplete(turn))
        }.frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }
}

struct MessageBlockView: View {
    let message: JSONValue
    let model: ChatModel
    let assistant: Bool
    let isFinal: Bool
    var body: some View {
        switch message["type"].string {
        case "text":
            if assistant { ChatReplyView(text: message["content"].string, isFinal: isFinal).equatable() }
            else { MarkdownContent(text: message["content"].string) }
        case "reasoning": DisclosureGroup { MarkdownContent(text: message["content"].string).foregroundStyle(.secondary) } label: { Label("Thinking".localized, systemImage: "sparkles").font(.subheadline).foregroundStyle(.secondary) }
        case "tool": ToolActivityView(messages: [message], model: model)
        case "attachments": ForEach(Array(message["attachments"].array.enumerated()), id: \.offset) { _, item in AttachmentView(item: item, model: model) }
        case "error": ErrorBanner(message: message["content"].string)
        default: if !message["content"].string.isEmpty { Text(message["content"].string).font(.callout).foregroundStyle(.secondary) }
        }
        // ToolActivityView already presents decisions outside its disclosure.
        if message["type"] != "tool" {
            if message["approval"]["status"] == "pending" { ApprovalView(approval: message["approval"], model: model) }
            if message["user_input"]["status"] == "pending" { UserInputView(input: message["user_input"], model: model) }
        }
    }
}

struct MarkdownContent: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(MarkdownSegment.parse(text).enumerated()), id: \.offset) { _, part in
                if part.isCode {
                    CodeBlockView(code: part.text, language: part.language)
                } else {
                    Text(inlineMarkdown(part.text.trimmingCharacters(in: .newlines))).textSelection(.enabled).lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
    private func inlineMarkdown(_ text: String) -> AttributedString {
        var result = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = .system(.body, design: .monospaced)
            result[run.range].backgroundColor = Color(.tertiarySystemFill)
        }
        return result
    }
}

private struct DockedApprovalID: EnvironmentKey {
    static let defaultValue: String? = nil
}
private extension EnvironmentValues {
    var dockedApprovalID: String? {
        get { self[DockedApprovalID.self] }
        set { self[DockedApprovalID.self] = newValue }
    }
}

struct ApprovalView: View {
    let approval: JSONValue
    let model: ChatModel
    var question: String? = nil
    @Environment(\.dockedApprovalID) private var dockedID
    @Environment(\.self) private var environment
    @Environment(\.appAccent) private var accent
    private var approvalTint: Color {
        guard accent == Theme.accent(for: "system") || accent == .blue else { return accent }
        return environment.colorScheme == .dark
            ? Color(red: 103/255, green: 179/255, blue: 1)
            : Color(red: 0, green: 98/255, blue: 201/255)
    }
    private var declineInk: Color {
        if environment.colorSchemeContrast == .increased { return .primary }
        return environment.colorScheme == .dark
            ? Color(red: 1, green: 145/255, blue: 136/255)
            : Color(red: 176/255, green: 32/255, blue: 28/255)
    }
    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Permission requested".localized, systemImage: "hand.raised").font(.subheadline.weight(.semibold))
            if let question {
                Text(verbatim: question).font(.footnote).foregroundStyle(.primary)
                    .accessibilityIdentifier("approvalRequestContext")
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
    var body: some View {
        content.disabled(approval["can_approve"].bool && !model.canRespond(to: approval))
    }
    @ViewBuilder private var content: some View {
        if dockedID == nil || approval["approval_id"].string != dockedID {
            if approval["can_approve"].bool && approval["options"].array.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { title; Spacer(minLength: 0); decisions }
                    VStack(alignment: .leading, spacing: 8) {
                        title
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { decisions }
                            VStack(alignment: .leading, spacing: 8) { decisions }
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    title
                    if approval["can_approve"].bool {
                        ForEach(approval["options"].array, id: \.self) { option in
                            Button(option["name"].string.nonEmpty ?? option["id"].string) {
                                respond(option["kind"].string.hasPrefix("reject") ? "reject" : "approve", option: option["id"].string)
                            }.buttonStyle(.bordered)
                        }
                    } else {
                        Text("A workspace manager must approve this action.".localized).font(.footnote).foregroundStyle(Color.replySecondary)
                    }
                }.controlSize(.large)
            }
        }
    }
    @ViewBuilder private var decisions: some View {
        let color = approvalTint.resolve(in: environment)
        let luminance = 0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
        Button { respond("approve") } label: {
            decisionLabel("Allow once").foregroundStyle(luminance > 0.179 ? Color.black : Color.white)
        }.buttonStyle(.borderedProminent).tint(approvalTint)
        Button(role: .destructive) { respond("reject") } label: {
            decisionLabel("Decline").foregroundStyle(declineInk)
        }.buttonStyle(.bordered).tint(Color.secondary)
    }
    private func decisionLabel(_ key: String) -> some View {
        Text(key.localized).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: Theme.controlSize - 12).contentShape(Rectangle())
    }
    func respond(_ decision: String, option: String = "") {
        Task { await model.respond(to: approval, decision: decision, option: option) }
    }
}

struct UserInputView: View {
    @Environment(\.appAccent) private var accent
    let input: JSONValue
    let model: ChatModel
    @State private var drafts: [String: UserInputDraft] = [:]
    @State private var submitting = false
    @FocusState private var focusedQuestion: String?
    private var questions: [JSONValue] { input["questions"].array }
    private var answers: [JSONValue]? { UserInputDraft.answers(for: questions, drafts: drafts) }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(questions, id: \.self) { question in
                let id = UserInputDraft.questionID(question)
                let draft = drafts[id, default: UserInputDraft()]
                VStack(alignment: .leading, spacing: 10) {
                    Text(question.text("text", "question", "title", "prompt"))
                        .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    if question["kind"] != "text" {
                        VStack(spacing: 6) {
                            ForEach(question["options"].array, id: \.self) { option in
                                choice(option.text("label", "title", "id"), detail: option["description"].string,
                                       selected: draft.optionIDs.contains(option["id"].string), multiple: question["kind"] == "multi_select") {
                                    drafts[id, default: UserInputDraft()].select(option["id"].string, question: question)
                                    if !drafts[id, default: UserInputDraft()].customSelected { focusedQuestion = nil }
                                }.accessibilityIdentifier("answerOption_" + id + "_" + option["id"].string)
                            }
                            if question["allow_custom"].bool {
                                choice("Write my own answer".localized, selected: draft.customSelected, multiple: question["kind"] == "multi_select") {
                                    drafts[id, default: UserInputDraft()].selectCustom(question: question)
                                    focusedQuestion = drafts[id, default: UserInputDraft()].customSelected ? id : nil
                                }.accessibilityIdentifier("customAnswer_" + id)
                            }
                        }
                    }
                    if question["kind"] == "text" || draft.customSelected {
                        TextField(question["placeholder"].string.nonEmpty ?? "Your answer".localized,
                                  text: Binding(get: { drafts[id, default: UserInputDraft()].text }, set: { drafts[id, default: UserInputDraft()].text = $0 }), axis: .vertical)
                            .font(.body).lineLimit(2...6).focused($focusedQuestion, equals: id)
                            .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(0.3), lineWidth: 1))
                            .accessibilityIdentifier("answerText_" + id)
                    }
                }
            }
            Button {
                guard let answers, !submitting else { return }
                focusedQuestion = nil
                submitting = true
                Task {
                    defer { submitting = false }
                    await model.control("user_input_response", extra: ["decision_id": input["user_input_id"], "answers": .array(answers)])
                }
            } label: {
                HStack(spacing: 8) {
                    if submitting { ProgressView().tint(.white) }
                    Text("Send answers".localized).fontWeight(.semibold)
                }.frame(maxWidth: .infinity).padding(.vertical, 4)
            }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!input["can_respond"].bool || answers == nil || submitting)
                .accessibilityIdentifier("sendUserInputAnswers")
        }.padding(.vertical, 8)
            .disabled(!input["can_respond"].bool || submitting)
            .onChange(of: input["user_input_id"]) { _, _ in drafts = [:]; focusedQuestion = nil }
    }
    private func choice(_ title: String, detail: String = "", selected: Bool, multiple: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: multiple ? (selected ? "checkmark.square.fill" : "square") : (selected ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: 20)).foregroundStyle(selected ? accent : .secondary).padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }.padding(12).frame(maxWidth: .infinity, minHeight: max(48, Theme.controlSize), alignment: .leading)
                .background(selected ? accent.opacity(0.08) : Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? accent.opacity(0.45) : .clear, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(selected ? "Selected".localized : "")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct AttachmentView: View {
    let item: JSONValue
    let model: ChatModel
    @State private var downloaded: URL?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading) {
            if let downloaded { ShareLink(item: downloaded) { Label(item["name"].string.nonEmpty ?? "Attachment".localized, systemImage: "square.and.arrow.up") } }
            else { Button { Task { await download() } } label: { Label(item["name"].string.nonEmpty ?? "Attachment".localized, systemImage: "paperclip") } }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }.font(.subheadline)
    }
    func download() async {
        do {
            let data: Data
            if let encoded = item["base64"].string.split(separator: ",", maxSplits: 1).last, let d = Data(base64Encoded: String(encoded)) { data = d }
            else if !item["path"].string.isEmpty { data = try await model.api.perform(model.api.request(model.prefix + "/container/fs/download", query: ["path": item["path"].string])) }
            else if let url = URL(string: item["url"].string), ["https", "http"].contains(url.scheme ?? "") { let (d, response) = try await URLSession.shared.data(from: url); guard let h = response as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { throw ClientError.invalidResponse }; data = d }
            else { throw ClientError.message("This attachment has no downloadable content.".localized) }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent((item["name"].string as NSString).lastPathComponent.nonEmpty ?? "attachment")
            try data.write(to: url, options: .atomic); downloaded = url
        } catch { self.error = error.localizedDescription }
    }
}
