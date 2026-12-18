import XCTest
import UIKit

final class HomemUITests: XCTestCase {
    @MainActor func testResourceMetricsAreOptInAndKeepShortcutsStable() throws {
        let app = XCUIApplication()
        app.launchFixture(scenario: "resource-metrics", useAccessToken: true)
        selectTab("Agents", in: app)
        let resources = app.buttons["agentResources_atlas"]
        let terminal = app.buttons["agentTool_atlas_terminal"]
        let desktop = app.buttons["agentTool_atlas_desktop"]
        XCTAssertTrue(resources.waitForExistence(timeout: 10))
        XCTAssertTrue(terminal.exists)
        let terminalFrame = terminal.frame
        let desktopFrame = desktop.frame
        XCTAssertEqual(resources.value as? String, "Collapsed")
        XCTAssertEqual(try app.fixtureRequestCount("/ui-api/bots/atlas/container/metrics"), 0)
        XCTAssertFalse(app.otherElements["agentResource_atlas_CPU"].exists)
        capture(app, "Resources collapsed")
        resources.tap()
        let cpu = app.otherElements["agentResource_atlas_CPU"]
        XCTAssertTrue(cpu.waitForExistence(timeout: 10))
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "0.5"), object: cpu)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 10), .completed)
        XCTAssertTrue(app.otherElements["agentResource_atlas_RAM"].exists)
        XCTAssertTrue(app.otherElements["agentResource_atlas_Storage"].exists)
        XCTAssertEqual(try app.fixtureRequestCount("/ui-api/bots/atlas/container/metrics"), 1)
        capture(app, "Resources expanded")
        app.buttons["closeAgentResources_atlas"].tap()
        XCTAssertEqual(resources.value as? String, "Collapsed")
        XCTAssertEqual(terminal.frame, terminalFrame)
        XCTAssertEqual(desktop.frame, desktopFrame)
        XCTAssertTrue(terminal.isHittable)
        XCTAssertTrue(desktop.isHittable)
        terminal.tap()
        XCTAssertTrue(app.buttons["terminalDisconnect"].waitForExistence(timeout: 10) || app.staticTexts["Terminal"].firstMatch.exists)
    }
    @MainActor func testReleaseScreenshotGallery() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-AppleInterfaceStyle", "Light"]
        app.launchFixture(scenario: "screenshots", useAccessToken: true)
        let conversation = app.buttons["conversation_welcome"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 15))
        conversation.tap()
        XCTAssertTrue(app.textFields["messageComposer"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "rhythm that leaves room")).firstMatch.waitForExistence(timeout: 10))
        capture(app, "Release-01-conversation")
        selectTab("Agents", in: app)
        XCTAssertTrue(app.buttons["createAgent"].waitForExistence(timeout: 10))
        capture(app, "Release-02-agents")
        app.staticTexts["Atlas"].firstMatch.tap()
        app.buttons["Files"].tap()
        XCTAssertTrue(app.staticTexts["Weekly plan.md"].waitForExistence(timeout: 10))
        capture(app, "Release-03-files")
        app.staticTexts["Weekly plan.md"].tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 10))
        capture(app, "Release-04-editor")
    }
    @MainActor func testCustomServerSignInOpensWorkspace() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-onboarding"]; app.launch()
        func connectFixture() {
            let custom = app.buttons["Use another server"]
            if !custom.isHittable { app.swipeUp() }
            custom.tap()
            let address = app.textFields["serverAddress"]
            XCTAssertTrue(address.waitForExistence(timeout: 5))
            address.tap()
            if let current = address.value as? String, current.hasPrefix("http") { address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count)) }
            address.typeText("http://127.0.0.1:18765/api")
            let username = app.textFields["Username"]
            username.tap(); username.typeText("fixture")
            let password = app.secureTextFields["Password"]
            password.tap(); password.typeText("fixture-password")
            app.swipeUp()
            app.buttons["connectServer"].tap()
        }
        connectFixture()
        XCTAssertTrue(app.buttons["workspacePicker"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["allowDataSharing"].exists)
        selectTab("Settings", in: app)
        XCTAssertFalse(app.buttons["AI data sharing"].exists)
        capture(app, "Connected workspace settings")
    }
    @MainActor func testWorkspaceToolbarAndAddAccountCanBeCancelled() throws {
        let app = XCUIApplication(); app.launchFixture()
        let workspace = app.buttons["workspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        app.buttons["manageAccounts"].tap()
        XCTAssertTrue(app.buttons["addAccount"].waitForExistence(timeout: 5))
        app.buttons["addAccount"].tap()
        XCTAssertTrue(app.buttons["officialSignIn"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["exploreDemo"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["addAccount"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        capture(app, "Workspace toolbar")
    }
    @MainActor func testOfficialEmailIsPrimaryAndCustomServerRemainsAvailable() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-onboarding"]; app.launch()
        let official = app.buttons["officialSignIn"]
        XCTAssertTrue(official.waitForExistence(timeout: 10))
        if !official.isHittable { app.swipeUp() }
        official.tap()
        let email = app.textFields["officialEmail"]
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        let send = app.buttons["sendOfficialCode"]
        XCTAssertFalse(send.isEnabled)
        email.tap(); email.typeText("not-an-email")
        XCTAssertFalse(send.isEnabled)
        // Clear without sending any mail or touching a production account.
        email.tap(); email.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12))
        email.typeText("person@example.com")
        XCTAssertTrue(send.isEnabled)
        capture(app, "Official email sign-in")
        app.buttons["Cancel"].tap()
        let custom = app.buttons["Use another server"]
        if !custom.isHittable { app.swipeUp() }
        custom.tap()
        app.swipeUp()
        XCTAssertTrue(app.textFields["serverAddress"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Use an access token"].exists)
        capture(app, "Third-party server sign-in")
    }
    @MainActor func testOnboardingAndScreenshots() throws {
        let app = XCUIApplication(); app.launchArguments = ["--ui-onboarding"]; app.launch()
        XCTAssertTrue(app.staticTexts["Memoh, on your iPhone."].waitForExistence(timeout: 10))
        capture(app, "Onboarding")
        XCTAssertFalse(app.buttons["exploreDemo"].exists)
        app.resetFixture()
        app.signInToFixture()
        XCTAssertTrue(app.buttons["conversation_welcome"].waitForExistence(timeout: 5))
        capture(app, "Conversations")
        selectTab("Agents", in: app)
        XCTAssertTrue(app.buttons["createAgent"].waitForExistence(timeout: 5))
        capture(app, "Agent overview")
        selectTab("Library", in: app)
        capture(app, "Library")
        app.buttons["Schedules"].tap()
        XCTAssertTrue(app.staticTexts["Morning perspective"].waitForExistence(timeout: 5))
        capture(app, "Schedules")
    }
    @MainActor func testNewChatComposerAndKeyboardDismissal() throws {
        let app = XCUIApplication(); app.launchFixture()
        XCTAssertTrue(app.buttons["New conversation"].waitForExistence(timeout: 10))
        app.buttons["New conversation"].tap()
        let message = app.textFields["newChatMessage"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["startConversation"].isEnabled)
        XCTAssertFalse(app.textFields["Acp Runtime Id"].exists)
        XCTAssertTrue(app.buttons["Attach"].exists)
        app.buttons["newChatRunLocation"].tap()
        XCTAssertTrue(app.buttons["Studio Mac"].waitForExistence(timeout: 3))
        capture(app, "Workspace icon dropdown")
        app.buttons["Studio Mac"].tap()
        let agentMenu = app.navigationBars["New chat"].buttons["agentPickerMenu"]
        XCTAssertEqual(agentMenu.value as? String, "Atlas")
        agentMenu.tap()
        capture(app, "Agent avatar dropdown")
        app.buttons["Mika"].tap()
        XCTAssertEqual(agentMenu.value as? String, "Mika")
        XCTAssertTrue(app.buttons["newChatRunLocation"].label.contains("Agent default"))
        capture(app, "Simple new chat")
        message.tap(); message.typeText("Plan a calm afternoon")
        app.buttons["startConversation"].tap()
        let composer = app.textFields["messageComposer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Plan a calm afternoon"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Verified native WebSocket response.")).firstMatch.waitForExistence(timeout: 5))
        composer.tap(); composer.typeText("A follow-up")
        XCTAssertTrue(app.buttons["hideChatKeyboard"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Done"].exists)
        capture(app, "Keyboard composer")
        app.buttons["hideChatKeyboard"].tap()
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }
    @MainActor func testDeleteAlertNamesConversationAndCancelPreservesIt() throws {
        let app = XCUIApplication(); app.launchFixture()
        let conversation = app.buttons["conversation_research"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 10))
        conversation.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        let alert = app.alerts["Delete conversation?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["“A weekend in Kyoto” will be permanently deleted."].exists)
        capture(app, "Centered delete confirmation")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(conversation.exists)
    }
    @MainActor func testFeedbackCancelDiscardsDraft() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchFixture()
        selectTab("Settings", in: app)
        let open = app.buttons["openFeedback"]
        let message = app.descendants(matching: .any).matching(identifier: "feedbackMessage").firstMatch
        let send = app.buttons["feedbackSend"]
        let cancel = app.buttons["feedbackCancel"]
        for _ in 0..<3 where !open.exists || !open.isHittable { app.swipeUp() }

        func openEmptyDraft() {
            XCTAssertTrue(open.waitForExistence(timeout: 5))
            open.tap()
            XCTAssertTrue(message.waitForExistence(timeout: 5))
            let value = message.value as? String
            XCTAssertTrue((value ?? "").isEmpty || value == message.placeholderValue)
            XCTAssertTrue(send.waitForExistence(timeout: 5))
            XCTAssertFalse(send.isEnabled)
        }

        let draft = "Could I pin a favorite chat to the top of the list?"
        openEmptyDraft()
        message.tap()
        message.typeText(draft)
        XCTAssertTrue(send.isEnabled)
        let keyboard = app.keyboards.firstMatch
        let keyboardTop = keyboard.exists ? keyboard.frame.minY : app.frame.maxY
        cancel.tap()
        let discard = app.buttons["Discard changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        capture(app, "Feedback-05-confirmation")

        let promptCancels = app.buttons.matching(NSPredicate(format: "label == 'Cancel' AND identifier != 'feedbackCancel'"))
        if let promptCancel = promptCancels.allElementsBoundByIndex.first(where: { $0.isHittable }) {
            promptCancel.tap()
        } else {
            // A popover may omit Cancel. Tap the opposite side gutter, below the toolbar and above the keyboard.
            let screen = app.frame
            let action = discard.frame
            let lowerY = min(screen.midY, keyboardTop - 40)
            let y = action.maxY + 44 < lowerY ? lowerY : screen.minY + screen.height * 0.2
            let x = action.midX < screen.midX ? screen.maxX - 12 : screen.minX + 12
            XCTAssertFalse(action.insetBy(dx: -12, dy: -12).contains(CGPoint(x: x, y: y)))
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - screen.minX, dy: y - screen.minY)).tap()
        }
        XCTAssertTrue(discard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.value as? String, draft)
        XCTAssertTrue(send.isEnabled)
        capture(app, "Feedback-06-preserved")

        cancel.tap()
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        XCTAssertTrue(discard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(message.waitForNonExistence(timeout: 5))
        openEmptyDraft()
        cancel.tap()
        XCTAssertTrue(message.waitForNonExistence(timeout: 5))
        XCTAssertFalse(discard.exists)
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(open.isHittable)
    }
    #if DEBUG && targetEnvironment(simulator)
    @MainActor func testFeedbackRetryWithFourImages() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let draft = "Could I preview each image at full size before sending my message?"
        app.launchArguments += ["--ui-feedback-images", "-AppleInterfaceStyle", "Light"]
        app.launchEnvironment["HOMEM_UI_FEEDBACK_DRAFT"] = draft
        app.launchFixture()
        selectTab("Settings", in: app)
        let open = app.buttons["openFeedback"]
        for _ in 0..<3 where !open.exists || !open.isHittable { app.swipeUp() }
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()

        let message = app.descendants(matching: .any).matching(identifier: "feedbackMessage").firstMatch
        let failure = app.descendants(matching: .any).matching(identifier: "feedbackFailure").firstMatch
        let addImage = app.buttons["feedbackAddImage"]
        let send = app.buttons["feedbackSend"]
        func assertIntactDraft() {
            for index in 1...4 {
                XCTAssertTrue(app.buttons["feedbackRemove\(index)"].waitForExistence(timeout: 5))
            }
            XCTAssertEqual(message.value as? String, draft)
            XCTAssertTrue(addImage.exists)
            XCTAssertFalse(addImage.isEnabled)
            XCTAssertTrue(send.waitForExistence(timeout: 5))
            XCTAssertTrue(send.isEnabled)
        }

        XCTAssertTrue(message.waitForExistence(timeout: 5))
        let value = message.value as? String
        XCTAssertTrue((value ?? "").isEmpty || value == message.placeholderValue)
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        XCTAssertTrue(addImage.waitForExistence(timeout: 5))
        XCTAssertTrue(addImage.isEnabled)
        XCTAssertFalse(app.buttons["feedbackRemove1"].exists)
        capture(app, "Feedback-01-empty")

        addImage.tap()
        assertIntactDraft()
        XCTAssertEqual(send.label, "Send")
        XCTAssertFalse(failure.exists)
        capture(app, "Feedback-02-four-images")

        send.tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 10))
        XCTAssertTrue(failure.label.contains("Couldn’t send feedback. Try again."))
        assertIntactDraft()
        XCTAssertEqual(send.label, "Retry")
        capture(app, "Feedback-03-failed-retry")

        send.tap()
        let success = app.alerts["Feedback sent"]
        XCTAssertTrue(success.waitForExistence(timeout: 10))
        let done = success.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        capture(app, "Feedback-04-success")
        done.tap()
        XCTAssertTrue(success.waitForNonExistence(timeout: 5))
        XCTAssertTrue(message.waitForNonExistence(timeout: 5))
        XCTAssertTrue(open.waitForExistence(timeout: 5))
    }
    #endif
    @MainActor func testThemePreferencesPersist() throws {
        let app = XCUIApplication(); app.launchFixture()
        selectTab("Settings", in: app)
        app.swipeUp()
        let appearance = app.buttons["appearancePicker"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 5))
        appearance.tap(); app.buttons["Dark"].tap()
        app.buttons["accentPicker"].tap(); app.buttons["Rose"].tap()
        app.terminate(); app.launch()
        selectTab("Settings", in: app); app.swipeUp()
        XCTAssertTrue(app.buttons["appearancePicker"].label.contains("Dark"))
        XCTAssertTrue(app.buttons["accentPicker"].label.contains("Rose"))
        selectTab("Chats", in: app); app.buttons["New conversation"].tap()
        XCTAssertTrue(app.textFields["newChatMessage"].waitForExistence(timeout: 5))
        app.textFields["newChatMessage"].tap(); app.textFields["newChatMessage"].typeText("A little color")
        capture(app, "Dark Rose new chat")
        app.buttons["Cancel"].tap()
        selectTab("Settings", in: app)
        app.buttons["appearancePicker"].tap(); app.buttons["System"].tap()
        app.buttons["accentPicker"].tap(); app.buttons["System"].tap()
    }
    @MainActor func testChineseLocalization() throws { try localizedFlow("zh-Hans", tabs: ["聊天", "智能体", "资料库", "设置"], files: "文件", desktop: "桌面", newChat: "新聊天", signIn: "登录 Memoh", email: "邮箱地址") }
    @MainActor func testSpanishLocalization() throws { try localizedFlow("es", tabs: ["Chats", "Agentes", "Biblioteca", "Ajustes"], files: "Archivos", desktop: "Escritorio", newChat: "Nuevo chat", signIn: "Iniciar sesión en Memoh", email: "Correo electrónico") }
    @MainActor func testJapaneseLocalization() throws { try localizedFlow("ja", tabs: ["チャット", "エージェント", "ライブラリ", "設定"], files: "ファイル", desktop: "デスクトップ", newChat: "新しいチャット", signIn: "Memohにログイン", email: "メールアドレス") }
    @MainActor private func localizedFlow(_ language: String, tabs: [String], files: String, desktop: String, newChat: String, signIn: String, email: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", language]
        app.launchFixture()
        XCTAssertTrue(app.buttons["conversation_welcome"].waitForExistence(timeout: 10))
        selectTab(tabs[1], in: app)
        app.staticTexts["Atlas"].firstMatch.tap()
        XCTAssertTrue(app.buttons["workspaceTool_files"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["workspaceTool_files"].label, files)
        XCTAssertEqual(app.buttons["workspaceTool_desktop"].label, desktop)
        capture(app, "\(language) agent details")
        app.buttons["workspaceTool_desktop"].tap()
        XCTAssertTrue(app.navigationBars[desktop].waitForExistence(timeout: 5))
        // The desktop intentionally hides tabs to give the remote screen space.
        let back = app.navigationBars[desktop].buttons["Atlas"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        selectTab(tabs[0], in: app)
        app.buttons["newConversation"].tap()
        XCTAssertTrue(app.navigationBars[newChat].waitForExistence(timeout: 5))
        capture(app, "\(language) new chat")
        app.terminate()
        app.launchArguments = ["--ui-onboarding", "-AppleLanguages", "(\(language))", "-AppleLocale", language]
        app.launch()
        let login = app.buttons["officialSignIn"]
        XCTAssertTrue(login.waitForExistence(timeout: 10))
        XCTAssertEqual(login.label, signIn)
        login.tap()
        XCTAssertTrue(app.textFields["officialEmail"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["officialEmail"].placeholderValue, email)
        capture(app, "\(language) email sign-in")
    }
    @MainActor func testCompactToolActivity() throws {
        let app = XCUIApplication(); app.launchArguments = ["-AppleLanguages", "(en)"]; app.launchFixture(scenario: "tools")
        app.buttons["conversation_welcome"].tap()
        let activity = app.buttons["toolActivity"]
        XCTAssertTrue(activity.waitForExistence(timeout: 5))
        XCTAssertTrue(activity.label.contains("3 actions"))
        XCTAssertFalse(app.staticTexts["update_schedule"].exists)
        capture(app, "Compact activity summary")
        activity.tap()
        XCTAssertTrue(app.staticTexts["Schedule updated."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["update_schedule"].exists)
        capture(app, "Expanded activity")
    }
    @MainActor private func selectTab(_ name: String, in app: XCUIApplication) {
        let compactTab = app.tabBars.buttons[name]
        if compactTab.exists { compactTab.tap() }
        else { app.buttons[name].firstMatch.tap() } // iPad uses a floating tab control.
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot, quality: .original); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        if name.hasPrefix("Release-") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("homem-release-captures")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try screenshot.pngRepresentation.write(to: directory.appendingPathComponent(String(name.dropFirst(8)) + ".png"))
            } catch { XCTFail("Could not save release screenshot: \(error)") }
        }
    }
    @MainActor func testStreamingComparisonAndReopenedHistory() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchFixture(scenario: "comparison", useAccessToken: true)
        let conversation = app.buttons["conversation_comparison"]
        let composer = app.textFields["messageComposer"]
        let tables = app.scrollViews.matching(identifier: "chat.table")
        let source = app.buttons["chat.source"]
        let prompt = "Compare workspaces and plan next week."
        let heading = app.staticTexts["Which workspace fits?"]
        let literal = app.staticTexts["| This is an example, not a second table. |\n| --- |\n| keep | these | bars |"]
        let rawSpec = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "/elements/hours")).firstMatch
        let ending = app.staticTexts["The schedule leaves time for feedback on both days."]

        func cell(_ table: XCUIElement, _ label: String) -> XCUIElement {
            table.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
        }
        func resume(after stage: String) async throws {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:18765/ui/comparison/\(stage)")!)
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        XCTAssertTrue(conversation.waitForExistence(timeout: 10))
        conversation.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap(); composer.typeText(prompt)
        app.buttons["sendMessage"].tap()
        let separator = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "| :--- | :---: | --")).firstMatch
        XCTAssertTrue(separator.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[prompt].exists)
        XCTAssertEqual(tables.count, 0)
        capture(app, "Comparison-01-incomplete-separator")
        try await resume(after: "separator")

        XCTAssertTrue(rawSpec.waitForExistence(timeout: 10))
        XCTAssertEqual(tables.count, 1)
        XCTAssertTrue(literal.exists)
        XCTAssertFalse(source.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "value == 'Total'")).firstMatch.exists)
        XCTAssertTrue(rawSpec.label.hasSuffix(#""summary":{"task":"Total","mon":7,"tue":"#))
        if !rawSpec.isHittable { app.swipeUp() }
        XCTAssertTrue(rawSpec.isHittable)
        capture(app, "Comparison-02-incomplete-spec")
        // Read above the live reply; completing the same turn must not jump to the end.
        app.swipeDown()
        for _ in 0..<2 where !heading.isHittable { app.swipeDown() }
        XCTAssertTrue(heading.isHittable)
        try await resume(after: "spec")
        XCTAssertTrue(ending.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sendMessage"].waitForExistence(timeout: 10))
        XCTAssertTrue(heading.isHittable)
        XCTAssertFalse(rawSpec.exists)
        XCTAssertEqual(tables.count, 2)
        let wide = tables.element(boundBy: 0)
        let hours = tables.element(boundBy: 1)
        XCTAssertLessThan(wide.frame.maxY, literal.frame.minY)
        XCTAssertLessThan(literal.frame.maxY, hours.frame.minY)
        capture(app, "Comparison-03-workspaces")

        // Horizontal movement belongs to the grid, not the surrounding turn.
        XCTAssertEqual(wide.value as? String, "Rows: 3. Columns: 6.")
        let region = cell(wide, "Row 1, Region")
        XCTAssertEqual(region.value as? String, "東京")
        XCTAssertEqual(cell(wide, "Row 3, Region").value as? String, "台北")
        let startX = region.frame.minX
        let headingFrame = heading.frame
        wide.swipeLeft()
        if app.frame.width < 500 {
            XCTAssertTrue(!region.exists || region.frame.minX < startX - 10)
        }
        XCTAssertEqual(heading.frame, headingFrame)
        XCTAssertEqual(cell(wide, "Row 3, Free space").value as? String, "1,024 GB")
        XCTAssertEqual(cell(wide, "Row 1, Estimated monthly cost").value as? String, "$0")
        XCTAssertEqual(cell(wide, "Row 2, Notes").value as? String, "Use src for A|B tests")
        XCTAssertEqual(cell(wide, "Row 3, Notes").value as? String, "Empty cell")
        capture(app, "Comparison-04-workspace-notes")
        wide.swipeRight()
        if !ending.isHittable {
            // A default swipe on a short row may travel just a few points. Start
            // inside the grid and drag far enough to move the parent transcript.
            let start = wide.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let end = start.withOffset(CGVector(dx: 0, dy: -app.frame.height * 0.25))
            start.press(forDuration: 0.05, thenDragTo: end)
            XCTAssertTrue(!heading.isHittable || heading.frame.minY < headingFrame.minY)
        }
        for _ in 0..<2 where !ending.isHittable { app.swipeUp() }
        XCTAssertTrue(ending.isHittable)
        XCTAssertTrue(app.staticTexts["Keep the last hour free for review."].exists)
        XCTAssertEqual(hours.label, "Hours by activity")
        XCTAssertEqual(hours.value as? String, "Rows: 4. Columns: 3.")
        XCTAssertEqual(cell(hours, "Row 1, Mon").value as? String, "3")
        XCTAssertEqual(cell(hours, "Row 1, Tue").value as? String, "2")
        XCTAssertEqual(cell(hours, "Row 4, Activity").value as? String, "Total")
        XCTAssertEqual(cell(hours, "Row 4, Mon").value as? String, "7")
        XCTAssertEqual(cell(hours, "Row 4, Tue").value as? String, "7")
        XCTAssertTrue(app.staticTexts["Hours exclude review time."].exists)
        capture(app, "Comparison-05-hours")
        XCTAssertTrue(source.isHittable)
        source.tap()
        XCTAssertTrue(rawSpec.waitForExistence(timeout: 5))
        XCTAssertTrue(rawSpec.label.contains(#""footnote":"Hours exclude review time.""#))
        XCTAssertTrue(app.buttons["Copy source"].exists)
        capture(app, "Comparison-06-original-source")

        // Cold launch without resetting the fixture: this must load persisted HTTP history.
        let historyPath = "/ui-api/bots/atlas/messages"
        let historyReads = try app.fixtureRequestCount(historyPath)
        app.terminate(); app.launch()
        XCTAssertTrue(conversation.waitForExistence(timeout: 15))
        conversation.tap()
        XCTAssertTrue(ending.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(try app.fixtureRequestCount(historyPath), historyReads)
        XCTAssertEqual(try app.fixtureRequestCount("messages:first"), 1)
        XCTAssertEqual(tables.count, 2)
        XCTAssertTrue(literal.exists)
        XCTAssertFalse(rawSpec.exists)
        capture(app, "Comparison-07-reopened")

        // Paste inside Homem rather than reading another process's pasteboard.
        let copies = app.buttons.matching(identifier: "chat.table.copy")
        XCTAssertEqual(copies.count, 2)
        copies.element(boundBy: 1).tap()
        composer.tap()
        composer.press(forDuration: 1)
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Paste'")).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        let expected = "Activity\tMon\tTue\nDesign\t3\t2\nBuild\t4\t5\nTravel\t0\t0\nTotal\t7\t7"
        XCTAssertEqual(composer.value as? String, expected)
        capture(app, "Comparison-08-table-copy")
        composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: expected.count))
        app.buttons["hideChatKeyboard"].tap()
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }
    @MainActor func testConnectedConversationAndWorkspace() throws {
        let app = XCUIApplication(); app.launchFixture()
        XCTAssertTrue(app.buttons["conversation_welcome"].waitForExistence(timeout: 10))
        app.buttons["conversation_welcome"].tap()
        let input = app.textFields["messageComposer"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("Hello from iOS")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["Hello from iOS"].waitForExistence(timeout: 5))
        let chat = XCTAttachment(screenshot: app.screenshot()); chat.name = "Native chat"; chat.lifetime = .keepAlways; add(chat)
        selectTab("Agents", in: app)
        XCTAssertTrue(app.buttons["createAgent"].waitForExistence(timeout: 5))
        let agents = XCTAttachment(screenshot: app.screenshot()); agents.name = "Agents"; agents.lifetime = .keepAlways; add(agents)
        app.staticTexts["Atlas"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts["A dedicated workspace, tools, and memories. All yours."].exists)
        capture(app, "Workspace tools")
        app.buttons["Files"].tap()
        XCTAssertTrue(app.staticTexts["AGENTS.md"].waitForExistence(timeout: 5))
        app.staticTexts["AGENTS.md"].tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue((app.textViews.firstMatch.value as? String ?? "").contains("workspace of your own"))
    }
    @MainActor func testCreateMemoryAndScheduleNavigation() throws {
        let app = XCUIApplication(); app.launchFixture()
        selectTab("Library", in: app)
        app.buttons["Memories"].tap()
        XCTAssertTrue(app.staticTexts["Prefers thoughtful answers with concrete examples."].waitForExistence(timeout: 5))
        app.buttons["Add Memories"].tap()
        let message = app.descendants(matching: .any).matching(identifier: "schemaField_message").firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5)); message.tap(); message.typeText("Remember this native app test")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Remember this native app test"].waitForExistence(timeout: 5))
        let library = XCTAttachment(screenshot: app.screenshot()); library.name = "Created memory"; library.lifetime = .keepAlways; add(library)
        selectTab("Settings", in: app)
        XCTAssertTrue(app.staticTexts["Providers"].waitForExistence(timeout: 5))
        app.buttons["Providers"].tap()
        XCTAssertTrue(app.staticTexts["Example provider"].waitForExistence(timeout: 5))
    }
}
