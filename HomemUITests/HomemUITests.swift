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
        XCTAssertTrue(app.buttons["newConversation"].waitForExistence(timeout: 10))
        app.buttons["newConversation"].tap()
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
        selectTab("Chats", in: app); app.buttons["newConversation"].tap()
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
        // A landscape XCUIApplication capture on the dedicated iPad can omit
        // the trailing part of the chat. Use the full, fresh simulator display
        // only for the synthetic run while the sample app is in front.
        let wideSample = name.hasPrefix("Memoh-") && UIDevice.current.userInterfaceIdiom == .pad
        guard !wideSample || app.state == .runningForeground else { return }
        let screenshot = wideSample ? XCUIScreen.main.screenshot() : app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        if name.hasPrefix("Release-") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("homem-release-captures")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try screenshot.pngRepresentation.write(to: directory.appendingPathComponent(String(name.dropFirst(8)) + ".png"))
            } catch { XCTFail("Could not save release screenshot: \(error)") }
        }
    }
    // MARK: - Sample-only Chats replay

    @MainActor private func memohApp(_ scenario: String = "memoh", largeDark: Bool = false, size: UIContentSizeCategory? = nil) -> XCUIApplication {
        continueAfterFailure = false
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
            addTeardownBlock { await MainActor.run { XCUIDevice.shared.orientation = .portrait } }
        }
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", largeDark ? "dark" : "light"]
        if let category = size ?? (largeDark ? UIContentSizeCategory.accessibilityMedium : nil) {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", category.rawValue]
        }
        app.launchFixture(scenario: scenario, useAccessToken: true)
        // If a post-login interaction fails, keep the synthetic app viewport,
        // never the sign-in form or XCTest diagnostic attachments.
        addTeardownBlock { [weak self] in
            await MainActor.run {
                guard let self, let run = self.testRun, run.failureCount > 0,
                      app.state == .runningForeground, !app.secureTextFields.firstMatch.exists,
                      !app.textFields["serverAddress"].exists else { return }
                let caseName = self.name.components(separatedBy: "testMemoh").last ?? "UI"
                self.capture(app, "Memoh-Checkpoint-" + String(caseName.prefix(24)))
            }
        }
        return app
    }

    @MainActor private func visible(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        if element.exists && element.isHittable { return }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND isHittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, "Not visible: \(element)", file: file, line: line)
    }

    @MainActor private func gone(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        if !element.exists { return }
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 10), .completed, "Still present: \(element)", file: file, line: line)
    }

    @MainActor private func waitForCount(_ key: String, _ expected: Int, in app: XCUIApplication) {
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? app.fixtureRequestCount(key)) == expected
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed, "Expected \(expected) requests for \(key)")
    }

    @MainActor private func advance(_ stage: String) async throws {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:18765/ui/memoh/\(stage)")!, timeoutInterval: 10)
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "Replay step \(stage)")
    }

    @MainActor private func enterDraft(_ draft: String, in composer: XCUIElement) {
        visible(composer)
        composer.tap()
        // The real draft store can survive repeated runs on the same simulator.
        if let prior = composer.value as? String, !prior.isEmpty, prior != composer.placeholderValue {
            composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: prior.count))
        }
        composer.typeText(draft)
        XCTAssertEqual(composer.value as? String, draft)
    }

    /// Intentionally uses only 1.3 controls. Run on each revision with the same sample.
    @MainActor func testMemohBaseline() {
        let app = memohApp()
        let dates = app.buttons["conversation_welcome"]
        visible(dates)
        visible(app.buttons["conversation_budget"])
        let candidate = app.descendants(matching: .any).matching(identifier: "chatTitleSearch").firstMatch.exists
        capture(app, "Memoh-Baseline-01-Chats")
        dates.tap()
        visible(app.textFields["messageComposer"])
        visible(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Leave the afternoon free")).firstMatch)
        capture(app, "Memoh-Baseline-02-Conversation")
        if candidate {
            visible(app.staticTexts["chatReadingTitle"])
            XCTAssertEqual(app.staticTexts["chatReadingTitle"].label, "Kyoto · travel dates")
        }
    }

    @MainActor func testMemohFind() throws {
        let app = memohApp()
        let search = app.descendants(matching: .any).matching(identifier: "chatTitleSearch").firstMatch
        let older = app.buttons["loadOlderChats"]
        let garden = app.buttons["conversation_garden"]
        let dates = app.buttons["conversation_welcome"]
        let terminal = app.staticTexts["No matching titles"]
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'conversation_'"))
        let query = "  GaRDeN  "
        visible(dates)
        visible(search)
        if UIDevice.current.userInterfaceIdiom == .phone {
            let heading = app.staticTexts["chatsHeading"]
            visible(heading)
            XCTAssertEqual(heading.label, "Chats")
            XCTAssertLessThan(heading.frame.maxY, search.frame.minY)
        }
        capture(app, "Memoh-Find-00-Chats")
        search.tap(); search.typeText("  ")
        XCTAssertTrue(dates.isHittable, "Whitespace alone should still browse the current page")
        search.typeText("GaRDeN "); search.typeText(" "); search.typeText("\n")
        visible(app.staticTexts["No matches yet"])
        visible(older)
        XCTAssertEqual(rows.count, 0)
        XCTAssertFalse(terminal.exists)
        XCTAssertFalse(app.staticTexts["No chats yet"].exists)
        XCTAssertEqual(try app.fixtureRequestCount("chats:kyoto-older"), 0)
        capture(app, "Memoh-Find-01-MoreTitles")
        older.tap()
        visible(garden)
        XCTAssertTrue(garden.label.contains("Kyoto · garden shortlist"))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(search.value as? String, query)
        XCTAssertFalse(older.exists)
        capture(app, "Memoh-Find-02-Garden")
        garden.tap()
        visible(app.staticTexts["Start with the moss paths at Honen-in."])
        let composer = app.textFields["messageComposer"]
        visible(composer)
        XCTAssertFalse(app.buttons["jumpToLatest"].exists)
        if UIDevice.current.userInterfaceIdiom == .pad {
            visible(search)
            XCTAssertLessThan(search.frame.maxX, composer.frame.minX)
            capture(app, "Memoh-Find-03-Sidebar")
        } else {
            capture(app, "Memoh-Find-03-ShortChat")
            let heading = app.staticTexts["chatReadingTitle"]
            visible(heading)
            XCTAssertEqual(heading.label, "Kyoto · garden shortlist")
            let back = app.buttons["backToConversations"]
            if back.exists {
                back.tap()
            } else {
                // With the title in the reading column, UIKit labels the
                // native return button Back rather than using a bar title.
                let native = app.navigationBars.buttons.matching(NSPredicate(format: "label == 'Back' OR label == 'Chats' OR identifier == 'Back'")).firstMatch
                let button = native.exists ? native : app.navigationBars.buttons.firstMatch
                visible(button)
                XCTAssertLessThan(button.frame.midX, app.frame.width / 3)
                button.tap()
            }
        }
        visible(garden)
        XCTAssertEqual(search.value as? String, query)
        XCTAssertEqual(rows.count, 1)
        capture(app, "Memoh-Find-Returned")
        let clear = app.buttons.matching(identifier: "clearChatSearch").firstMatch
        visible(clear); clear.tap()
        visible(dates)
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), ["conversation_welcome", "conversation_budget", "conversation_studio", "conversation_briefing", "conversation_garden"])
        search.tap(); search.typeText("zzqx")
        visible(terminal)
        XCTAssertEqual(rows.count, 0)
        XCTAssertFalse(older.exists)
        XCTAssertFalse(app.staticTexts["No chats yet"].exists)
        XCTAssertEqual(try app.fixtureRequestCount("chats:first"), 1)
        XCTAssertEqual(try app.fixtureRequestCount("chats:kyoto-older"), 1)
        capture(app, "Memoh-Find-04-NoMatchingTitles")
        clear.tap()
        visible(dates)
    }

    @MainActor func testMemohChatRetries() throws {
        let app = memohApp("memoh-chats")
        let first = app.buttons["retryLoadingChats"]
        visible(first)
        XCTAssertEqual(first.label, "Retry loading chats")
        XCTAssertFalse(app.staticTexts["No chats yet"].exists)
        capture(app, "Memoh-ListRetry-01-FirstPage")
        first.tap()
        let dates = app.buttons["conversation_welcome"]
        visible(dates)
        let search = app.descendants(matching: .any).matching(identifier: "chatTitleSearch").firstMatch
        search.tap(); search.typeText("dates\n")
        let older = app.buttons["loadOlderChats"]
        visible(older); older.tap()
        let retry = app.buttons["retryLoadingOlderChats"]
        visible(retry)
        XCTAssertEqual(retry.label, "Retry loading older chats")
        XCTAssertTrue(dates.isHittable)
        XCTAssertFalse(older.exists)
        capture(app, "Memoh-ListRetry-02-OlderPage")
        retry.tap()
        gone(retry)
        waitForCount("chats:kyoto-older", 2, in: app)
        XCTAssertEqual(search.value as? String, "dates")
        XCTAssertFalse(older.exists)
        app.buttons["clearChatSearch"].firstMatch.tap()
        XCTAssertTrue(app.buttons["conversation_garden"].waitForExistence(timeout: 10))
        XCTAssertEqual(try app.fixtureRequestCount("chats:first"), 2)
        XCTAssertEqual(try app.fixtureRequestCount("chat:mutations"), 0)
    }

    @MainActor func testMemohSwitch() async throws {
        let app = memohApp("memoh-switch")
        let search = app.descendants(matching: .any).matching(identifier: "chatTitleSearch").firstMatch
        let agent = app.buttons["agentPickerMenu"].firstMatch
        func holdPage(_ attempt: Int) {
            visible(app.buttons["conversation_welcome"])
            search.tap(); search.typeText("garden\n")
            let more = app.buttons["loadOlderChats"]
            visible(more); more.tap()
            waitForCount("page:waiting", attempt, in: app)
        }
        holdPage(1)
        agent.tap(); app.buttons["Mika"].tap()
        visible(app.staticTexts["No chats yet"])
        try await advance("release")
        waitForCount("page:released", 1, in: app)
        XCTAssertFalse(app.buttons["conversation_garden"].exists)
        visible(search)
        XCTAssertTrue((search.value as? String ?? "").isEmpty)
        agent.tap(); app.buttons["Atlas"].tap()
        holdPage(2)
        app.buttons["workspacePicker"].tap()
        app.buttons["manageAccounts"].tap()
        visible(app.buttons["addAccount"])
        app.buttons["addAccount"].tap()
        app.signInToFixture(username: "fixture-two", useAccessToken: true)
        let second = app.buttons.matching(NSPredicate(format: "identifier == 'conversation_welcome' AND label CONTAINS 'Second account conversation'")).firstMatch
        visible(second)
        try await advance("release")
        waitForCount("page:released", 2, in: app)
        visible(second)
        visible(search)
        XCTAssertTrue((search.value as? String ?? "").isEmpty)
        XCTAssertFalse(app.buttons["conversation_garden"].exists)
        XCTAssertFalse(app.buttons["conversation_briefing"].exists)
        XCTAssertFalse(app.buttons["loadOlderChats"].exists)
        capture(app, "Memoh-Switch-SecondAccount")
    }

    @MainActor func testMemohRecover() async throws {
        let app = memohApp("memoh-recover")
        let budget = app.buttons["conversation_budget"]
        visible(budget); budget.tap()
        let first = app.buttons["retryLoadingMessages"]
        visible(first)
        XCTAssertEqual(first.label, "Retry loading messages")
        XCTAssertFalse(app.staticTexts["What’s on your mind?"].exists)
        XCTAssertEqual(try app.fixtureRequestCount("history:latest"), 1)
        capture(app, "Memoh-Recover-01-LatestFailed")
        first.tap()
        let latest = app.staticTexts["Friday still fits the budget."]
        visible(latest)
        let composer = app.textFields["messageComposer"]
        let draft = "Compare Friday too"
        enterDraft(draft, in: composer)
        app.buttons["hideChatKeyboard"].tap()
        let transcript = app.descendants(matching: .any).matching(identifier: "chatTranscript").firstMatch
        let earlier = app.buttons["loadEarlierMessages"]
        for _ in 0..<12 {
            if earlier.isHittable { break }
            transcript.swipeDown(velocity: .fast)
        }
        visible(earlier)
        let boundary = app.staticTexts.matching(NSPredicate(format: "label == %@", "What is the budget for day 1?"))
        visible(boundary.firstMatch)
        earlier.tap()
        let retry = app.buttons["retryLoadingEarlierMessages"]
        visible(retry)
        XCTAssertEqual(retry.label, "Retry loading earlier messages")
        XCTAssertTrue(boundary.firstMatch.isHittable)
        XCTAssertEqual(composer.value as? String, draft)
        XCTAssertEqual(try app.fixtureRequestCount("history:101"), 1)
        capture(app, "Memoh-Recover-02-EarlierFailed")
        let anchor = boundary.firstMatch.frame.midY
        retry.tap()
        gone(retry)
        waitForCount("history:101", 2, in: app)
        gone(app.descendants(matching: .any).matching(identifier: "earlierPageProgress").firstMatch)
        XCTAssertFalse(retry.exists)
        visible(boundary.firstMatch)
        XCTAssertEqual(boundary.firstMatch.frame.midY, anchor, accuracy: 44, "Prepending lost the visible turn")
        let jump = app.buttons["jumpToLatest"]
        visible(jump)
        XCTAssertEqual(jump.label, "Jump to latest")
        let old = app.staticTexts["Start with the train fare."]
        if !old.isHittable { transcript.swipeDown() }
        visible(old)
        XCTAssertEqual(boundary.count, 1)
        XCTAssertFalse(earlier.exists)
        XCTAssertEqual(composer.value as? String, draft)
        XCTAssertEqual(try app.fixtureRequestCount("history:latest"), 2, "Earlier retry must not reload the newest page")
        XCTAssertEqual(try app.fixtureRequestCount("/ui-api/bots/atlas/messages"), 4)
        XCTAssertEqual(try app.fixtureRequestCount("chat:mutations"), 0)
        capture(app, "Memoh-Recover-03-EarlierRestored")
        jump.tap()
        capture(app, "Memoh-Recover-04-AfterJump")
        gone(jump)
        visible(latest)
        XCTAssertEqual(composer.value as? String, draft)
        XCTAssertEqual(try app.fixtureRequestCount("chat:mutations"), 0)
    }

    @MainActor func testMemohRefresh() async throws {
        // Test a failed latest-page refresh independently from scrolling to the
        // first day. Retry must be reachable in place with the draft intact.
        let app = memohApp("memoh-recover")
        let budget = app.buttons["conversation_budget"]
        visible(budget); budget.tap()
        let first = app.buttons["retryLoadingMessages"]
        visible(first); first.tap()
        let latest = app.staticTexts["Friday still fits the budget."]
        visible(latest)
        let composer = app.textFields["messageComposer"]
        let draft = "Compare Friday too"
        // Each scenario runs on a fresh device, without the earlier case's saved draft.
        visible(composer)
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        if composer.value as? String != draft { composer.typeText(draft) }
        capture(app, "Memoh-Refresh-00-Draft")
        XCTAssertEqual(composer.value as? String, draft)
        app.buttons["hideChatKeyboard"].tap()
        gone(app.keyboards.firstMatch)
        try await advance("refresh")
        waitForCount("history:latest", 3, in: app)
        visible(first)
        capture(app, "Memoh-Refresh-01-Retry")
        visible(latest); visible(composer)
        XCTAssertLessThanOrEqual(latest.frame.maxY, first.frame.minY)
        XCTAssertLessThanOrEqual(first.frame.maxY, composer.frame.minY)
        XCTAssertEqual(composer.value as? String, draft)
        first.tap()
        waitForCount("history:latest", 4, in: app)
        gone(first); visible(latest)
        XCTAssertEqual(try app.fixtureRequestCount("history:101"), 0)
        XCTAssertEqual(composer.value as? String, draft)
        XCTAssertEqual(try app.fixtureRequestCount("chat:mutations"), 0)
        capture(app, "Memoh-Refresh-02-Restored")
    }

    @MainActor func testMemohRead() async throws {
        let app = memohApp("memoh-read")
        let studio = app.buttons["conversation_studio"]
        visible(studio); studio.tap()
        let transcript = app.descendants(matching: .any).matching(identifier: "chatTranscript").firstMatch
        let table = app.scrollViews.matching(identifier: "chat.table").firstMatch
        func cell(_ column: String) -> XCUIElement {
            table.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Row 2, " + column)).firstMatch
        }
        let region = cell("Region"), memory = cell("Memory")
        let jumps = app.buttons.matching(identifier: "jumpToLatest")
        let jump = jumps.firstMatch
        func checkRow() {
            visible(region); visible(memory)
            XCTAssertEqual(region.value as? String, "Madrid")
            XCTAssertEqual(memory.value as? String, "16 GB")
            visible(jump)
            XCTAssertEqual(jumps.count, 1)
            XCTAssertLessThan(memory.frame.maxY, jump.frame.minY)
        }
        visible(app.staticTexts["Keep the original folder until review."])
        XCTAssertFalse(jump.exists)
        let connections = try app.fixtureRequestCount("connections:first")
        for _ in 0..<5 {
            if region.isHittable { break }
            transcript.swipeDown()
        }
        visible(region)
        // Read near the top so the row also fits in the shorter keyboard viewport.
        let dy = transcript.frame.minY + 116 - region.frame.midY
        if abs(dy) > 12 {
            let start = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy < 0 ? 0.85 : 0.15))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        checkRow()
        let anchor = region.frame.midY
        if app.frame.width < 500 {
            table.swipeLeft()
            let notes = cell("Notes")
            visible(notes)
            XCTAssertEqual(notes.value as? String, "Use src for A|B tests")
            XCTAssertEqual(notes.frame.midY, anchor, accuracy: 12)
            table.swipeRight()
            checkRow()
        }
        try await advance("append")
        let appended = app.staticTexts["Reserve an hour for review."]
        XCTAssertTrue(appended.waitForExistence(timeout: 10))
        XCTAssertFalse(appended.isHittable)
        checkRow()
        XCTAssertEqual(region.frame.midY, anchor, accuracy: 16)
        XCTAssertEqual(jump.label, "Jump to latest", "A chunk is not a new reply")
        capture(app, "Memoh-Read-01-StreamingTable")
        try await advance("finish")
        XCTAssertTrue(app.buttons["sendMessage"].waitForExistence(timeout: 10))
        waitForCount("/ui-api/bots/atlas/messages", 2, in: app)
        let composer = app.textFields["messageComposer"]
        enterDraft("Check Thursday", in: composer)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        checkRow()
        XCTAssertEqual(region.frame.midY, anchor, accuracy: 24)
        XCTAssertEqual(jump.label, "Jump to latest")
        try await advance("reply")
        let fresh = app.buttons.matching(NSPredicate(format: "identifier == 'jumpToLatest' AND label == 'New reply. Jump to latest.'")).firstMatch
        visible(fresh)
        checkRow()
        XCTAssertEqual(region.frame.midY, anchor, accuracy: 24)
        XCTAssertEqual(composer.value as? String, "Check Thursday")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Your handoff plan is ready."].isHittable)
        capture(app, "Memoh-Read-02-NewReplyKeyboard")
        fresh.tap()
        visible(app.staticTexts["Your handoff plan is ready."])
        gone(jump)
        try await advance("grow")
        visible(app.staticTexts["Keep the backup for one week."])
        XCTAssertFalse(jump.exists)
        XCTAssertEqual(try app.fixtureRequestCount("connections:first"), connections, "The stream must not reconnect")
        XCTAssertEqual(try app.fixtureRequestCount("chat:mutations"), 0)
        capture(app, "Memoh-Read-03-Following")
    }

    /// Plain jump and live following can run independently of table and keyboard checks.
    @MainActor func testMemohJump() async throws {
        // Exercise the ordinary jump with larger text in dark appearance;
        // the separate keyboard/table test covers the default sizes.
        let app = memohApp("memoh-read", largeDark: true)
        let studio = app.buttons["conversation_studio"]
        if studio.waitForExistence(timeout: 10), !studio.isHittable { app.buttons["conversation_welcome"].swipeUp() }
        visible(studio); studio.tap()
        let latest = app.staticTexts["Keep the original folder until review."]
        let jump = app.buttons["jumpToLatest"]
        visible(latest)
        XCTAssertFalse(jump.exists)
        let transcript = app.descendants(matching: .any).matching(identifier: "chatTranscript").firstMatch
        transcript.swipeDown()
        visible(jump)
        XCTAssertEqual(jump.label, "Jump to latest")
        XCTAssertFalse(latest.isHittable)
        capture(app, "Memoh-Jump-01-Reading")
        jump.tap()
        visible(latest); gone(jump)
        try await advance("append")
        visible(app.staticTexts["Reserve an hour for review."])
        XCTAssertFalse(jump.exists)
        capture(app, "Memoh-Jump-02-CaughtUp")
    }

    @MainActor func testMemohLargeDark() {
        let app = memohApp(largeDark: true)
        visible(app.buttons["conversation_welcome"])
        visible(app.descendants(matching: .any).matching(identifier: "chatTitleSearch").firstMatch)
        capture(app, "Memoh-LargeDark-01-Chats")
        let studio = app.buttons["conversation_studio"]
        if !studio.isHittable { app.swipeUp() }
        visible(studio); studio.tap()
        visible(app.buttons["Allow once"])
        visible(app.buttons["Decline"])
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Waiting for your response'")).firstMatch.waitForExistence(timeout: 10))
        visible(app.textFields["messageComposer"])
        capture(app, "Memoh-LargeDark-02-Approval")
    }

    /// The two adjacent native sizes straddle 1.5× default body text. Report
    /// the UIFont metric rather than describing either as an exact 150% zoom.
    @MainActor func testMemohSplit() throws { try checkDecisionPane(size: .extraExtraExtraLarge) }
    @MainActor func testMemohSplitLarge() throws { try checkDecisionPane(size: .accessibilityMedium) }

    @MainActor private func checkDecisionPane(size: UIContentSizeCategory) throws {
        let app = memohApp("memoh-split", size: size)
        let studio = app.buttons["conversation_studio"]
        if studio.waitForExistence(timeout: 10), !studio.isHittable { app.buttons["conversation_welcome"].swipeUp() }
        visible(studio); studio.tap()
        let transcript = app.descendants(matching: .any).matching(identifier: "chatTranscript").firstMatch
        let files = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Studio notes.md'")).firstMatch
        let menu = app.buttons["chatSplitView"]
        let divider = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Resize split view'")).firstMatch
        visible(menu)
        if !divider.exists {
            menu.tap()
            let add = app.buttons.matching(NSPredicate(format: "identifier == 'addPane_files' OR label == 'Files'")).firstMatch
            visible(add); add.tap()
        }
        visible(files); visible(divider)
        XCTAssertLessThan(divider.frame.width, divider.frame.height)
        let composer = app.textFields["messageComposer"]
        if transcript.frame.width > 301 {
            let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 245 - transcript.frame.width, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        let width = transcript.frame.width
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: UITraitCollection(preferredContentSizeCategory: size)).pointSize
        let prefix = "Memoh-Split-\(Int(width.rounded()))pt-Body\(Int(body.rounded()))"
        capture(app, prefix + "-01-Approval")
        XCTAssertEqual(width, 300, accuracy: 1)
        let approval = app.buttons["Allow once"], decline = app.buttons["Decline"]
        let stop = app.buttons["Response controls"]
        visible(approval); visible(decline); visible(composer); visible(stop)
        transcript.swipeDown()
        let jump = app.buttons["jumpToLatest"]
        visible(jump); visible(composer)
        capture(app, prefix + "-02-Reading")
        visible(approval); visible(decline); visible(stop)
        let context = app.staticTexts["approvalRequestContext"]
        visible(context)
        XCTAssertEqual(context.label, "May I save the comparison in Studio?")
        XCTAssertLessThanOrEqual(context.frame.maxY, min(approval.frame.minY, decline.frame.minY))
        XCTAssertEqual(app.buttons.matching(identifier: "Allow once").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "jumpToLatest").count, 1)
        XCTAssertEqual(jump.label, "Jump to latest")
        XCTAssertLessThanOrEqual(max(approval.frame.maxY, decline.frame.maxY), jump.frame.minY + 2)
        XCTAssertEqual(jump.frame.midY, composer.frame.midY, accuracy: 8)
        XCTAssertGreaterThan(jump.frame.minX, composer.frame.maxX)
        XCTAssertGreaterThanOrEqual(jump.frame.minX, stop.frame.maxX)
        let controls = [approval, decline, stop, jump]
        for (index, button) in controls.enumerated() {
            XCTAssertTrue(button.isEnabled)
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.5)
            XCTAssertTrue(app.frame.contains(button.frame))
            for other in controls.dropFirst(index + 1) { XCTAssertFalse(button.frame.intersects(other.frame)) }
        }
        jump.tap()
        visible(approval); gone(jump)
        visible(decline); visible(stop); visible(composer)
        let original = app.staticTexts["May I save the comparison in Studio?"]
        visible(original)
        XCTAssertFalse(context.exists)
        XCTAssertTrue(approval.isEnabled && decline.isEnabled)
        XCTAssertEqual(app.buttons.matching(identifier: "Allow once").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "Decline").count, 1)
        XCTAssertEqual(try app.fixtureRequestCount("chat:mutations"), 0)
        capture(app, prefix + "-03-AfterJump")
        menu.tap(); app.buttons["Chat only"].tap()
        gone(divider)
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
