import SwiftUI

private struct HomeChatVisibleKey: EnvironmentKey {
    static let defaultValue = true
}
private struct HomeSectionTitleKey: EnvironmentKey {
    static let defaultValue = ""
}
extension EnvironmentValues {
    var homeChatVisible: Bool {
        get { self[HomeChatVisibleKey.self] }
        set { self[HomeChatVisibleKey.self] = newValue }
    }
    var homeSectionTitle: String {
        get { self[HomeSectionTitleKey.self] }
        set { self[HomeSectionTitleKey.self] = newValue }
    }
}

enum HomeSection: String, CaseIterable, Identifiable {
    case chats, agents, library, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chats: "Chats"
        case .agents: "Agents"
        case .library: "Library"
        case .settings: "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right"
        case .agents: "square.grid.2x2"
        case .library: "books.vertical"
        case .settings: "slider.horizontal.3"
        }
    }
    var shortcut: KeyEquivalent {
        switch self {
        case .chats: "1"
        case .agents: "2"
        case .library: "3"
        case .settings: "4"
        }
    }
}

struct HomeShell: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var section = HomeSection.chats
    var body: some View {
        navigation
        .modifier(AdaptiveTabLayout())
        .task { await store.reload() }
        .onChange(of: scenePhase) { _, value in if value == .active { Task { await store.reload() } } }
        .alert("Sign in again".localized, isPresented: Binding(get: { store.api?.unauthorized == true }, set: { _ in })) {
            Button("Sign in".localized) { store.signOut() }
        } message: { Text("Your Memoh session has expired. Sign in to reconnect to your server.".localized) }
    }
    @ViewBuilder private var navigation: some View {
        #if targetEnvironment(macCatalyst)
        // One sidebar owns both app navigation and recent conversations. A second
        // global sidebar would leave too little room for chat in smaller windows.
        ConversationsView(macSection: $section)
        #else
        TabView {
            ConversationsView().environment(\.horizontalSizeClass, sizeClass).tabItem { Label("Chats".localized, systemImage: "bubble.left.and.bubble.right") }
            NavigationStack { AgentsView() }.environment(\.horizontalSizeClass, sizeClass).tabItem { Label("Agents".localized, systemImage: "square.grid.2x2") }
            NavigationStack { LibraryView() }.environment(\.horizontalSizeClass, sizeClass).tabItem { Label("Library".localized, systemImage: "books.vertical") }
            NavigationStack { SettingsView() }.environment(\.horizontalSizeClass, sizeClass).tabItem { Label("Settings".localized, systemImage: "slider.horizontal.3") }
        }
        // iOS 27.1 arranges the system bars for each Duo display and pose.
        // Preserve the established bottom-tab presentation on older systems.
        #endif
    }
}

private struct AdaptiveTabLayout: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        #if os(visionOS)
        content
        #elseif targetEnvironment(macCatalyst)
        content.environment(\.horizontalSizeClass, .regular)
        #elseif HOMEM_DUO_SDK
        if #available(iOS 27.1, *) { content }
        else { content.environment(\.horizontalSizeClass, .compact) }
        #else
        content.environment(\.horizontalSizeClass, .compact)
        #endif
    }
}

extension ToolbarContent {
    @ToolbarContentBuilder func adaptiveAvatarPlacement() -> some ToolbarContent {
        #if HOMEM_DUO_SDK
        if #available(iOS 27.1, *) { self.axisBehavior(.verticalPreferred) }
        else { self }
        #else
        self
        #endif
    }
}

/// Side toolbars need one centered avatar; a horizontal chevron squeezes it.
private struct AvatarToolbarLabel<Avatar: View>: View {
    var name: String? = nil
    @ViewBuilder var avatar: (CGFloat) -> Avatar

    @ViewBuilder var body: some View {
        #if HOMEM_DUO_SDK
        if #available(iOS 27.1, *) {
            AxisAwareAvatarToolbarLabel(avatar: avatar)
        } else { horizontal }
        #else
        horizontal
        #endif
    }

    private var horizontal: some View {
        HStack(spacing: 5) {
            avatar(Theme.toolbarAvatarSize)
            if let name { Text(name).font(.subheadline.weight(.semibold)).lineLimit(1) }
            Image(systemName: "chevron.down").font(.system(size: name == nil ? 9 : 10, weight: .bold)).foregroundStyle(.secondary)
        }.frame(minWidth: Theme.controlSize, minHeight: Theme.controlSize)
    }
}

#if HOMEM_DUO_SDK
@available(iOS 27.1, *)
private struct AxisAwareAvatarToolbarLabel<Avatar: View>: View {
    @Environment(\.toolbarVerticalEdge) private var verticalEdge
    @ViewBuilder var avatar: (CGFloat) -> Avatar

    var body: some View {
        HStack(spacing: 5) {
            avatar(verticalEdge == nil ? 28 : 32)
            if verticalEdge == nil {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
        }.frame(width: 44, height: 44)
    }
}
#endif

struct LibraryView: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppStore.self) private var store
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if let bot = store.selectedBot {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
                        shortcut("Memories", icon: "brain", spec: .memory(bot.id))
                        shortcut("Schedules", icon: "clock.arrow.circlepath", spec: .schedules(bot.id))
                    }
                    VStack(spacing: 0) {
                        resource("Skills", icon: "sparkles", spec: .skills(bot.id))
                        Divider().padding(.leading, 54)
                        resource("Installed apps", icon: "square.stack.3d.up", spec: .apps(bot.id))
                        Divider().padding(.leading, 54)
                        resource("Connected tools", icon: "point.3.connected.trianglepath.dotted", spec: .mcp(bot.id))
                    }.background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
                }
                NavigationLink { MarketplaceView() } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "storefront").font(.title2).foregroundStyle(accent)
                            .frame(width: 46, height: 46)
                            .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Supermarket".localized).font(.headline).foregroundStyle(.primary)
                            Text("Apps and skills".localized).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
                        .contentShape(RoundedRectangle(cornerRadius: 20))
                }.buttonStyle(.plain).accessibilityLabel("Supermarket".localized)
            }.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 24)
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
        }.background(Theme.canvas).navigationTitle("Library".localized)
            .toolbar {
                #if !targetEnvironment(macCatalyst)
                ToolbarItem(placement: .topBarLeading) { WorkspacePickerMenu() }.adaptiveAvatarPlacement()
                #endif
                ToolbarItem(placement: .topBarTrailing) {
                    AgentPickerMenu(selection: Binding(get: { store.selectedBot?.id ?? "" }, set: { store.selectedBotID = $0 }))
                }.adaptiveAvatarPlacement()
            }
    }
    private func shortcut(_ title: String, icon: String, spec: ResourceSpec) -> some View {
        NavigationLink { ResourceListView(spec: spec) } label: {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: icon).font(.system(size: 26, weight: .regular)).foregroundStyle(accent)
                    .frame(height: 30).accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline) {
                    Text(title.localized).font(.headline).foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
                .contentShape(RoundedRectangle(cornerRadius: 20))
        }.buttonStyle(.plain).accessibilityLabel(title.localized)
    }
    private func resource(_ title: String, icon: String, spec: ResourceSpec) -> some View {
        NavigationLink { ResourceListView(spec: spec) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 19)).foregroundStyle(accent).frame(width: 26).accessibilityHidden(true)
                Text(title.localized).font(.body).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }.padding(.horizontal, 16).padding(.vertical, 17).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title.localized)
    }
}

struct BotPicker: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        HStack {
            Text("Agent".localized)
            Spacer()
            Text(store.selectedBot?.title ?? "Choose an agent".localized).foregroundStyle(.secondary)
            AgentPickerMenu(selection: Binding(get: { store.selectedBot?.id ?? "" }, set: { store.selectedBotID = $0 }))
        }
    }
}

/// A toolbar-anchored dropdown keeps real avatars visible in every option.
struct AgentPickerMenu: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appAccent) private var accent
    @Binding var selection: String
    var showsName = false
    @State private var presented = false
    private var selected: Record? { store.bots.first { $0.id == selection } }

    @State private var menuImages: [String: UIImage] = [:]
    var body: some View {
        #if targetEnvironment(macCatalyst)
        Menu {
            Picker("Agent".localized, selection: $selection) {
                ForEach(store.bots) { bot in
                    Label {
                        Text(bot.title)
                    } icon: {
                        if let image = menuImages[bot.id] { Image(uiImage: image).renderingMode(.original) }
                        else { Image(systemName: "person.crop.square") }
                    }.tag(bot.id)
                }
            }.pickerStyle(.inline)
        } label: {
            Label {
                Text(selected?.title ?? "Agent".localized)
            } icon: {
                if let image = menuImages[selected?.id ?? ""] { Image(uiImage: image).renderingMode(.original) }
                else { Image(systemName: "person.crop.square") }
            }.labelStyle(.iconOnly)
        }
        .buttonStyle(.plain).spatialHoverEffect()
        .disabled(store.bots.isEmpty)
        .accessibilityLabel("Choose agent".localized)
        .accessibilityValue(selected?.title ?? "No agent selected")
        .accessibilityIdentifier("agentPickerMenu")
        .task(id: store.bots.map { $0.id + $0.value.avatarURL }.joined()) {
            for bot in store.bots {
                guard let url = AvatarSource.url(bot.value.avatarURL, baseURL: store.api?.baseURL) else { continue }
                let request = try? store.api?.avatarRequest(url)
                if let data = try? await AvatarImages.data(url, request: request), !Task.isCancelled {
                    if let image = AvatarImages.decode(data) {
                        // Native menus use the UIImage's intrinsic size, not SwiftUI's frame.
                        let size = CGSize(width: 22, height: 22)
                        menuImages[bot.id] = UIGraphicsImageRenderer(size: size).image { _ in
                            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 5).addClip()
                            let scale = max(size.width / image.size.width, size.height / image.size.height)
                            let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                            image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2, width: drawn.width, height: drawn.height))
                        }
                    }
                }
            }
        }
        #else
        Button { presented.toggle() } label: { pickerLabel }
        .buttonStyle(.plain).spatialHoverEffect()
        .disabled(store.bots.isEmpty)
        .accessibilityLabel("Choose agent".localized)
        .accessibilityValue(selected?.title ?? "No agent selected")
        .accessibilityIdentifier("agentPickerMenu")
        .popover(isPresented: $presented, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 0) {
                HStack { Eyebrow(text: "Agents"); Spacer(); Text("\(store.bots.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    .padding(.horizontal, 18).padding(.vertical, 16)
                Divider()
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(store.bots) { bot in
                            Button {
                                selection = bot.id
                                presented = false
                            } label: {
                                HStack(spacing: 12) {
                                    AgentAvatar(name: bot.title, avatarURL: bot.value.avatarURL, size: 40)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(bot.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                                        Text(bot.value["is_active"].bool ? "Active".localized : "Paused".localized).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 8)
                                    if bot.id == selection { Image(systemName: "checkmark").font(.subheadline.bold()).foregroundStyle(accent) }
                                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(bot.id == selection ? accent.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 14))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel(bot.title)
                                .accessibilityValue(bot.id == selection ? "Selected" : "")
                        }
                    }.padding(6)
                }.frame(maxHeight: 340)
            }.frame(width: 300).fixedSize(horizontal: false, vertical: true)
                .presentationCompactAdaptation(.popover)
        }
        #endif
    }
    private var pickerLabel: some View {
        AvatarToolbarLabel(name: showsName ? (selected?.title ?? "Choose an agent".localized) : nil) { size in
            AgentAvatar(name: selected?.title ?? "Agent", avatarURL: selected?.value.avatarURL ?? "", size: size)
        }
    }
}


extension AppStore {
    // Custom servers may supply no workspace. Match the account avatar and
    // the name in the switcher; retain the host to disambiguate duplicates.
    var pickerIdentity: String {
        guard workspace == .null, api?.isOfficial == false,
              let account = savedAccounts.first(where: { $0.id == activeAccountID }), !account.name.isEmpty else { return workspaceName }
        if savedAccounts.contains(where: { $0.id != account.id && $0.name == account.name && $0.host != account.host }) {
            return account.name + " · " + account.host
        }
        return account.name
    }
}

struct WorkspacePickerMenu: View {
    var showsName = false
    @Environment(AppStore.self) private var store
    @Environment(\.appAccent) private var accent
    @State private var presented = false
    @State private var accounts = false
    @State private var openAccountsAfterDismiss = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Button { presented.toggle() } label: {
            #if targetEnvironment(macCatalyst)
            Label("Workspace".localized, systemImage: "person.crop.circle").labelStyle(.iconOnly)
            #else
            AvatarToolbarLabel(name: showsName ? store.pickerIdentity : nil) { size in
                if busy { ProgressView().frame(width: size, height: size) }
                else if store.workspace != .null {
                    AgentAvatar(name: store.workspaceName, avatarURL: store.workspace.avatarURL, size: size)
                } else {
                    AgentAvatar(name: store.accountName, avatarURL: store.accountAvatarURL, size: size)
                }
            }
            #endif
        }
        .buttonStyle(.plain).spatialHoverEffect()
        .accessibilityLabel("Workspace".localized).accessibilityValue(store.pickerIdentity)
        .accessibilityIdentifier("workspacePicker")
        .disabled(busy)
        .popover(isPresented: $presented, attachmentAnchor: .rect(.bounds)) {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if !store.workspaces.isEmpty {
                            sectionTitle("Workspace")
                            ForEach(store.workspaces, id: \.self) { team in
                                let selected = team["team_id"].string == store.api?.officialSession?.teamID
                                Button {
                                    switchTo { try await store.switchWorkspace(team) }
                                } label: {
                                    HStack(spacing: 12) {
                                        AgentAvatar(name: team.text("name", "slug"), avatarURL: team.avatarURL, size: 36)
                                        Text(team.text("name", "slug")).font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary).lineLimit(2)
                                        Spacer(minLength: 8)
                                        selectionMark(selected)
                                    }.modifier(SwitcherRowStyle(selected: selected, accent: accent))
                                }.buttonStyle(.plain)
                                    .accessibilityValue(selected ? "Selected".localized : "")
                            }
                        }
                        if !store.savedAccounts.isEmpty {
                            if !store.workspaces.isEmpty { Divider().padding(.vertical, 8) }
                            sectionTitle("Accounts")
                            ForEach(store.savedAccounts) { account in
                                let selected = account.id == store.activeAccountID
                                Button {
                                    switchTo { try await store.switchAccount(account) }
                                } label: {
                                    HStack(spacing: 12) {
                                        SavedAccountAvatar(account: account)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(account.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                                            Text(account.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 8)
                                        selectionMark(selected)
                                    }.modifier(SwitcherRowStyle(selected: selected, accent: accent))
                                }.buttonStyle(.plain)
                                    .accessibilityValue(selected ? "Selected".localized : "")
                                    .accessibilityIdentifier("switchAccount_" + account.id)
                            }
                        }
                    }.padding(6)
                }.frame(maxHeight: 360)
                Divider()
                Button {
                    openAccountsAfterDismiss = true
                    presented = false
                } label: {
                    Label("Manage accounts".localized, systemImage: "person.crop.circle")
                        .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(accent)
                    .accessibilityIdentifier("manageAccounts")
            }.frame(width: 300).fixedSize(horizontal: false, vertical: true)
                .presentationCompactAdaptation(.popover)
                .onDisappear {
                    if openAccountsAfterDismiss {
                        openAccountsAfterDismiss = false
                        accounts = true
                    }
                }
        }
        .sheet(isPresented: $accounts) { AccountsView() }
        .alert("Workspace".localized, isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK".localized) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.localized).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
    }
    @ViewBuilder private func selectionMark(_ selected: Bool) -> some View {
        if selected { Image(systemName: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(accent) }
    }
    private func switchTo(_ action: @escaping @MainActor () async throws -> Void) {
        presented = false
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct SwitcherRowStyle: ViewModifier {
    let selected: Bool
    let accent: Color
    func body(content: Content) -> some View {
        content.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? accent.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
    }
}

struct AccountsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var add = false
    @State private var busy: String?
    @State private var error: String?
    @State private var removal: SavedAccount?
    var body: some View {
        Group {
            if add { ConnectionView(isAddingAccount: true, onCancel: { add = false }) }
            else { accountList.frame(idealWidth: 480, idealHeight: 420) }
        }.modifier(FittedAccountPresentation())
    }
    private var accountList: some View {
        NavigationStack {
            List {
                ForEach(store.savedAccounts) { account in
                    Button {
                        busy = account.id
                        Task {
                            defer { busy = nil }
                            do { try await store.switchAccount(account); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            SavedAccountAvatar(account: account)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(account.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                                Text(account.host).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if busy == account.id { ProgressView() }
                            else if account.id == store.activeAccountID { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }.padding(.vertical, 4)
                    }.disabled(busy != nil)
                        .accessibilityIdentifier("savedAccount_" + account.id)
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Remove account".localized, role: .destructive) { removal = account }
                        }
                        .contextMenu { Button("Remove account".localized, systemImage: "trash", role: .destructive) { removal = account } }
                }
                Button("Add account".localized, systemImage: "plus") { add = true }.accessibilityIdentifier("addAccount")
                Text("Saved sign-ins sync through iCloud Keychain when enabled on your devices.".localized)
                    .font(.footnote).foregroundStyle(.secondary)
                if let error { ErrorBanner(message: error) }
            }.navigationTitle("Accounts".localized).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done".localized) { dismiss() } } }
                .alert("Remove account?".localized, isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { account in
                    Button("Remove account".localized, role: .destructive) { store.removeAccount(account); removal = nil }
                    Button("Cancel".localized, role: .cancel) { removal = nil }
                } message: { account in Text(AppLocalization.format("Remove %@ from synced devices?", account.name)) }
        }
    }
}


private struct FittedAccountPresentation: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.presentationSizing(.fitted) }
        else { content }
    }
}

private struct SavedAccountAvatar: View {
    @Environment(AppStore.self) private var store
    let account: SavedAccount
    @State private var client: APIClient?
    var body: some View {
        Group {
            if let client { AgentAvatar(name: account.name, avatarURL: account.avatarURL, size: 36, imageAPI: client) }
            else { AgentAvatar(name: account.name, size: 36) }
        }.task(id: account.id) {
            client = (try? store.avatarClient(for: account)) ?? URL(string: account.server).map { APIClient(baseURL: $0) }
        }.onDisappear { client?.invalidate(); client = nil }
    }
}
