import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import PhotosUI
import UIKit
#endif

struct FeedbackButton: View {
    @State private var presenting = false
    @AccessibilityFocusState private var entryFocused: Bool

    var body: some View {
        Button("Send feedback".localized, systemImage: "bubble.left.and.text.bubble.right") {
            presenting = true
        }
        .accessibilityIdentifier("openFeedback")
        .accessibilityFocused($entryFocused)
        .sheet(isPresented: $presenting, onDismiss: { entryFocused = true }) { FeedbackView() }
    }
}

/// The draft belongs to this sheet. Nothing here reads from a workspace or saves a draft to disk.
private struct FeedbackView: View {
    private struct Attachment: Identifiable {
        let id = UUID()
        let jpeg: Data
        let preview: Image

        init?(_ jpeg: Data) {
            self.jpeg = jpeg
            #if os(macOS)
            guard let image = NSImage(data: jpeg) else { return nil }
            preview = Image(nsImage: image)
            #else
            guard let image = UIImage(data: jpeg) else { return nil }
            preview = Image(uiImage: image)
            #endif
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var attachments: [Attachment] = []
    @State private var imageFailed = false
    @State private var sending = false
    @State private var failed = false
    @State private var sent = false
    @State private var confirmingDiscard = false
    @FocusState private var editingMessage: Bool
    private enum Focus: Hashable { case add, remove(UUID), error, invalidImage, sending }
    @AccessibilityFocusState private var focus: Focus?
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    // Form footers and the standard placeholder fade on grouped surfaces.
    @Environment(\.appAccent) private var feedbackAccent
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("color-scheme") private var accentName = "system"

    // Retain the selected hue, with enough ink for translucent light controls.
    private var actionInk: Color {
        guard colorScheme == .light else { return feedbackAccent }
        if contrast == .increased { return mainInk }
        switch accentName {
        case "memoh": return Color(red: 90/255, green: 40/255, blue: 140/255)
        case "forest": return Color(red: 0, green: 83/255, blue: 50/255)
        case "rose": return Color(red: 140/255, green: 18/255, blue: 65/255)
        case "amber": return Color(red: 115/255, green: 58/255, blue: 0)
        default: return Color(red: 0, green: 75/255, blue: 159/255)
        }
    }
    private var supportInk: Color {
        if contrast == .increased { return .primary }
        return colorScheme == .dark ? Color(red: 184/255, green: 184/255, blue: 192/255)
                                    : Color(red: 91/255, green: 91/255, blue: 101/255)
    }
    private var mainInk: Color {
        colorScheme == .dark ? Color(white: 0.98) : Color(white: 0.08)
    }
    #endif
    private var errorColor: Color {
        #if os(visionOS)
        return .primary
        #else
        return colorScheme == .dark ? Color(red: 1, green: 147/255, blue: 140/255)
                                    : Color(red: 181/255, green: 30/255, blue: 41/255)
        #endif
    }
    #if os(visionOS)
    private let targetSide: CGFloat = 60
    #else
    private let targetSide: CGFloat = 44
    #endif
    #if os(macOS)
    @State private var pickingFile = false
    @State private var selectedFile: URL?
    private var loading: Bool { selectedFile != nil }
    #else
    @State private var selectedPhotos: [PhotosPickerItem] = []
    private var loading: Bool { !selectedPhotos.isEmpty }
    #endif

    private var hasDraft: Bool { !message.isEmpty || !attachments.isEmpty || loading }
    private var overLimit: Bool { message.utf16.count > FeedbackConfig.maximumCharacters }
    private var atCapacity: Bool { attachments.count >= FeedbackConfig.maximumImages }
    private var canSend: Bool {
        !sending && !sent && !loading && FeedbackClient.canSend(message: message, images: attachments.map(\.jpeg))
    }

    var body: some View {
        presentation
            .interactiveDismissDisabled(sending || hasDraft)
            .alert("Feedback sent".localized, isPresented: $sent) {
                Button("Done".localized) { dismiss() }
            }
            #if os(iOS)
            .tint(actionInk)
            #endif
            // Own the import at sheet level: form rows can disappear while scrolling.
            #if os(macOS)
            .task(id: selectedFile) {
                guard let file = selectedFile else { return }
                imageFailed = false
                let image = await Self.readFile(file)
                guard !Task.isCancelled else { return }
                append(image)
                selectedFile = nil
            }
            #else
            .task(id: selectedPhotos) {
                let photos = selectedPhotos
                guard !photos.isEmpty else { return }
                imageFailed = false
                for photo in photos {
                    let image = await Self.readPhoto(photo)
                    guard !Task.isCancelled else { return }
                    append(image)
                }
                selectedPhotos = []
            }
            #endif
            .task(id: sending) {
                guard sending else { return }
                do {
                    try await FeedbackClient.send(message: message, images: attachments.map(\.jpeg))
                    guard !Task.isCancelled else { return }
                    sent = true
                } catch {
                    guard !Task.isCancelled else { return }
                    failed = true
                }
                sending = false
            }
    }

    @ViewBuilder private var presentation: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            Text("Feedback".localized).font(.headline).padding(.top, 18)
            form.formStyle(.grouped)
            Divider()
            HStack(spacing: 12) {
                Spacer()
                cancelButton.keyboardShortcut(.cancelAction)
                sendButton.keyboardShortcut(.return, modifiers: .command)
            }.padding()
        }.frame(width: 520, height: 520)
        #else
        NavigationStack {
            form.navigationTitle("Feedback".localized)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { cancelButton }
                    ToolbarItem(placement: .confirmationAction) { sendButton }
                }
        }
        #if os(visionOS)
        .frame(width: 580, height: 620)
        #endif
        #endif
    }

    private func requestClose() {
        if hasDraft { confirmingDiscard = true } else { dismiss() }
    }

    @ViewBuilder private var cancelControl: some View {
        #if os(iOS)
        Button(role: .cancel, action: requestClose) {
            Label("Cancel".localized, systemImage: "xmark").labelStyle(.iconOnly)
        }
        #else
        Button("Cancel".localized, role: .cancel, action: requestClose)
        #endif
    }

    private var cancelButton: some View {
        cancelControl
            .disabled(sending).accessibilityIdentifier("feedbackCancel")
            .confirmationDialog("Discard unsaved changes?".localized, isPresented: $confirmingDiscard,
                                titleVisibility: .visible) {
                Button("Discard changes".localized, role: .destructive) { dismiss() }
                Button("Cancel".localized, role: .cancel) {}
            }
    }

    @ViewBuilder private var sendButton: some View {
        if sending {
            ProgressView().controlSize(.small).accessibilityLabel("Sending…".localized)
                .accessibilityFocused($focus, equals: .sending).onAppear { focus = .sending }
        } else {
            Button((failed ? "Retry" : "Send").localized) {
                guard canSend else { return }
                editingMessage = false
                failed = false
                sending = true
            }
            .accessibilityIdentifier("feedbackSend")
            .disabled(!canSend)
        }
    }

    private var form: some View {
        ScrollViewReader { reader in
            contents.onChange(of: failed) { _, failed in
                guard failed else { return }
                reader.scrollTo(Focus.error, anchor: .top)
                focus = .error
            }
        }
    }

    private var contents: some View {
        Form {
            if failed {
                Section {
                    Label("Couldn’t send feedback. Try again.".localized, systemImage: "exclamationmark.circle")
                        .foregroundStyle(errorColor).accessibilityIdentifier("feedbackFailure")
                        .id(Focus.error).accessibilityFocused($focus, equals: .error)
                }
            }
            Section {
                #if os(macOS)
                TextEditor(text: $message)
                    .font(.body).frame(minHeight: 94, maxHeight: 160)
                    .focused($editingMessage)
                    .overlay(alignment: .topLeading) {
                        if message.isEmpty {
                            Text("What happened, or what could we improve?".localized)
                                .foregroundStyle(.secondary).padding(.horizontal, 5)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("Message".localized)
                    .accessibilityHint("What happened, or what could we improve?".localized)
                    .accessibilityIdentifier("feedbackMessage")
                #elseif os(iOS)
                TextField("Message".localized, text: $message, prompt: Text(verbatim: ""), axis: .vertical)
                    .labelsHidden().lineLimit(5...10).focused($editingMessage)
                    .overlay(alignment: .topLeading) {
                        if message.isEmpty {
                            Text("What happened, or what could we improve?".localized)
                                .font(.body).foregroundStyle(supportInk)
                                .multilineTextAlignment(.leading)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("Message".localized)
                    .accessibilityHint("What happened, or what could we improve?".localized)
                    .accessibilityIdentifier("feedbackMessage")
                #else
                TextField("Message".localized, text: $message,
                          prompt: Text("What happened, or what could we improve?".localized), axis: .vertical)
                    .labelsHidden().lineLimit(5...10).focused($editingMessage)
                    .accessibilityLabel("Message".localized)
                    .accessibilityIdentifier("feedbackMessage")
                #endif
            } header: {
                Text("Message".localized).accessibilityHidden(true)
                    #if os(iOS)
                    .foregroundStyle(supportInk)
                    #endif
            } footer: {
                if overLimit {
                    Text("Shorten your message to 4,000 characters or fewer.".localized).foregroundStyle(errorColor)
                } else {
                    Text("Up to 4,000 characters and 4 images.".localized)
                        #if os(iOS)
                        .foregroundStyle(supportInk)
                        #endif
                }
            }
            Section {
                if !attachments.isEmpty { thumbnails }
                HStack {
                    picker.disabled(atCapacity || loading)
                        #if os(iOS)
                        .tint(atCapacity || loading || sending ? supportInk : actionInk)
                        .saturation(atCapacity || loading || sending ? 0 : 1)
                        #endif
                        .accessibilityIdentifier("feedbackAddImage")
                        .accessibilityFocused($focus, equals: .add)
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                    if !attachments.isEmpty {
                        Text(verbatim: "\(attachments.count)/\(FeedbackConfig.maximumImages)")
                            .monospacedDigit()
                            #if os(iOS)
                            .foregroundStyle(supportInk)
                            #else
                            .foregroundStyle(.secondary)
                            #endif
                    }
                }
                if imageFailed {
                    Text("Couldn’t load an image. Choose another one.".localized).foregroundStyle(errorColor)
                        .accessibilityFocused($focus, equals: .invalidImage).onAppear { focus = .invalidImage }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Keep passwords, access tokens, verification codes and private chats out of your message and images.".localized)
                        #if os(iOS)
                        .foregroundStyle(mainInk)
                        #else
                        .foregroundStyle(.primary)
                        #endif
                    Text("The Homem team also receives the app version and build, device model, system version, language and region.".localized)
                        #if os(iOS)
                        .foregroundStyle(supportInk)
                        #endif
                }.font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(sending)
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    private var thumbnails: some View {
        ViewThatFits(in: .horizontal) {
            imageGrid(count: FeedbackConfig.maximumImages).frame(minWidth: targetSide * 4 + 24)
            imageGrid(count: 2)
        }
    }

    private func imageGrid(count: Int) -> some View {
        let columns = Array(repeating: GridItem(.flexible(minimum: targetSide, maximum: 92), spacing: 8),
                            count: count)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(Array(attachments.enumerated()), id: \.element.id) { index, attachment in
                RoundedRectangle(cornerRadius: 10)
                    .fill(.quaternary)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        attachment.preview.resizable().scaledToFit().padding(4)
                            .accessibilityHidden(true)
                    }
                    .overlay(alignment: .topTrailing) {
                        Button {
                            attachments.removeAll { $0.id == attachment.id }
                            if attachments.isEmpty { focus = .add }
                            else { focus = .remove(attachments[min(index, attachments.count - 1)].id) }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 20, weight: .semibold)).symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.8))
                                .padding(4).frame(width: targetSide, height: targetSide, alignment: .topTrailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityFocused($focus, equals: .remove(attachment.id))
                        .accessibilityLabel(AppLocalization.format("Remove image %lld", Int64(index + 1)))
                        .accessibilityIdentifier("feedbackRemove\(index + 1)")
                    }
            }
        }
    }

    @ViewBuilder private var picker: some View {
        #if DEBUG && targetEnvironment(simulator) && os(iOS)
        if ProcessInfo.processInfo.arguments.contains("--ui-feedback-images") {
            Button("Add image".localized, systemImage: "photo.badge.plus") {
                guard FeedbackConfig.endpoint.absoluteString == "http://127.0.0.1:18769/v1/ingest/feedback",
                      let draft = ProcessInfo.processInfo.environment["HOMEM_UI_FEEDBACK_DRAFT"] else { return }
                message = draft
                for scene in FeedbackIllustration.allCases {
                    append(FeedbackClient.jpegData(scene.png()))
                }
            }
        } else {
            systemPicker
        }
        #else
        systemPicker
        #endif
    }

    @ViewBuilder private var systemPicker: some View {
        #if os(macOS)
        Button("Add image".localized, systemImage: "photo.badge.plus") { pickingFile = true }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
                switch result {
                case .success(let file): selectedFile = file
                case .failure: imageFailed = true
                }
            }
        #else
        PhotosPicker(selection: $selectedPhotos,
                     maxSelectionCount: max(1, FeedbackConfig.maximumImages - attachments.count),
                     selectionBehavior: .ordered, matching: .images) {
            Label("Add image".localized, systemImage: "photo.badge.plus")
        }
        #endif
    }

    private func append(_ data: Data?) {
        guard !atCapacity, let data, let attachment = Attachment(data) else { imageFailed = true; return }
        attachments.append(attachment)
    }

    #if os(macOS)
    nonisolated private static func readFile(_ url: URL) async -> Data? {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return FeedbackClient.jpegData(data)
    }
    #else
    nonisolated private static func readPhoto(_ photo: PhotosPickerItem) async -> Data? {
        guard let data = try? await photo.loadTransferable(type: Data.self) else { return nil }
        return FeedbackClient.jpegData(data)
    }
    #endif
}

#if DEBUG && targetEnvironment(simulator) && os(iOS)
// Original miniature landscapes. Render at a fixed pixel scale, independent of the simulator.
private enum FeedbackIllustration: CaseIterable {
    case dunes, sailing, twilight, valley

    private var size: CGSize {
        switch self {
        case .dunes: return CGSize(width: 600, height: 800)
        case .sailing: return CGSize(width: 900, height: 600)
        case .twilight: return CGSize(width: 720, height: 720)
        case .valley: return CGSize(width: 960, height: 540)
        }
    }

    @MainActor func png() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
            let context = renderer.cgContext
            let w = size.width, h = size.height
            func ink(_ rgb: Int) {
                context.setFillColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                                     blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
            func sky(_ rgb: Int) {
                ink(rgb)
                context.fill(CGRect(origin: .zero, size: size))
            }
            func disc(_ rgb: Int, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
                ink(rgb)
                context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
            }
            func shape(_ rgb: Int, _ vertices: (CGFloat, CGFloat)...) {
                ink(rgb)
                context.addLines(between: vertices.map { CGPoint(x: $0.0, y: $0.1) })
                context.fillPath()
            }
            func hill(_ rgb: Int, from start: CGFloat, via peak: CGFloat, to end: CGFloat) {
                ink(rgb)
                context.move(to: CGPoint(x: 0, y: start))
                context.addQuadCurve(to: CGPoint(x: w, y: end), control: CGPoint(x: w / 2, y: peak))
                context.addLine(to: CGPoint(x: w, y: h))
                context.addLine(to: CGPoint(x: 0, y: h))
                context.fillPath()
            }
            switch self {
            case .dunes:
                sky(0xFFD89D)
                disc(0xFF7554, 235, 275, 135)
                hill(0xF3A057, from: 490, via: 330, to: 390)
                hill(0xD65545, from: 380, via: 440, to: 670)
                hill(0x803347, from: 730, via: 490, to: 515)
            case .sailing:
                sky(0x9DDCF1)
                disc(0xFFE4A5, 215, 195, 90)
                hill(0x3B9FC6, from: 365, via: 355, to: 365)
                shape(0xFFF7E8, (473, 95), (473, 390), (260, 390))
                shape(0xFF7351, (495, 161), (495, 390), (638, 390))
                shape(0x123963, (235, 410), (676, 410), (596, 480), (292, 480))
                hill(0x176DA4, from: 452, via: 571, to: 420)
            case .twilight:
                sky(0x524B98)
                disc(0xFFE5AE, 255, 207, 123)
                disc(0x524B98, 315, 162, 111)
                disc(0xFFF1D5, 419, 240, 11)
                disc(0xFFF1D5, 91, 102, 8)
                shape(0xA493DA, (0, 530), (275, 360), (720, 640), (720, 720), (0, 720))
                shape(0x7264BE, (0, 670), (542, 310), (720, 440), (720, 720), (0, 720))
                hill(0x242C62, from: 520, via: 700, to: 490)
            case .valley:
                sky(0xBCEAD8)
                disc(0xFFF5CC, 350, 177, 99)
                hill(0x73BF9D, from: 381, via: 198, to: 179)
                hill(0x359681, from: 176, via: 207, to: 500)
                hill(0x136261, from: 520, via: 343, to: 305)
                let pines: [CGFloat] = [630, 715, 790]
                for x in pines {
                    shape(0x093E4B, (x - 50, 415), (x, x == 715 ? 148 : 214), (x + 50, 415))
                }
            }
        }
    }
}
#endif
