import SwiftUI
import AppKit

@main struct HomemMacApp: App {
    @State private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup("Homem", id: "workspace") {
            MacRoot().environment(store)
                .frame(minWidth: 820, minHeight: 540)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unifiedCompact)
        .commands { MacWorkspaceCommands() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.refreshSyncedAccounts() }
        }
        WindowGroup("Workspace", id: "workspace-tool", for: WorkspaceWindowRoute.self) { $route in
            MacDetachedWindow(route: route).environment(store)
                .frame(minWidth: 420, minHeight: 320)
        }
        .defaultSize(width: 900, height: 660)
        .windowToolbarStyle(.unifiedCompact)
        Settings { MacAccountSettings().environment(store).frame(width: 520, height: 380) }
    }
}

/// Metrics used by the shared, persisted split layout. Mac panes use system dividers.
enum Theme {
    static let minimumPaneWidth: CGFloat = 320
    static let paneGap: CGFloat = 1
}

struct MacWindowActions {
    var newChat: () -> Void
    var openTool: (ChatWorkspaceTool) -> Void
    var split: (ChatWorkspaceTool) -> Void
    var canCreateChat = true
}
private struct MacWindowActionsKey: FocusedValueKey { typealias Value = MacWindowActions }
extension FocusedValues {
    var macWorkspace: MacWindowActions? {
        get { self[MacWindowActionsKey.self] }
        set { self[MacWindowActionsKey.self] = newValue }
    }
}
struct MacWorkspaceCommands: Commands {
    @FocusedValue(\.macWorkspace) private var actions
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New chat".localized) { actions?.newChat() }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(actions?.canCreateChat != true)
        }
        CommandMenu("Workspace") {
            ForEach(ChatWorkspaceTool.allCases) { tool in
                Button("Open \(tool.title) in New Window") { actions?.openTool(tool) }
                    .keyboardShortcut(key(tool), modifiers: [.command, .shift]).disabled(actions == nil)
            }
            Divider()
            ForEach(ChatWorkspaceTool.allCases) { tool in
                Button("Split with \(tool.title)") { actions?.split(tool) }.disabled(actions == nil)
            }
        }
    }
    private func key(_ tool: ChatWorkspaceTool) -> KeyEquivalent {
        switch tool { case .chat: "c"; case .files: "f"; case .terminal: "t"; case .desktop: "d" }
    }
}

struct MacRoot: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        Group {
            if let api = store.api {
                MacWorkspace(api: api).id(store.connectionID)
            } else { MacLogin() }
        }
        .task(id: store.connectionID) { if store.api != nil { await store.reload() } }
        .task {
            while !Task.isCancelled {
                store.refreshSyncedAccounts()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }
}

struct MacWorkspace: View {
    let api: APIClient
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var directory = ChatDirectory()
    @State private var section = "chats"
    @State private var error: String?
    @State private var creation: ChatDirectory.Scope?
    @State private var rename: Record?
    @State private var newTitle = ""
    @State private var delete: Record?
    @SceneStorage("nativeWindowID") private var windowID = UUID().uuidString
    private var scope: ChatDirectory.Scope? { ChatDirectory.Scope(store) }
    private var botID: String { store.selectedBot?.id ?? "" }
    private var workspace: AgentWorkspaceState { store.chatWorkspace(for: botID, windowID: windowID) }
    private var conversation: ChatDestination? { workspace.snapshot.conversation }

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            Group {
                if section == "agents" { MacAgents(api: api) }
                else if section == "library", !botID.isEmpty { MacLibrary(api: api, botID: botID) }
                else if !botID.isEmpty { MacWorkspaceDetail(workspace: workspace, api: api, botID: botID, newChat: { creation = scope }).id(scope) }
                else { ContentUnavailableView("No agents", systemImage: "person.2", description: Text("Create an agent on your Memoh server to get started.")) }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .navigationTitle(conversation?.title ?? (section == "chats" ? "Chats".localized : store.selectedBot?.title ?? "Homem"))
        .navigationSubtitle(store.workspaceName)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Menu {
                    Picker("Agent".localized, selection: Binding(get: { botID }, set: { store.selectedBotID = $0; section = "chats" })) {
                        ForEach(store.bots) { bot in Text(bot.title).tag(bot.id) }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing: 6) {
                        MacAvatar(name: store.selectedBot?.title ?? "Agent".localized, size: 22)
                        Text(store.selectedBot?.title ?? "Choose an agent".localized).lineLimit(1)
                    }.frame(minHeight: 28)
                }
                .disabled(store.bots.isEmpty)
                .help("Choose agent".localized)
                .accessibilityLabel("Choose agent".localized)
                .accessibilityValue(store.selectedBot?.title ?? "No agent selected".localized)
                .accessibilityIdentifier("agentPickerMenu")
            }
            ToolbarItemGroup {
                Button { creation = scope } label: { Image(systemName: "square.and.pencil") }
                    .help("New chat".localized).accessibilityLabel("New chat".localized)
                    .accessibilityIdentifier("newConversation").disabled(scope == nil)
                Menu {
                    ForEach(ChatWorkspaceTool.allCases) { tool in Button("Split with \(tool.title)", systemImage: tool.symbol) { split(tool) } }
                    Divider()
                    Picker("Arrangement", selection: Binding(get: { workspace.snapshot.arrangement }, set: { workspace.snapshot.arrangement = $0 })) {
                        Text("Side by side").tag(WorkspaceArrangement.columns)
                        Text("Stacked").tag(WorkspaceArrangement.rows)
                    }
                } label: { Image(systemName: "rectangle.split.2x1") }.help("Split workspace")
                Menu {
                    ForEach(ChatWorkspaceTool.allCases) { tool in Button("\(tool.title) Window", systemImage: tool.symbol) { open(tool) } }
                } label: { Image(systemName: "macwindow.badge.plus") }.help("Open a separate window")
            }
        }
        .focusedSceneValue(\.macWorkspace, MacWindowActions(newChat: { creation = scope }, openTool: open, split: split, canCreateChat: scope != nil))
        .onChange(of: scope) { _, current in
            if creation != current { creation = nil }
        }
        .sheet(item: $creation) { origin in
            MacNewConversation(api: api, botID: origin.botID, botName: store.bots.first(where: { $0.id == origin.botID })?.title ?? "Agent".localized) { destination in
                guard store.api === api, origin == scope, destination.botID == origin.botID, directory.scope == origin else { return }
                workspace.snapshot.conversation = destination
                section = "chats"
                Task { await directory.refresh(in: store) }
            }
        }
        .alert("Rename conversation".localized, isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { item in
            TextField("Title".localized, text: $newTitle)
            Button("Cancel".localized, role: .cancel) { rename = nil }
            Button("Save".localized) { update(item, title: newTitle) }
        }
        .alert("Delete conversation?".localized, isPresented: Binding(get: { delete != nil }, set: { if !$0 { delete = nil } }), presenting: delete) { item in
            Button("Cancel".localized, role: .cancel) { delete = nil }
            Button("Delete".localized, role: .destructive) { update(item, title: nil) }
        } message: { item in
            Text(AppLocalization.format("“%@” will be permanently deleted.", item.title))
        }
        .modifier(ChatDirectoryActivity(directory: directory))
        .task(id: scope) {
            guard !Task.isCancelled, store.api === api else { return }
            if directory.scope != scope { rename = nil; delete = nil; newTitle = ""; error = nil }
            await directory.activate(in: store)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            if let scope, scope == directory.scope {
                ChatTitleSearch(query: $directory.query).padding(12)
            }
            List(selection: Binding<String?>(get: {
                section == "chats" ? conversation.map { "session|" + $0.sessionID } ?? "chats" : section
            }, set: { value in
                guard let value else { return }
                if value.hasPrefix("session|") {
                    guard directory.scope == scope, let session = directory.sessions.first(where: { "session|" + $0.id == value }) else { return }
                    workspace.snapshot.conversation = route(session)
                    section = "chats"
                } else { section = value }
            })) {
                Section {
                    Label("Chats".localized, systemImage: "bubble.left.and.bubble.right").tag("chats")
                    Label("Agents".localized, systemImage: "person.2").tag("agents")
                    Label("Library".localized, systemImage: "books.vertical").tag("library")
                }
                Section("Recent Conversations") {
                    if let error = error ?? store.error { Text(error).font(.caption).foregroundStyle(.red) }
                    if let scope, scope == directory.scope {
                        if let error = directory.mutationError { Text(error).font(.caption).foregroundStyle(.red) }
                        let listing = directory.listing
                        ForEach(listing.matches) { session in
                            ChatDirectoryRow(session: session, working: directory.activity.running.contains(session.id))
                                .tag("session|" + session.id)
                                .accessibilityIdentifier("conversation_" + session.id)
                                .help(session.title)
                                .contextMenu {
                                    Button("Open in new window".localized) {
                                        if self.scope == scope { openConversation(route(session)) }
                                    }
                                    Button("Open in Split") {
                                        if self.scope == scope { workspace.snapshot.panes.append(WorkspacePane(tool: .chat, botID: botID, conversation: route(session))) }
                                    }
                                    Button("Rename".localized, systemImage: "pencil") { newTitle = session.title; rename = session }
                                    Button("Delete".localized, systemImage: "trash", role: .destructive) { delete = session }
                                }
                        }
                        if listing.footer != .none {
                            ChatDirectoryFooter(directory: directory, state: listing.footer, hasRows: !listing.matches.isEmpty) {
                                creation = scope
                            }
                        }
                    } else if store.loading || scope != nil {
                        ChatDirectoryFooter(directory: directory, state: .loading, hasRows: false) {}
                    }
                }
            }.listStyle(.sidebar)
            Divider()
            Menu {
                ForEach(store.savedAccounts) { account in
                    Button(account.name) { Task { do { try await store.switchAccount(account) } catch { self.error = error.localizedDescription } } }
                }
                if !store.workspaces.isEmpty {
                    Divider()
                    ForEach(Array(store.workspaces.enumerated()), id: \.offset) { _, team in
                        Button(team.text("name", "slug")) { Task { do { try await store.switchWorkspace(team) } catch { self.error = error.localizedDescription } } }
                    }
                }
                Divider()
                Button("Accounts & Settings…") { openSettings() }
            } label: {
                Text(store.accountName)
            }.menuStyle(.borderlessButton).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(12)
                .accessibilityLabel("Account".localized).accessibilityValue(store.accountName)
                .accessibilityIdentifier("workspacePicker").help("Workspace".localized)
        }
    }
    private func route(_ record: Record) -> ChatDestination {
        ChatDestination(botID: botID, sessionID: record.id, title: record.title, botName: store.selectedBot?.title ?? "Agent".localized)
    }
    private func update(_ item: Record, title: String?) {
        Task { [scope] in
            guard scope == directory.scope else { return }
            _ = await directory.update(item, title: title, in: store, windowID: windowID)
        }
    }
    private func split(_ tool: ChatWorkspaceTool) {
        workspace.snapshot.panes.append(WorkspacePane(tool: tool, botID: botID, conversation: tool == .chat ? conversation : nil))
    }
    private func open(_ tool: ChatWorkspaceTool) {
        if let route = store.workspaceWindowRoute(botID: botID, tool: tool, conversation: tool == .chat ? conversation : nil) {
            openWindow(id: "workspace-tool", value: route)
        }
    }
    private func openConversation(_ destination: ChatDestination) {
        if let route = store.chatWindowRoute(for: destination) { openWindow(id: "workspace-tool", value: route) }
    }
}

struct MacWorkspaceDetail: View {
    @Bindable var workspace: AgentWorkspaceState
    let api: APIClient
    let botID: String
    let newChat: () -> Void
    var body: some View {
        Group {
            if workspace.snapshot.arrangement == .rows {
                VSplitView { panes }
            } else { HSplitView { panes } }
        }
    }
    @ViewBuilder private var panes: some View {
        MacPane(api: api, botID: botID, tool: .chat, conversation: workspace.snapshot.conversation, newChat: newChat)
            .frame(minWidth: 320, idealWidth: 520, maxWidth: .infinity, minHeight: 220)
            .background(MacSplitBalance(count: 1 + workspace.snapshot.panes.count))
        ForEach($workspace.snapshot.panes) { $pane in
            MacPane(api: api, botID: pane.botID.nonEmpty ?? botID, tool: pane.tool, conversation: pane.conversation, directory: pane.directory, newChat: newChat,
                    close: { workspace.snapshot.remove(pane.id) })
                .frame(minWidth: 300, idealWidth: 520, maxWidth: .infinity, minHeight: 220)
        }
    }
}

struct MacPane: View {
    let api: APIClient
    let botID: String
    let tool: ChatWorkspaceTool
    var conversation: ChatDestination?
    var directory = "/data"
    var newChat: () -> Void = {}
    var close: (() -> Void)?
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(conversation?.title ?? tool.title, systemImage: tool.symbol).lineLimit(1)
                Spacer()
                if let close { Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain).help("Close pane") }
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).frame(height: 34).background(.bar)
            Divider()
            Group {
                switch tool {
                case .chat:
                    if let conversation { MacChat(api: api, destination: conversation).id(conversation.sessionID) }
                    else {
                        VStack(spacing: 16) {
                            MacAvatar(name: "Homem", size: 52)
                            Text("Choose a conversation".localized).font(.title2.weight(.semibold))
                            Text("Choose a conversation or start a new one.".localized).foregroundStyle(.secondary)
                            Button("New chat".localized, action: newChat).buttonStyle(.borderedProminent)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .files: MacFiles(api: api, botID: botID, initialPath: directory)
                case .terminal: MacTerminal(api: api, botID: botID)
                case .desktop: MacDesktop(api: api, botID: botID)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct MacDetachedWindow: View {
    var route: WorkspaceWindowRoute?
    @Environment(AppStore.self) private var launcher
    @Environment(\.openWindow) private var openWindow
    @State private var store: AppStore?
    @State private var error: String?
    @State private var newChat = false
    @State private var conversation: ChatDestination?
    @State private var panes: [WorkspacePane] = []
    var body: some View {
        Group {
            if let route, let store, let api = store.api, !api.signedOut, route.belongs(to: api) {
                HSplitView {
                    MacPane(api: api, botID: route.botID, tool: route.tool, conversation: conversation ?? route.conversation, directory: route.directory, newChat: { newChat = true }).frame(minWidth: 320, idealWidth: 520, maxWidth: .infinity)
                    ForEach(panes) { pane in
                        MacPane(api: api, botID: pane.botID, tool: pane.tool, conversation: pane.conversation, newChat: { newChat = true }, close: { panes.removeAll { $0.id == pane.id } }).frame(minWidth: 300, idealWidth: 520, maxWidth: .infinity)
                    }
                }
                    .environment(store)
                    .navigationTitle("\(route.tool.title) · \(store.bots.first { $0.id == route.botID }?.title ?? "Homem")")
                    .navigationSubtitle(store.accountName)
                    .focusedSceneValue(\.macWorkspace, MacWindowActions(newChat: { newChat = true }, openTool: { tool in
                        if let next = store.workspaceWindowRoute(botID: route.botID, tool: tool, conversation: tool == .chat ? conversation ?? route.conversation : nil) { openWindow(id: "workspace-tool", value: next) }
                    }, split: { tool in
                        panes.append(WorkspacePane(tool: tool, botID: route.botID, conversation: tool == .chat ? conversation ?? route.conversation : nil))
                    }))
                    .sheet(isPresented: $newChat) {
                        MacNewConversation(api: api, botID: route.botID, botName: store.bots.first { $0.id == route.botID }?.title ?? "Agent") { conversation = $0 }
                    }
            } else if let error { ContentUnavailableView("Workspace unavailable", systemImage: "lock", description: Text(error)) }
            else { ProgressView() }
        }
        .task(id: route) {
            guard let route else { error = "Open a tool from the Workspace menu."; return }
            do {
                store = try launcher.windowStore(for: route)
                if store == nil { error = "Sign in to this account again in Homem." }
                else { await store?.reload() }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct MacAvatar: View {
    var name: String
    var size: CGFloat = 30
    var body: some View {
        Text(name.prefix(1).uppercased()).font(.system(size: size * 0.43, weight: .semibold))
            .frame(width: size, height: size).foregroundStyle(.white)
            .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: size * 0.3))
            .accessibilityHidden(true)
    }
}

/// Set an even starting position when a pane is added; AppKit retains subsequent
/// divider drags and resizing. This avoids a Table's intrinsic width squeezing chat.
private struct MacSplitBalance: NSViewRepresentable {
    let count: Int
    func makeNSView(context: Context) -> BalanceView { BalanceView() }
    func updateNSView(_ view: BalanceView, context: Context) { view.configure(count: count) }
    final class BalanceView: NSView {
        private var count = 1
        private var applied = 0
        func configure(count: Int) {
            guard self.count != count else { return }
            self.count = count; applied = 0; schedule()
        }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); schedule() }
        private func schedule() {
            guard count > 1 else { return }
            DispatchQueue.main.async { [weak self] in self?.balance(attempt: 0) }
        }
        private func balance(attempt: Int) {
            guard applied != count, count > 1, let content = window?.contentView else { return }
            let center = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: content)
            func find(_ view: NSView) -> NSSplitView? {
                if let split = view as? NSSplitView, split.arrangedSubviews.count == count,
                   let first = split.arrangedSubviews.first,
                   first.convert(first.bounds, to: content).contains(center) { return split }
                for child in view.subviews { if let split = find(child) { return split } }
                return nil
            }
            if let split = find(content), (split.isVertical ? split.bounds.width : split.bounds.height) > 0 {
                let pane = convert(bounds, to: split)
                let start = split.isVertical ? pane.minX : pane.minY
                let end = split.isVertical ? split.bounds.maxX : split.bounds.maxY
                let available = end - start
                for divider in 0..<(count - 1) { split.setPosition(start + available * CGFloat(divider + 1) / CGFloat(count), ofDividerAt: divider) }
                applied = count
            } else if attempt < 3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.balance(attempt: attempt + 1) }
            }
        }
    }
}
