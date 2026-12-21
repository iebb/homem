import XCTest

extension XCUIApplication {
    nonisolated func fixtureRequestCount(_ path: String) throws -> Int {
        let data = try Data(contentsOf: URL(string: "http://127.0.0.1:18765/ui/counts")!)
        let counts = try JSONSerialization.jsonObject(with: data) as? [String: Int]
        return counts?[path] ?? 0
    }
    @MainActor func launchFixture(scenario: String = "", useAccessToken: Bool = false) {
        resetFixture(scenario: scenario)
        launchArguments.removeAll { $0 == "--ui-onboarding" }
        launchArguments.append("--ui-onboarding")
        if scenario.hasPrefix("memoh"), !launchArguments.contains("-serverURL") {
            // Use the existing saved-address preference. The UI still makes
            // the real connection to the local sample server, without typing
            // through an address keyboard that can cover the method picker.
            launchArguments += ["-serverURL", "http://127.0.0.1:18765/ui-api"]
        }
        if !launchArguments.contains("-AppleLanguages") {
            launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        }
        launch()
        signInToFixture(useAccessToken: useAccessToken)
        // Relaunch checks must restore the account created above, rather than
        // resetting onboarding and deleting it a second time.
        launchArguments.removeAll { $0 == "--ui-onboarding" }
    }
    @MainActor func signInToFixture(username fixtureUsername: String = "fixture", useAccessToken: Bool = false) {
        let custom = descendants(matching: .any).matching(identifier: "customServerSignIn").firstMatch
        XCTAssertTrue(custom.waitForExistence(timeout: 20))
        if !custom.isHittable { swipeUp() }
        custom.tap()
        let address = textFields["serverAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        let url = "http://127.0.0.1:18765/ui-api"
        let current = address.value as? String ?? ""
        if current != url {
            address.tap()
            if current.hasPrefix("http"), current != address.placeholderValue {
                address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
            }
            address.typeText(url)
        }
        guard address.value as? String == url else {
            XCTFail("The custom server must be the local UI fixture.")
            return
        }
        if useAccessToken {
            let method = buttons["serverLoginMethod"]
            XCTAssertTrue(method.waitForExistence(timeout: 10))
            if !method.isHittable { swipeUp() }
            method.tap()
            let token = secureTextFields["serverToken"]
            XCTAssertTrue(token.waitForExistence(timeout: 5))
            token.tap(); token.typeText(fixtureUsername == "fixture-two" ? "homem-local-fixture-second-token" : "homem-local-fixture-token")
        } else {
            let username = textFields["serverUsername"]
            if !username.isHittable { swipeUp() }
            username.tap(); username.typeText(fixtureUsername)
            let password = secureTextFields["serverPassword"]
            if !password.isHittable { swipeUp() }
            password.tap(); password.typeText("fixture-password")
        }
        let connect = buttons["connectServer"]
        // Scroll the form above the keyboard rather than swiping through
        // keyboard keys. XCTest can finish revealing a partially visible row.
        if !connect.isHittable {
            let keyboard = keyboards.firstMatch
            let screen = frame
            let bottom = keyboard.exists ? min(keyboard.frame.minY, screen.maxY) : screen.maxY
            let origin = coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: screen.width * 0.5, dy: bottom - screen.minY - 38))
            start.press(forDuration: 0.08, thenDragTo: origin.withOffset(CGVector(dx: screen.width * 0.5, dy: 94)))
        }
        connect.tap()
        XCTAssertTrue(buttons["workspacePicker"].waitForExistence(timeout: 20))
    }
    func resetFixture(scenario: String = "") {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:18765/ui/reset")!)
        request.httpMethod = "POST"
        request.httpBody = try! JSONSerialization.data(withJSONObject: ["scenario": scenario])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let ready = XCTestExpectation(description: "Reset local fixture")
        URLSession.shared.dataTask(with: request) { _, response, error in
            XCTAssertNil(error)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            ready.fulfill()
        }.resume()
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
    }
}
