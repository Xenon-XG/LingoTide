import XCTest

/// Optional simulator-only end-to-end path. Scripts/xcode-check.sh stages the
/// signed-16 public synthetic clip and SHA-verified real pack on a disposable
/// simulator. The launch flag cannot select a physical microphone.
final class TinglanModelUITests: XCTestCase {
    private func element(_ app:XCUIApplication,_ id:String) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    private func capture(_ title:String) {
        let image = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        image.name = "实模型 · 合成输入 · "+title
        image.lifetime = .keepAlways
        add(image)
    }
    func testSyntheticWaveThroughActualLocalModels() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-TinglanModelUITest","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        XCTAssertTrue(element(app,"test.realModels").waitForExistence(timeout:10))
        let next = element(app,"home.probe")
        if !next.waitForExistence(timeout:60),element(app,"home.prepare").exists {
            throw XCTSkip("No verified simulator pack. Run Scripts/xcode-check.sh with a model folder.")
        }
        XCTAssertTrue(next.waitForExistence(timeout:15),"Simulator setup did not become ready")
        capture("00 模型就绪")
        let box = element(app,"home.consent")
        if !box.isHittable { app.swipeUp() }
        box.coordinate(withNormalizedOffset:CGVector(dx:0.9,dy:0.5)).tap()
        waitEnabled(next)
        next.tap()
        let start = element(app,"probe.start")
        waitEnabled(start)
        capture("01 试麦")
        start.tap()
        let recording = element(app,"meeting.pause").waitForExistence(timeout:120)
        if !recording { capture("未能进入会议") }
        XCTAssertTrue(recording, "Verified pack did not open the meeting")
        let cards = app.descendants(matching: .any)
        let chinese = cards.matching(NSPredicate(format:"identifier == %@ AND (label CONTAINS %@ OR label CONTAINS %@) AND label CONTAINS[c] %@",
            "caption.final","早上","大家","morning")).firstMatch
        let hasChinese = chinese.waitForExistence(timeout:45)
        capture(hasChinese ? "02 中文译英语" : "未找到中文定稿")
        XCTAssertTrue(hasChinese,"No Chinese original and English translation in a finalized card")
        let english = cards.matching(NSPredicate(format:"identifier == %@ AND label CONTAINS[c] %@ AND label CONTAINS %@",
            "caption.final","report","报告")).firstMatch
        let hasEnglish = english.waitForExistence(timeout:45)
        capture(hasEnglish ? "03 英语译中文" : "未找到英文定稿")
        XCTAssertTrue(hasEnglish,"No English original and Chinese translation in a finalized card")
        XCTAssertTrue(element(app,"meeting.pause").exists, "Input stopped before the user ended the meeting")
        XCTAssertFalse(element(app,"meeting.notice").exists)
        element(app,"meeting.end").tap()
        tapConfirmation(app, id: "meeting.confirmEnd", labels: ["结束并回看"])
        let clear = element(app,"review.clear")
        XCTAssertTrue(clear.waitForExistence(timeout:45))
        capture("04 本场回看")
        XCTAssertFalse(element(app,"meeting.notice").exists, "Unexpected input or engine failure during review")
        clear.tap()
        tapConfirmation(app, id: "review.confirmClear", labels: ["清空并返回"])
        XCTAssertTrue(element(app,"home.probe").waitForExistence(timeout:10))
        XCTAssertFalse(element(app,"caption.final").exists)
        #else
        throw XCTSkip("Synthetic source is enabled on the simulator only.")
        #endif
    }
}
