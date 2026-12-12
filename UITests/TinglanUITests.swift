import XCTest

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
    private func consent(_ app: XCUIApplication) {
        let box = element(app,"home.consent")
        XCTAssertTrue(box.waitForExistence(timeout:5))
        if !box.isHittable { app.swipeUp() }
        box.coordinate(withNormalizedOffset: CGVector(dx:0.90,dy:0.5)).tap()
        tap(app,"home.probe")
    }
    private func waitEnabled(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND enabled == true"),object:element)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:8),.completed)
    }
    func testMainEntryAndReview() {
        let app = launch()
        let first = element(app,"home.probe")
        XCTAssertTrue(first.waitForExistence(timeout:5))
        XCTAssertFalse(first.isEnabled)
        capture("01 会前")
        consent(app)
        waitEnabled(element(app,"probe.start"))
        capture("02 试麦")
        tap(app,"probe.start")
        XCTAssertTrue(element(app,"caption.final").waitForExistence(timeout:9))
        capture("03 字幕")
        tap(app,"meeting.reading")
        XCTAssertTrue(app.buttons["特大"].waitForExistence(timeout:5))
        app.buttons["特大"].tap()
        app.buttons["仅译文"].tap()
        capture("04 大字")
        tap(app,"reading.done")
        tap(app,"meeting.pause")
        waitEnabled(element(app,"meeting.resume"))
        capture("05 已暂停")
        tap(app,"meeting.resume")
        XCTAssertTrue(element(app,"meeting.pause").waitForExistence(timeout:6))
        tap(app,"meeting.end")
        XCTAssertTrue(app.buttons["结束并回看"].waitForExistence(timeout:4))
        app.buttons["结束并回看"].tap()
        XCTAssertTrue(element(app,"review.clear").waitForExistence(timeout:7))
        capture("06 回看")
        tap(app,"review.clear")
        app.buttons["清空并返回"].tap()
        XCTAssertTrue(element(app,"home.probe").waitForExistence(timeout:5))
        XCTAssertFalse(element(app,"home.probe").isEnabled)
        XCTAssertFalse(element(app,"caption.final").exists)
    }
    func testMissingPackNeverStarts() {
        let app = launch(["-MissingModels"])
        tap(app,"home.prepare")
        XCTAssertTrue(element(app,"pack.download").waitForExistence(timeout:4))
        capture("07 缺包")
        tap(app,"pack.download")
        XCTAssertTrue(app.buttons["取消"].waitForExistence(timeout:5))
        app.buttons["取消"].tap()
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
        consent(app)
        tap(app,"probe.dual")
        let separate = app.buttons["分开输入"]
        XCTAssertTrue(separate.waitForExistence(timeout:5))
        if !separate.isHittable { app.swipeUp() }
        separate.tap()
        waitEnabled(element(app,"probe.start"))
        capture("09 双设备")
        tap(app,"probe.start")
        XCTAssertTrue(element(app,"caption.final").waitForExistence(timeout:9))
        capture("10 双路字幕")
    }
    func testLargeDynamicType() {
        let app = launch(["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXL"])
        XCTAssertTrue(element(app,"home.probe").waitForExistence(timeout:5))
        app.swipeUp()
        capture("11 辅助字号")
    }
}
