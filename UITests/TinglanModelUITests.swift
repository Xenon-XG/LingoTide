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
        acknowledgeAndOpenProbe(app)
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
        XCTAssertFalse(element(app, "home.probe").isEnabled)
        XCTAssertEqual(element(app, "home.consent").value as? String, "未确认")
        XCTAssertFalse(element(app,"caption.final").exists)
        #else
        throw XCTSkip("Synthetic source is enabled on the simulator only.")
        #endif
    }
}

extension TinglanModelUITests {
    private func launchExtra(_ pair:String,flags:[String],english:Bool = false) throws -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-TinglanModelUITest","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]+flags
        app.launch()
        XCTAssertTrue(element(app,"test.realModels").waitForExistence(timeout:15))
        waitEnabled(element(app,"home.languages"),timeout:30)
        element(app,"home.languages").tap()
        let choice = element(app,"languages."+pair)
        waitEnabled(choice,timeout:80)
        if !choice.isHittable { app.swipeUp() }
        choice.tap()
        XCTAssertTrue(element(app,"home.probe").waitForExistence(timeout:90),"Missing optional test pack")
        acknowledgeAndOpenProbe(app)
        if english {
            let button = app.buttons["英语"].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout:12))
            if !button.isHittable { app.swipeUp() }
            button.tap()
        }
        let start = element(app,"probe.start")
        waitEnabled(start)
        start.tap()
        if !element(app,"meeting.pause").waitForExistence(timeout:110) {
            capture("多语引擎未打开")
            XCTFail("Failed to start real models for \(pair)")
        }
        return app
    }
    private func caption(_ app:XCUIApplication,_ original:String,_ translation:String,_ description:String,
                         file:StaticString = #filePath,line:UInt = #line) {
        let result = app.descendants(matching:.any).matching(NSPredicate(
            format:"identifier == %@ AND label CONTAINS[c] %@ AND label CONTAINS[c] %@",
            "caption.final",original,translation)).firstMatch
        let ok = result.waitForExistence(timeout:45)
        capture(ok ? description : "未找到 "+description)
        XCTAssertTrue(ok,description,file:file,line:line)
    }
    private func closeExtra(_ app:XCUIApplication) {
        XCTAssertFalse(element(app,"meeting.notice").exists)
        element(app,"meeting.end").tap()
        tapConfirmation(app,id:"meeting.confirmEnd",labels:["结束并回看"])
        waitEnabled(element(app,"review.clear"),timeout:45)
        element(app,"review.clear").tap()
        tapConfirmation(app,id:"review.confirmClear",labels:["清空并返回"])
        XCTAssertTrue(element(app,"home.probe").waitForExistence(timeout:15))
    }
    func testJapaneseAndEnglishRealModelsBothWays() throws {
        let app = try launchExtra("ja-en",flags:["-JapaneseRoom"])
        caption(app,"会議","meeting","05 日语译英语")
        caption(app,"report","金曜","06 英语译日语")
        closeExtra(app)
    }
    func testTagalogToEnglishRealModels() throws {
        let app = try launchExtra("tl-en",flags:["-TagalogRoom"])
        caption(app,"salamat","thank","07 菲律宾语译英语")
        caption(app,"tanong","question","08 菲律宾语问句")
        closeExtra(app)
    }
    func testEnglishToTagalogRealModels() throws {
        let app = try launchExtra("tl-en",flags:["-JapaneseRoom","-EnglishExcerpt"],english:true)
        caption(app,"report","Biyernes","09 英语译菲律宾语")
        closeExtra(app)
    }
}
