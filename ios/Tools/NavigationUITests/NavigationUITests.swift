import XCTest

@MainActor
final class NavigationUITests: XCTestCase {
    private var app: XCUIApplication!

    private func start(_ language: String, route: String, scheme: String = "light") {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--demo", "--locale", language, "--ui-route", route, "--color-scheme", scheme]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    }

    private func capture(_ name: String) {
        let frame = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(data: frame.pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func require(_ element: XCUIElement, _ key: String,
                         file: StaticString = #filePath, line: UInt = #line) {
        guard element.exists || element.waitForExistence(timeout: 8) else {
            capture("failure-" + key)
            XCTFail("Missing \(key)\n\(app.debugDescription)", file: file, line: line)
            return
        }
    }

    private func tap(_ element: XCUIElement, _ key: String,
                     file: StaticString = #filePath, line: UInt = #line) {
        require(element, key, file: file, line: line)
        XCTAssertTrue(element.isHittable, "\(key) is not hittable", file: file, line: line)
        element.tap()
    }

    private func nativeTab(_ id: String, _ label: String) -> XCUIElement {
        let predicate = NSPredicate(format: "identifier == %@ OR label == %@", "tab." + id, label)
        return app.tabBars.buttons.matching(predicate).firstMatch
    }

    private func checkMemory(_ lang: String) {
        start(lang, route: "home-aurora")
        let memory = nativeTab("memory", lang == "en" ? "Memory" : "记忆")
        let main = nativeTab("jarvis", "MemoraX Work")
        let category = app.buttons["memory.category.projects"]
        let map = app.buttons["memory.map"]
        let back = app.buttons["memory.back"]
        let search = app.textFields["memory.search"]
        let heading = app.staticTexts[lang == "en" ? "Projects" : "项目"]
        require(app.buttons["home.newChat"], "home")
        capture(lang + "-memory-01-home")
        tap(memory, "native-memory-tab")
        require(category, "overview-projects")
        require(search, "overview-search")
        XCTAssertFalse(map.exists)
        require(app.buttons["memory.category.people"], "overview-people")
        require(app.buttons["memory.category.tasks"], "overview-tasks")
        require(app.buttons["memory.category.knowledge"], "overview-knowledge")
        XCTAssertFalse(app.buttons["memory.category.life"].exists)
        XCTAssertFalse(back.exists)
        capture(lang + "-memory-02-overview")
        tap(category, "projects-category")
        require(back, "projects-back")
        require(heading, "projects-title")
        XCTAssertTrue(search.waitForNonExistence(timeout: 4))
        XCTAssertFalse(category.exists)
        capture(lang + "-memory-03-category")
        XCTAssertTrue(memory.isSelected, "The tapped tab must already be selected")
        // Use the native tab again, never the in-page back button.
        tap(memory, "reselect-memory")
        require(category, "restored-projects-card")
        require(search, "restored-overview-search")
        XCTAssertFalse(map.exists)
        XCTAssertTrue(back.waitForNonExistence(timeout: 4))
        XCTAssertTrue(memory.isSelected)
        capture(lang + "-memory-04-restored")
        // Switching tabs normally must not reset the current memory category.
        tap(category, "reopen-projects")
        require(back, "projects-before-switch")
        tap(main, "native-home-tab")
        require(app.buttons["home.newChat"], "home-after-switch")
        tap(memory, "return-to-memory")
        require(back, "preserved-projects")
        require(heading, "preserved-title")
        XCTAssertFalse(search.exists)
        XCTAssertFalse(category.exists)
        capture(lang + "-memory-05-preserved")
    }

    private func checkNewChat(_ lang: String) {
        start(lang, route: "home-chat")
        let title = app.buttons["home.newChat"]
        let phrase = lang == "en" ? "How do we prevent duplicate sends?" : "断网后怎样避免重复提交？"
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", phrase)).firstMatch
        let welcome = app.staticTexts[lang == "en" ? "What’s on your mind?" : "今天聊点什么？"]
        let demo = app.staticTexts[lang == "en" ? "Local demo · No data sent" : "本机演示 · 不会发送到 Mac"]
        require(title, "new-chat")
        require(message, "existing-transcript")
        XCTAssertFalse(welcome.exists)
        capture(lang + "-chat-01-existing")
        tap(title, "home.newChat")
        require(welcome, "landing-title")
        require(demo, "landing-demo")
        XCTAssertTrue(message.waitForNonExistence(timeout: 4))
        XCTAssertTrue(nativeTab("jarvis", "MemoraX Work").isSelected)
        capture(lang + "-chat-02-landing")
    }

    // The native transitions can continue after XCTest reports the app idle.
    // Require the destination first and leave its glass transition out of the image.
    private func settledCapture(_ name: String, after anchor: XCUIElement) {
        require(anchor, name)
        let deadline = Date().addingTimeInterval(5)
        var frame = anchor.frame
        var since = Date()
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            let next = anchor.frame
            if !next.isEmpty && next == frame && Date().timeIntervalSince(since) > 0.8 {
                capture(name)
                return
            }
            if next != frame { frame = next; since = Date() }
        }
        XCTFail("Transition did not settle at " + name)
    }

    func testPeopleDark() {
        start("zh", route: "memory-overview", scheme: "dark")
        let map = app.buttons["memory.map"]
        let person = app.buttons["memory.category.people"]
        require(person, "people-category")
        XCTAssertFalse(map.exists)
        settledCapture("zh-memory-overview", after: person)
        tap(person, "people-category")
        settledCapture("zh-people-category", after: map)
        XCTAssertFalse(app.textFields["memory.search"].exists)
        tap(map, "people-map")
        let nodes = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "people.node."))
        require(nodes.firstMatch, "people-nodes")
        XCTAssertEqual(nodes.count, 5)
        settledCapture("zh-people-map", after: nodes.firstMatch)
        tap(nodes.element(boundBy: 2), "select-third")
        XCTAssertTrue(nodes.element(boundBy: 2).isSelected)
        settledCapture("zh-selected", after: nodes.element(boundBy: 2))
        tap(app.buttons["people.layout"], "list")
        require(app.textFields["people.search"], "list-search")
        settledCapture("zh-list", after: app.textFields["people.search"])
        tap(app.buttons["people.layout"], "map")
        tap(app.segmentedControls.buttons["亲人"], "family")
        XCTAssertEqual(nodes.count, 2)
        settledCapture("zh-family", after: nodes.firstMatch)
        tap(app.buttons["xmark"], "close")
        require(map, "still-in-people")
        tap(app.buttons["memory.back"], "go-back")
        require(person, "back-to-memory")
        XCTAssertFalse(map.exists)
    }

    func testPeopleLight() {
        start("en", route: "memory-people")
        require(app.buttons["people.layout"], "map")
        settledCapture("en-people-map", after: app.buttons["people.layout"])
        tap(app.buttons["people.info"], "frequency")
        settledCapture("en-legend", after: app.staticTexts["Contact frequency"])
    }

    func testRepeatedDarkNavigation() {
        start("zh", route: "home-aurora", scheme: "dark")
        require(app.buttons["home.newChat"], "initial-home")
        XCTAssertTrue(nativeTab("jarvis", "MemoraX Work").isSelected)
        let stops = [
            ("memory", "记忆", "memory.category.projects"),
            ("settings", "设置", "settings.connection"),
            ("jarvis", "MemoraX Work", "home.newChat")
        ]
        for lap in 1...4 {
            for (key, label, anchor) in stops {
                XCTContext.runActivity(named: "Dark lap \(lap) of 4: \(key)") { _ in
                    let tab = nativeTab(key, label)
                    tap(tab, "dark-\(lap)-\(key)")
                    XCTAssertEqual(app.state, .runningForeground)
                    XCTAssertTrue(tab.isSelected, "Expected \(key) on lap \(lap)")
                    require(app.buttons[anchor], "dark-\(lap)-\(anchor)")
                    XCTAssertEqual(app.state, .runningForeground)
                }
            }
        }
        require(app.staticTexts["今天聊点什么？"], "final-landing")
        capture("zh-dark-04-home")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testMemoryChinese() { checkMemory("zh") }
    func testMemoryEnglish() { checkMemory("en") }
    func testNewChatChinese() { checkNewChat("zh") }
    func testNewChatEnglish() { checkNewChat("en") }
}
