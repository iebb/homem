import SwiftUI

/// Only three distances affect the controls. A line of text must not make the
/// jump button flicker while scrolling or while the keyboard settles.
struct TranscriptViewport: Equatable {
    enum Edge { case end, nearby, away }
    let height: CGFloat
    let viewport: CGFloat
    let edge: Edge
    let distant: Bool

    init(height: CGFloat, viewport: CGFloat, gap: CGFloat) {
        self.height = height.rounded()
        self.viewport = viewport.rounded()
        distant = gap > 3 * viewport && height > viewport
        edge = height <= viewport + 1 || gap <= 4 ? .end : gap > 8 ? .away : .nearby
    }
}

/// A view-local policy: two panes viewing the same chat can follow independently.
/// No position, read receipts or new-reply state are written to the server.
struct TranscriptPosition {
    private(set) var following = true
    private(set) var moving = false
    private(set) var followRevision = 0
    private(set) var newReply = false
    private(set) var jumpRevision = 0
    private(set) var longJumpRevision = 0
    private var seekingEnd = false
    var showsJump: Bool { !following && last?.edge != .end }
    private var last: TranscriptViewport?
    private var known = Set<String>()

    mutating func movement(_ active: Bool) {
        guard moving != active else { return }
        moving = active
        if active { seekingEnd = false }
        if !active, following, last?.edge != .end { followRevision &+= 1 }
    }

    mutating func measure(_ view: TranscriptViewport, knownTurns: @autoclosure () -> Set<String>) {
        guard view.viewport > 0, view != last else { return }
        let resized = last?.height != view.height || last?.viewport != view.viewport
        last = view
        // As a distant jump materializes the last rows, LazyVStack updates its
        // estimates. Do not issue another scroll for each intermediate size.
        if seekingEnd && !moving && view.edge != .end { return }
        if view.edge == .end {
            seekingEnd = false
            // If dismissing the keyboard merely uncovers the last line, hide
            // the button without turning following on behind the reader’s back.
            if !following, moving || !resized { resume() }
        } else if following {
            // On 17/14 there is no scroll phase. A move away with stable
            // dimensions also covers keyboard, VoiceOver and trackpad scrolling.
            if view.edge == .away && (moving || !resized) {
                known = knownTurns()
                following = false
            } else if resized && !moving {
                followRevision &+= 1
            }
        }
    }

    mutating func observe(_ reply: LiveReply, after previous: LiveReply) {
        guard !following, !reply.id.isEmpty else { return }
        // A snapshot after reconnect (or a replaced epoch) is not a new answer.
        guard reply.epoch != nil, reply.epoch == previous.epoch, reply.snapshotRevision == previous.snapshotRevision,
              reply.sequence >= previous.sequence else {
            known.insert(reply.id)
            return
        }
        guard reply.hasText, reply.sequence > previous.sequence, known.insert(reply.id).inserted else { return }
        newReply = true
    }

    mutating func jump() {
        resume()
        jumpRevision = followRevision
        if last?.distant == true {
            longJumpRevision = jumpRevision
            seekingEnd = !moving
        }
    }

    mutating func resume() {
        seekingEnd = false
        following = true
        newReply = false
        known.removeAll()
        followRevision &+= 1
    }
}

struct LiveReply: Equatable {
    let epoch: String?
    let sequence: Double
    let snapshotRevision: Int
    let id: String
    let hasText: Bool

    @MainActor static func current(_ model: ChatModel) -> LiveReply {
        let runtime = model.runtime
        let connected = model.connection == "Connected" && !runtime.needsSnapshot
        return LiveReply(epoch: connected ? runtime.epoch.nonEmpty : nil, sequence: runtime.sequence, snapshotRevision: runtime.snapshotRevision,
                         id: runtime.run["turn_id"].string,
                         hasText: runtime.messages.contains { $0["type"] == "text" && !$0["content"].string.isEmpty })
    }
}

/// Keep the scroll view itself mounted across retries, stream changes and
/// additional pages. Only the contents change. The jump control gets its own
/// space outside the scroll view, above any queue, attachments or input controls.
struct TranscriptReader<Row: View>: View {
    let model: ChatModel
    let spacing: CGFloat
    let gutter: CGFloat
    let maxWidth: CGFloat
    @Binding var position: TranscriptPosition
    let compact: Bool
    @ViewBuilder let row: (JSONValue) -> Row

    @State private var topTurn: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var bottom: String { "transcript-end" }
    #if os(macOS)
    private var touchTarget: CGFloat { 28 }
    #else
    private var touchTarget: CGFloat { Theme.controlSize }
    #endif

    var body: some View {
        let turns = model.visibleTurns
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                trackedScroll(turns)
                // Keep a failed background refresh reachable without making someone
                // scroll past the entire conversation to retry or losing their draft.
                if !turns.isEmpty, model.historyFailure != nil {
                    if model.loadingRecent { loading.frame(minHeight: touchTarget) }
                    else { retry(older: false).padding(.horizontal, gutter) }
                }
                if let message = model.error {
                    Label(message.localized, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.primary)
                        .padding(.horizontal, gutter).padding(.vertical, 4)
                }
                if position.showsJump && !compact {
                    TranscriptJumpButton(position: $position, compact: false).padding(.horizontal, gutter)
                }
            }
            .onChange(of: LiveReply.current(model)) { old, next in position.observe(next, after: old) }
            .onChange(of: model.localSendRevision) { _, _ in position.resume() }
            .task(id: position.followRevision) {
                // Coalesce layout passes. Never run a previously requested scroll
                // after the reader has taken control or navigated away.
                guard position.followRevision != 0 else { return }
                await Task.yield()
                guard !Task.isCancelled, position.following, !position.moving else { return }
                let direct = position.longJumpRevision == position.followRevision
                if #available(iOS 18, macOS 15, visionOS 2, *), direct { return }
                let animate = !direct && !reduceMotion && position.jumpRevision == position.followRevision
                var transaction = Transaction(animation: animate ? .easeOut(duration: 0.20) : nil)
                transaction.disablesAnimations = !animate
                withTransaction(transaction) { proxy.scrollTo(bottom, anchor: .bottom) }
            }
        }
    }

    private func measure(_ viewport: TranscriptViewport, turns: [JSONValue]) {
        position.measure(viewport, knownTurns: Set(turns.compactMap { turn in
            turn["role"] == "assistant" ? turn["turn_id"].string.nonEmpty : nil
        }).union([model.runtime.run["turn_id"].string]))
    }

    @ViewBuilder private func trackedScroll(_ turns: [JSONValue]) -> some View {
        let transcript = ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if model.loadingEarlier {
                    loading.frame(minHeight: touchTarget).accessibilityIdentifier("earlierPageProgress")
                } else if model.earlierFailure != nil {
                    retry(older: true)
                } else if model.hasMore {
                    Button { Task { await model.loadHistory(older: true) } } label: {
                        Text("Load earlier messages".localized).font(.callout.weight(.medium))
                            .frame(minHeight: touchTarget).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("loadEarlierMessages")
                    .frame(maxWidth: .infinity)
                }
                if turns.isEmpty, model.historyFailure != nil, !model.loadingRecent { retry(older: false) }
                if turns.isEmpty, !model.active {
                    if model.loadingRecent || (!model.historyLoaded && model.historyFailure == nil) {
                        loading
                    } else if model.historyLoaded && model.historyFailure == nil {
                        ContentUnavailableView("What’s on your mind?".localized, systemImage: "sparkle",
                                               description: Text("Ask a question, share a file, or start with an idea.".localized))
                    }
                }
                ForEach(turns, id: \.chatTurnID) { turn in
                    row(turn)
                        .background {
                            if !position.following { TranscriptRowGeometry(id: turn.chatTurnID) }
                        }
                        .padding(.top, turn.chatTurnID == turns.first?.chatTurnID ? 0 : spacing)
                        .id(turn.chatTurnID)
                }
                // Do not introduce a second inter-turn space below the last answer.
                Color.clear.frame(height: 1).id(bottom).accessibilityHidden(true)
            }
            .scrollTargetLayout()
            .padding(.horizontal, gutter).padding(.top, 16)
            .frame(maxWidth: maxWidth).frame(maxWidth: .infinity)
            .coordinateSpace(name: TranscriptRowGeometry.space)
            .onGeometryChange(for: TranscriptViewport?.self) { geometry in
                if #available(iOS 18, macOS 15, visionOS 2, *) { return nil }
                guard let clip = geometry.bounds(of: .scrollView(axis: .vertical)) else { return nil }
                return TranscriptViewport(height: geometry.size.height, viewport: clip.height, gap: geometry.size.height - clip.maxY)
            } action: { if let view = $0 { measure(view, turns: turns) } }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .accessibilityIdentifier("chatTranscript")
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif

        if #available(iOS 18, macOS 15, visionOS 2, *) {
            transcript
                .modifier(TranscriptAnchor(following: position.following, moving: position.moving,
                                           longJumpRevision: position.longJumpRevision))
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onScrollPhaseChange { _, phase in
                    position.movement(phase == .interacting || phase == .decelerating)
                }
                .onScrollGeometryChange(for: TranscriptViewport.self) { geometry in
                    TranscriptViewport(height: geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom,
                                       viewport: geometry.containerSize.height,
                                       gap: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height)
                } action: { _, view in measure(view, turns: turns) }
        } else {
            // Before ScrollPosition, let SwiftUI retain the stable visible turn.
            transcript.scrollPosition(id: $topTurn, anchor: .top)
        }
    }

    private var loading: some View {
        ProgressView("Loading…".localized).font(.callout).frame(maxWidth: .infinity)
    }

    private func retry(older: Bool) -> some View {
        let name = (older ? "Retry loading earlier messages" : "Retry loading messages").localized
        let message = Label((older ? "Couldn’t load earlier messages." : "Couldn’t load messages.").localized,
                            systemImage: "exclamationmark.circle")
            .foregroundStyle(Color.replySecondary).font(.subheadline.weight(.medium))
        let action = Button { Task { await model.retryHistory(older: older) } } label: {
            Text("Retry".localized).font(.subheadline.weight(.semibold))
                .frame(minWidth: touchTarget, minHeight: touchTarget).contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .accessibilityIdentifier(older ? "retryLoadingEarlierMessages" : "retryLoadingMessages")
        #if os(macOS)
        .help(name)
        #endif
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { message; action }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 4) { message; action }.multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, !older && model.visibleTurns.isEmpty ? 44 : 0)
    }
}

/// The same control occupies a spare place beside the editor in short
/// split panes. It never overlaps an approval, the transcript or the keyboard.
struct TranscriptJumpButton: View {
    @Binding var position: TranscriptPosition
    let compact: Bool
    #if os(macOS)
    private var accent: Color { .accentColor }
    private let target: CGFloat = 28
    #else
    @Environment(\.appAccent) private var accent
    private let target = Theme.controlSize
    #endif
    @Environment(\.self) private var environment
    private var ink: Color {
        #if os(iOS)
        if accent == Theme.accent(for: "system") || accent == .blue {
            return environment.colorScheme == .dark ? Color(red: 0.40, green: 0.70, blue: 1) : Color(red: 0, green: 0.38, blue: 0.79)
        }
        #endif
        return accent
    }
    private var foreground: Color {
        let color = ink.resolve(in: environment)
        let luminance = 0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
        if position.newReply { return luminance > 0.179 ? .black : .white }
        #if os(iOS)
        if environment.colorSchemeContrast != .increased && (accent == Theme.accent(for: "system") || accent == .blue) { return ink }
        #endif
        return .primary
    }
    private var name: String { (position.newReply ? "New reply. Jump to latest." : "Jump to latest").localized }

    var body: some View {
        Button { position.jump() } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down").accessibilityHidden(true)
                if !compact {
                    Text((position.newReply ? "New reply" : "Jump to latest").localized)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.center)
                }
            }
            .font(compact ? .body.weight(.semibold) : .subheadline.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 0 : 14).padding(.vertical, compact ? 0 : 6)
            .frame(minWidth: compact ? target : nil, minHeight: compact ? target : min(target, 36))
            .background(position.newReply ? ink : Color.primary.opacity(0.06), in: Capsule())
            .frame(minWidth: target, minHeight: target)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityIdentifier("jumpToLatest")
        #if os(macOS)
        .help(name)
        #elseif os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}

/// The first surviving row can start above the viewport, e.g. a table halfway
/// through a long answer. Preserve that negative offset, not just the turn ID.
struct TranscriptMark: Equatable {
    let contentY: CGFloat
    let screenY: CGFloat
    let viewport: CGFloat

    static func correction(from old: [String: Self], to next: [String: Self]) -> CGFloat? {
        let candidates = old.filter { next[$0.key] != nil }
        guard let (id, before) = candidates.min(by: { $0.value.screenY < $1.value.screenY }),
              let after = next[id], abs(before.screenY - after.screenY) > 1,
              abs(before.contentY - after.contentY) > 1 || abs(before.viewport - after.viewport) > 1 else { return nil }
        return max(0, after.contentY - before.screenY)
    }
}

private struct TranscriptRows: PreferenceKey {
    static var defaultValue: [String: TranscriptMark] { [:] }
    static func reduce(value: inout [String: TranscriptMark], nextValue: () -> [String: TranscriptMark]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct TranscriptRowGeometry: View {
    static let space = "transcript-content"
    let id: String
    var body: some View {
        GeometryReader { geo in
            if let clip = geo.bounds(of: .scrollView(axis: .vertical)), clip.maxY > 0, clip.minY < geo.size.height {
                Color.clear.preference(key: TranscriptRows.self, value: [id: TranscriptMark(
                    contentY: geo.frame(in: .named(Self.space)).minY, screenY: -clip.minY, viewport: clip.height
                )])
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

@available(iOS 18, macOS 15, visionOS 2, *)
private struct TranscriptAnchor: ViewModifier {
    let following: Bool
    let moving: Bool
    let longJumpRevision: Int
    @State private var scroll = ScrollPosition(idType: String.self)
    @State private var visible: [String: TranscriptMark] = [:]
    func body(content: Content) -> some View {
        content
            .scrollPosition($scroll, anchor: .top)
            .onChange(of: longJumpRevision) { _, _ in
                guard following, !moving else { return }
                // Use the same controller as prepend correction. An edge target
                // survives the release of offscreen rows during a long jump.
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { scroll.scrollTo(edge: .bottom) }
            }
            .onPreferenceChange(TranscriptRows.self) { rows in
                let previous = visible
                visible = rows
                guard !moving, !following, let y = TranscriptMark.correction(from: previous, to: rows) else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { scroll.scrollTo(y: y) }
            }
    }
}
