import SwiftUI
import Observation

/// Per-launcher, never shared with a conversation window. The query is local presentation
/// state, not a request parameter or a key for the activity subscription.
@MainActor @Observable final class ChatDirectory {
    struct Scope: Hashable, Identifiable {
        var id: Self { self }
        let connectionID: UUID
        let accountID: String?
        let clientID: ObjectIdentifier
        let draftScope: String
        let botID: String

        @MainActor init?(_ store: AppStore) {
            guard let api = store.api, !api.signedOut, let id = store.selectedBot?.id.nonEmpty else { return nil }
            connectionID = store.connectionID
            accountID = store.activeAccountID
            clientID = ObjectIdentifier(api)
            draftScope = api.draftScope
            botID = id
        }
    }

    enum Footer: Equatable {
        case loading, failed(older: Bool), empty, more(noMatches: Bool), noMatches, none
    }
    private enum Phase: Equatable {
        case idle, loading, failed(cursor: String?), loaded
    }
    typealias Read = @MainActor (APIClient, String, [String: String]) async throws -> JSONValue
    private let read: Read
    private(set) var scope: Scope?
    private(set) var sessions: [Record] = []
    private(set) var nextCursor: String?
    private(set) var activity = ConversationActivity()
    var query = ""
    var mutationError: String?
    private var phase = Phase.idle
    private var loadedOlder = false
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var requestID = UUID()

    init(read: @escaping Read = { api, path, parameters in try await api.call(path, query: parameters) }) {
        self.read = read
    }

    var listing: (matches: [Record], footer: Footer) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = term.isEmpty ? sessions : sessions.filter {
            $0.value["title"].string.localizedCaseInsensitiveContains(term)
        }
        let footer: Footer
        switch phase {
        case .idle, .loading: footer = .loading
        case .failed(let cursor): footer = .failed(older: cursor != nil)
        case .loaded:
            if nextCursor != nil { footer = .more(noMatches: matches.isEmpty && !term.isEmpty) }
            else if !matches.isEmpty { footer = .none }
            else { footer = term.isEmpty ? .empty : .noMatches }
        }
        return (matches, footer)
    }

    /// Reappearing after a push is not a refresh. A → B → A still invalidates A's old reads.
    func activate(in store: AppStore) async {
        guard !Task.isCancelled else { return }
        let current = Scope(store)
        if scope != current {
            generation = UUID()
            refreshQueued = false
            scope = current
            activity = ConversationActivity()
            sessions = []; nextCursor = nil; loadedOlder = false
            query = ""; mutationError = nil; phase = .idle
        }
        if phase == .idle { await load(cursor: nil, in: store) }
    }

    func loadOlder(in store: AppStore) async {
        guard phase == .loaded, let nextCursor else { return }
        await load(cursor: nextCursor, in: store)
    }

    func retry(in store: AppStore) async {
        guard case .failed(let cursor) = phase else { return }
        await load(cursor: cursor, in: store)
    }

    func refresh(in store: AppStore) async {
        guard !Task.isCancelled, scope != nil, scope == Scope(store) else { return }
        if phase == .loading { refreshQueued = true; return }
        await load(cursor: nil, in: store)
    }

    private func load(cursor: String?, in store: AppStore) async {
        guard phase != .loading, !Task.isCancelled, let scope, scope == Scope(store), let api = store.api else { return }
        let previous = phase
        let generation = generation
        let request = UUID()
        requestID = request
        phase = .loading
        #if os(macOS)
        var parameters = ["limit": "100"]
        #else
        var parameters = ["types": "chat,discuss,acp_agent,schedule", "limit": "50"]
        #endif
        parameters["cursor"] = cursor
        @MainActor func isCurrent() -> Bool {
            self.generation == generation && requestID == request && store.api === api && Scope(store) == scope
        }
        do {
            let value = try await read(api, "/bots/\(scope.botID.pathComponent)/sessions", parameters)
            guard isCurrent() else { return }
            try Task.checkCancellation()
            // Support both legacy arrays and paged responses. An error object isn't an empty inbox.
            let collections = [value, value["items"], value["sessions"], value["results"], value["data"]]
            guard collections.contains(where: { if case .array = $0 { return true }; return false }) else {
                throw ClientError.invalidResponse
            }
            let incoming = value.items.map(Record.init)
            guard incoming.allSatisfy({ !$0.value["id"].string.isEmpty && ($0.value["bot_id"].string.nonEmpty ?? scope.botID) == scope.botID }) else {
                throw ClientError.invalidResponse
            }
            var seen: Set<String> = []
            if cursor != nil {
                seen = Set(sessions.map(\.id))
                sessions.append(contentsOf: incoming.filter { seen.insert($0.id).inserted })
                loadedOlder = true
            } else {
                // Reuse an older boundary only when the refreshed head still joins it.
                // Otherwise the head's next cursor is the only path across the gap.
                let existing = Set(sessions.map(\.id))
                let joins = incoming.contains { existing.contains($0.id) }
                let retained = loadedOlder && joins && value["next_cursor"].string.nonEmpty != nil ? sessions : []
                sessions = (incoming + retained).filter { seen.insert($0.id).inserted }
                if retained.isEmpty { loadedOlder = false }
            }
            if cursor != nil || !loadedOlder { nextCursor = value["next_cursor"].string.nonEmpty }
            phase = .loaded
        } catch {
            guard isCurrent() else { return }
            phase = Task.isCancelled ? previous : .failed(cursor: cursor)
        }
        if refreshQueued, isCurrent(), !Task.isCancelled {
            refreshQueued = false
            await load(cursor: nil, in: store)
        }
    }

    /// Apply confirmed edits to the loaded page set and the originating window only.
    /// A nil title denotes a confirmed deletion, never a failed or cancelled rename.
    func update(_ item: Record, title: String?, in store: AppStore, windowID: String?) async -> Bool {
        guard let scope, scope == Scope(store), let api = store.api, sessions.contains(item) else { return false }
        let generation = generation
        let path = "/bots/\(scope.botID.pathComponent)/sessions/\(item.id.pathComponent)"
        do {
            let body: JSONValue? = title.map { ["title": .string($0)] }
            _ = try await api.call(path, method: title == nil ? "DELETE" : "PATCH", body: body)
        } catch {
            if self.generation == generation, store.api === api, scope == Scope(store), !Task.isCancelled {
                mutationError = error.localizedDescription
            }
            return false
        }
        guard self.generation == generation, store.api === api, scope == Scope(store) else { return false }
        // Don't let a read started before the edit restore a deleted or renamed row.
        requestID = UUID()
        if phase == .loading { phase = .loaded }
        mutationError = nil
        if let title {
            if let index = sessions.firstIndex(where: { $0.id == item.id }) { sessions[index].value["title"] = .string(title) }
        } else { sessions.removeAll { $0.id == item.id } }
        let workspace = store.chatWorkspace(for: scope.botID, windowID: windowID)
        func apply(_ conversation: inout ChatDestination?) {
            guard conversation?.botID == scope.botID, conversation?.sessionID == item.id else { return }
            if let title { conversation?.title = title } else { conversation = nil }
        }
        var snapshot = workspace.snapshot
        apply(&snapshot.conversation)
        for index in snapshot.panes.indices { apply(&snapshot.panes[index].conversation) }
        if snapshot != workspace.snapshot { workspace.snapshot = snapshot }
        return true
    }
}

/// One read-only subscription for the loaded IDs, independent of the filtered subset.
struct ChatDirectoryActivity: ViewModifier {
    let directory: ChatDirectory
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var phase
    private struct Subscription: Equatable {
        let scope: ChatDirectory.Scope?
        let ids: [String]
    }
    func body(content: Content) -> some View {
        let scope = ChatDirectory.Scope(store)
        let ids = phase != .background && directory.scope == scope ? directory.sessions.map(\.id) : []
        let activity = directory.activity
        content.task(id: Subscription(scope: scope, ids: ids)) {
            guard !Task.isCancelled, directory.activity === activity, scope == ChatDirectory.Scope(store) else { return }
            await activity.watch(api: store.api, botID: scope?.botID ?? "", sessionIDs: ids)
        }
    }
}

/// A stable, always-visible field: native editing and submit behavior without a
/// navigation drawer that dismisses the query when a result is pushed.
struct ChatTitleSearch: View {
    @Binding var query: String
    @FocusState private var focused: Bool
    #if os(macOS)
    private let target: CGFloat = 28
    private let fill = Color(nsColor: .controlBackgroundColor)
    #else
    private let target = Theme.controlSize
    private let fill = Theme.surface
    #endif

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            ZStack(alignment: .leading) {
                if query.isEmpty {
                    Text("Search chat titles".localized).foregroundStyle(Color.replySecondary)
                        .fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
                }
                TextField("", text: $query)
                    .textFieldStyle(.plain).focused($focused).autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .submitLabel(.search).onSubmit { focused = false }
                    .accessibilityLabel("Search chat titles".localized)
                    .accessibilityHint("Searches the titles of this agent’s loaded chats.".localized)
                    .accessibilityIdentifier("chatTitleSearch")
            }
            .frame(maxWidth: .infinity, minHeight: target, alignment: .leading)
            .contentShape(Rectangle()).onTapGesture { focused = true }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: target, height: target).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search".localized).accessibilityIdentifier("clearChatSearch")
                #if os(macOS)
                .help("Clear search".localized)
                #else
                .spatialHoverEffect()
                #endif
            }
        }
        .padding(.leading, 10).padding(.trailing, query.isEmpty ? 10 : 0)
        #if os(macOS)
        .background(fill, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(focused ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: focused ? 2 : 0.5))
        #elseif os(visionOS)
        .background(fill, in: Capsule())
        #else
        .background { RoundedRectangle(cornerRadius: 11).fill(fill).padding(.vertical, 3) }
        #endif
    }
}

struct ChatDirectoryRow: View {
    let session: Record
    let working: Bool
    var sidebar = false
    var selected = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var appearance
    @Environment(\.colorSchemeContrast) private var contrast
    #if os(macOS)
    private let accent = Color.accentColor
    private let titleFont = Font.body.weight(.semibold)
    private let metadataFont = Font.system(size: 11)
    private let verticalInset: CGFloat = 6
    #else
    @Environment(\.appAccent) private var accent
    private var titleFont: Font { sidebar ? .subheadline.weight(.semibold) : .body.weight(.semibold) }
    private var metadataFont: Font { .footnote }
    private var verticalInset: CGFloat { sidebar ? 8 : 12 }
    #endif
    private var secondary: AnyShapeStyle {
        // A concrete Color.primary remains black even in a blue selection.
        // Match the title’s inherited style for both focused and inactive rows.
        if (sidebar && selected) || contrast == .increased { return AnyShapeStyle(HierarchicalShapeStyle.primary) }
        #if os(iOS)
        return AnyShapeStyle(appearance == .dark ? Color(red: 0.77, green: 0.77, blue: 0.81) : Color(red: 0.36, green: 0.36, blue: 0.40))
        #else
        return AnyShapeStyle(Color.secondary)
        #endif
    }
    private var runtime: ChatAgentType { .session(session.value) }
    private var scheduled: Bool { session.value["session_mode"] == "schedule" || session.value["type"] == "schedule" }

    static func timestamp(_ raw: String) -> String? {
        guard let date = raw.wireDate else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) {
            let format = DateFormatter()
            format.doesRelativeDateFormatting = true
            format.dateStyle = .medium
            return format.string(from: date)
        }
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.year().month(.abbreviated).day())
    }

    var body: some View {
        let date = Self.timestamp(session.value["updated_at"].string)
        let spoken: [String?] = [session.title, date, runtime.title, scheduled ? "Schedule".localized : nil, working ? "Working…".localized : nil]
        VStack(alignment: .leading, spacing: 4) {
            if let date {
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            title.frame(minWidth: 160, idealWidth: 160, maxWidth: .infinity, alignment: .leading)
                            Text(date).font(metadataFont).monospacedDigit().foregroundStyle(secondary).fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        title
                        Text(date).font(metadataFont).monospacedDigit().foregroundStyle(secondary)
                    }
                }
            } else { title }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { details; activity }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) { details }
                    activity
                }
                VStack(alignment: .leading, spacing: 4) { details; activity }
            }
            .font(metadataFont).foregroundStyle(secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, verticalInset)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken.compactMap { $0 }.joined(separator: ", "))
    }

    private var title: some View {
        Text(session.title).font(titleFont).foregroundStyle(.primary)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2).truncationMode(.tail)
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var details: some View {
        #if os(macOS)
        Text(runtime.title)
        #else
        ChatAgentIndicator(type: runtime)
        #endif
        if scheduled {
            HStack(spacing: 4) {
                Image(systemName: "clock").accessibilityHidden(true)
                Text("Schedule".localized)
            }
        }
    }
    @ViewBuilder private var activity: some View {
        if working {
            HStack(spacing: 5) {
                ProgressView().controlSize(.small).tint(sidebar && selected ? Color.primary : accent).accessibilityHidden(true)
                Text("Working…".localized).fontWeight(.medium).foregroundStyle(.primary)
            }.accessibilityIdentifier("conversationRunning_" + session.id)
        }
    }
}

struct ChatDirectoryFooter: View {
    let directory: ChatDirectory
    let state: ChatDirectory.Footer
    let hasRows: Bool
    let newChat: () -> Void
    @Environment(AppStore.self) private var store
    #if os(macOS)
    private let target: CGFloat = 28
    private let actionColor = Color.accentColor
    private let messageFont = Font.headline
    #else
    @Environment(\.appAccent) private var accent
    @Environment(\.colorScheme) private var appearance
    @Environment(\.colorSchemeContrast) private var contrast
    private var target: CGFloat { max(Theme.controlSize, hasRows ? 48 : 44) }
    private var actionColor: Color {
        #if os(visionOS)
        return .primary
        #else
        guard contrast != .increased, accent == Theme.accent(for: "system") || accent == .blue else { return .primary }
        return appearance == .dark ? Color(red: 0.40, green: 0.70, blue: 1) : Color(red: 0, green: 0.38, blue: 0.79)
        #endif
    }
    private let messageFont = Font.title3.weight(.semibold)
    #endif

    var body: some View {
        VStack(alignment: hasRows ? .leading : .center, spacing: 8) {
            switch state {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Loading…".localized).foregroundStyle(.secondary)
                }.frame(minHeight: target)
            case .failed(let older):
                Text((older ? "Couldn’t load older chats." : "Couldn’t load chats.").localized)
                let retry = (older ? "Retry loading older chats" : "Retry loading chats").localized
                action("Retry", help: retry) { Task { await directory.retry(in: store) } }
                    .accessibilityIdentifier(older ? "retryLoadingOlderChats" : "retryLoadingChats")
                    .accessibilityLabel(retry)
            case .empty:
                Text("No chats yet".localized)
                action("New chat", perform: newChat)
            case .more(let noMatches):
                if noMatches { Text("No matches yet".localized) }
                action("Load older chats") { Task { await directory.loadOlder(in: store) } }
                    .accessibilityIdentifier("loadOlderChats")
            case .noMatches:
                Text("No matching titles".localized)
                action("Clear search") { directory.query = "" }
            case .none: EmptyView()
            }
        }
        .font(hasRows ? .body : messageFont)
        .multilineTextAlignment(hasRows ? .leading : .center)
        .frame(maxWidth: .infinity, alignment: hasRows ? .leading : .center)
        .padding(.top, hasRows ? 0 : 20)
    }

    private func action(_ label: String, help: String? = nil, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(label.localized).font(.body.weight(.medium)).foregroundStyle(actionColor)
                .frame(minHeight: target).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help(help ?? label.localized)
        #else
        .spatialHoverEffect()
        #endif
    }
}
