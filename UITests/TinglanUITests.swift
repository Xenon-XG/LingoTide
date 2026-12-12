import XCTest

extension XCTestCase {
    func waitEnabled(_ element: XCUIElement, timeout: TimeInterval = 12,
                     file: StaticString = #filePath, line: UInt = #line) {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, file: file, line: line)
    }


    /// Use the same visible, full-width consent action as a participant.
    /// Never rely on a fixed point inside a localized system switch.
    func acknowledgeAndOpenProbe(_ app: XCUIApplication,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let next = app.buttons.matching(identifier: "home.probe").firstMatch
        let consent = app.buttons.matching(identifier: "home.consent").firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertFalse(next.isEnabled, "Consent must default to off", file: file, line: line)
        waitEnabled(consent, file: file, line: line)
        if !consent.isHittable { app.swipeUp() }
        XCTAssertTrue(consent.isHittable, "Cannot reach consent", file: file, line: line)
        XCTAssertEqual(consent.value as? String, "未确认", file: file, line: line)
        consent.tap()
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"), object: next)
        guard XCTWaiter.wait(for: [ready], timeout: 15) == .completed else {
            let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            picture.name = "已点按确认 · 试麦不可用"
            picture.lifetime = .keepAlways
            add(picture)
            XCTFail("Probe unavailable after consent", file: file, line: line)
            return
        }
        XCTAssertEqual(consent.value as? String, "已确认", file: file, line: line)
        next.tap()
    }

    /// iOS can expose a transition snapshot and the live button with the same label.
    /// Scope the action to the presented alert and tap only a visible matching control.
    func tapConfirmation(_ app: XCUIApplication, id: String, labels: [String],
                         file: StaticString = #filePath, line: UInt = #line) {
        let alert = app.alerts.firstMatch
        guard alert.waitForExistence(timeout: 10) else {
            XCTFail("Confirmation not presented for \(id)", file: file, line: line)
            return
        }
        let query = alert.buttons.matching(NSPredicate(format: "identifier == %@ OR label IN %@", argumentArray: [id, labels]))
        guard query.firstMatch.waitForExistence(timeout: 8),
              let action = query.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
            let visible = alert.buttons.allElementsBoundByIndex.map { $0.label }
            XCTFail("Missing \(id). Alert actions: \(visible)", file: file, line: line)
            return
        }
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "确认操作 · " + id
        picture.lifetime = .keepAlways
        add(picture)
        action.tap()
    }
}

final class TinglanUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-TinglanUITest","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]+extra
        app.launch()
        return app
    }
    private func capture(_ label: String) {
        let picture = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        picture.name = "合成输入 · "+label
        picture.lifetime = .keepAlways
        add(picture)
    }
    private func element(_ app: XCUIApplication,_ id: String) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    private func tap(_ app: XCUIApplication,_ id: String, timeout: Double = 5) {
        let target = element(app,id)
        XCTAssertTrue(target.waitForExistence(timeout:timeout),"Missing \(id)")
        if !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.isEnabled,"Disabled \(id)")
        target.tap()
    }
    func testFirstLaunchWithoutOverrides() {
        let app = XCUIApplication()
        app.launch()
        let prepare = element(app, "home.prepare")
        XCTAssertTrue(prepare.waitForExistence(timeout: 15))
        XCTAssertTrue(prepare.isEnabled)
        XCTAssertFalse(element(app, "home.probe").exists)
        XCTAssertFalse(element(app, "test.synthetic").exists)
        XCTAssertFalse(element(app, "test.realModels").exists)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "正常启动 · 模型尚未准备"
        picture.lifetime = .keepAlways
        add(picture)
    }
    func testMainEntryAndReview() {
        let app = launch()
        let first = element(app,"home.probe")
        XCTAssertTrue(first.waitForExistence(timeout:5))
        XCTAssertFalse(first.isEnabled)
        capture("01 会前")
        acknowledgeAndOpenProbe(app)
        waitEnabled(element(app,"probe.start"))
        capture("02 试麦")
        tap(app,"probe.start")
        XCTAssertTrue(element(app,"caption.final").waitForExistence(timeout:9))
        capture("03 字幕")
        tap(app,"meeting.reading")
        func preview(_ size: String, _ mode: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier == %@ AND label CONTAINS %@ AND label CONTAINS %@",
                "reading.preview", size, mode)).firstMatch
        }
        XCTAssertTrue(preview("标准", "双语").waitForExistence(timeout: 10))
        let large = app.buttons["特大"]
        waitEnabled(large)
        large.tap()
        XCTAssertTrue(preview("特大", "双语").waitForExistence(timeout: 8))
        let translatedOnly = app.buttons["仅译文"]
        waitEnabled(translatedOnly)
        translatedOnly.tap()
        XCTAssertTrue(preview("特大", "仅译文").waitForExistence(timeout: 8))
        capture("04 特大 · 仅译文")
        tap(app,"reading.done")
        tap(app,"meeting.pause")
        waitEnabled(element(app,"meeting.resume"))
        capture("05 已暂停")
        tap(app,"meeting.resume")
        XCTAssertTrue(element(app,"meeting.pause").waitForExistence(timeout:6))
        tap(app,"meeting.end")
        tapConfirmation(app, id: "meeting.confirmEnd", labels: ["结束并回看"])
        XCTAssertTrue(element(app,"review.clear").waitForExistence(timeout:7))
        capture("06 回看")
        tap(app,"review.clear")
        tapConfirmation(app, id: "review.confirmClear", labels: ["清空并返回"])
        XCTAssertTrue(element(app,"home.probe").waitForExistence(timeout:5))
        XCTAssertFalse(element(app,"home.probe").isEnabled)
        XCTAssertEqual(element(app,"home.consent").value as? String, "未确认")
        XCTAssertFalse(element(app,"caption.final").exists)
    }
    func testMissingPackNeverStarts() {
        let app = launch(["-MissingModels"])
        tap(app,"home.prepare")
        XCTAssertTrue(element(app,"pack.download").waitForExistence(timeout:4))
        capture("07 缺包")
        tap(app,"pack.download")
        tapConfirmation(app, id: "pack.cancelDownload", labels: ["取消", "Cancel"])
        XCTAssertFalse(element(app,"pack.stop").exists)
        tap(app, "pack.done")
        XCTAssertTrue(element(app, "home.prepare").waitForExistence(timeout: 8))
        XCTAssertFalse(element(app,"home.probe").exists)
        XCTAssertFalse(element(app,"meeting.pause").exists)
    }
    func testDeniedMicrophone() {
        let app = launch(["-DenyMicrophone"])
        XCTAssertTrue(element(app,"home.authorize").waitForExistence(timeout:5))
        XCTAssertFalse(element(app,"home.probe").exists)
        capture("08 麦克风被拒")
    }
    func testDualRoutingAndBinding() {
        let app = launch()
        acknowledgeAndOpenProbe(app)
        tap(app,"probe.dual")
        let separate = app.buttons["分开输入"]
        XCTAssertTrue(separate.waitForExistence(timeout:5))
        if !separate.isHittable { app.swipeUp() }
        separate.tap()
        waitEnabled(element(app,"probe.start"))
        let mapping = element(app, "probe.assignment")
        XCTAssertTrue(mapping.waitForExistence(timeout: 8))
        XCTAssertTrue(mapping.label.contains("中文") && mapping.label.contains("合成输入"))
        XCTAssertTrue(mapping.label.contains("英语") && mapping.label.contains("合成耳麦"))
        app.swipeUp()
        capture("09 双设备")
        tap(app,"probe.start")
        // Each lane has its own sentence. An offscreen cell or a repeated
        // first-language caption cannot count as a second-language result.
        let cards = app.descendants(matching: .any)
        func finalized(_ original: String, _ translation: String) -> XCUIElement {
            cards.matching(NSPredicate(
                format: "identifier == %@ AND label CONTAINS %@ AND label CONTAINS %@",
                "caption.final", original, translation)).firstMatch
        }
        let first = finalized("会议下午三点开始", "The meeting starts at three")
        let second = finalized("Please send the report", "请发送报告")
        let heardChinese = first.waitForExistence(timeout: 12)
        let heardEnglish = second.waitForExistence(timeout: 12)
        capture("10 双路字幕")
        XCTAssertTrue(heardChinese, "Missing Chinese input and its English translation")
        XCTAssertTrue(heardEnglish, "Missing English input and its Chinese translation")
        XCTAssertTrue(element(app, "meeting.pause").exists)
        XCTAssertFalse(element(app, "meeting.notice").exists)
    }
    func testLargeDynamicType() {
        let app = launch(["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXL"])
        XCTAssertTrue(element(app,"home.probe").waitForExistence(timeout:5))
        app.swipeUp()
        XCTAssertTrue(element(app, "home.consent").isHittable)
        XCTAssertFalse(element(app, "home.probe").isEnabled)
        capture("11 辅助字号")
    }
}
