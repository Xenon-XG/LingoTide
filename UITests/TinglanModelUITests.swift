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
        let end = element(app,"meeting.end")
        waitEnabled(end)
        XCTAssertTrue(end.isHittable)
        end.tap()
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
    func testSaveRealCaptionsAfterPauseAndReprobe() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let locale = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchArguments = ["-TinglanModelUITest","-TwoSyntheticInputs"] + locale
        app.launch()
        func tap(_ id:String,_ timeout:Double = 20,file:StaticString = #filePath,line:UInt = #line) {
            let action = element(app,id)
            waitEnabled(action,timeout:timeout,file:file,line:line)
            if !action.isHittable { app.swipeUp() }
            XCTAssertTrue(action.isHittable,"Not visible: \(id)",file:file,line:line)
            action.tap()
        }
        XCTAssertTrue(element(app,"home.probe").waitForExistence(timeout:90))
        tap("home.retention")
        tap("retention.text")
        tap("retention.audio")
        tap("retention.apply")
        acknowledgeAndOpenProbe(app)
        waitEnabled(element(app,"probe.start"))
        XCTAssertTrue(element(app,"probe.rate").label.filter(\.isNumber).hasPrefix("16000"))
        tap("probe.start")
        waitEnabled(element(app,"meeting.pause"),timeout:110)
        XCTAssertTrue(element(app,"meeting.recording").exists)
        caption(app,"大家","morning","10 录入中文原音")
        tap("meeting.pause")
        waitEnabled(element(app,"meeting.reprobe"))
        XCTAssertFalse(element(app,"meeting.recording").exists)
        tap("meeting.reprobe")
        waitEnabled(element(app,"probe.start"))
        XCTAssertTrue(element(app,"probe.rate").label.filter(\.isNumber).hasPrefix("48000"))
        capture("11 暂停后换至合成 USB")
        tap("probe.start")
        waitEnabled(element(app,"meeting.pause"),timeout:100)
        XCTAssertTrue(element(app,"meeting.recording").exists)
        caption(app,"report","报告","12 录入英语原音")
        tap("meeting.end")
        tapConfirmation(app,id:"meeting.confirmEnd",labels:["结束并回看"])
        tap("review.save",40)
        tap("save.commit")
        XCTAssertTrue(element(app,"home.saved").waitForExistence(timeout:30))
        // The runner now snapshots the authorized tracks, replaces this
        // simulator build in place and opens history with no test device.
        capture("13 覆盖更新前已存入本机")
        app.terminate()
        #else
        throw XCTSkip("Synthetic source is enabled on the simulator only.")
        #endif
    }
}

// Runs separately after simctl install has replaced the app with the same
// bundle ID. No launch fixture, fake permissions or test storage is injected.
final class TinglanUpgradeUITests: XCTestCase {
    private func element(_ app:XCUIApplication,_ id:String) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    private func capture(_ title:String) {
        let image = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        image.name = "覆盖后 · 普通启动 · 合成历史 · "+title
        image.lifetime = .keepAlways
        add(image)
    }
    func testHistoryAndPlaybackSurviveInPlaceUpgrade() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let locale = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        func tap(_ id:String,_ timeout:Double = 20,file:StaticString = #filePath,line:UInt = #line) {
            let action = element(app,id)
            waitEnabled(action,timeout:timeout,file:file,line:line)
            if !action.isHittable { app.swipeUp() }
            XCTAssertTrue(action.isHittable,"Not visible: \(id)",file:file,line:line)
            action.tap()
        }
        // Reopen through the ordinary app without a fixture or a mock library.
        app.launchArguments = locale
        app.launch()
        XCTAssertFalse(element(app,"test.realModels").exists)
        XCTAssertFalse(element(app,"test.synthetic").exists)
        let ready = app.descendants(matching:.any).matching(NSPredicate(
            format:"identifier == %@ OR identifier == %@","home.authorize","home.probe")).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout:90),"Installed models were not ready after replacement")
        capture("13 覆盖后普通启动与模型就绪")
        tap("home.history")
        tap("history.entry")
        waitEnabled(element(app,"history.play"))
        let jumps = app.descendants(matching:.any).matching(identifier:"history.jump")
        XCTAssertTrue(jumps.firstMatch.waitForExistence(timeout:15))
        XCTAssertTrue(jumps.firstMatch.label.contains("大家") && jumps.firstMatch.label.lowercased().contains("morning"))
        let second = jumps.element(boundBy:1)
        if !second.exists || !second.isHittable { app.swipeUp() }
        XCTAssertTrue(second.waitForExistence(timeout:10))
        XCTAssertTrue(second.label.lowercased().contains("report") && second.label.contains("报告"))
        second.tap()
        waitEnabled(element(app,"history.pause"),timeout:5)
        XCTAssertNotEqual(element(app,"history.elapsed").label,"00:00")
        capture("14 无测试参数启动后从英语字幕回听")
        if element(app,"history.pause").exists { tap("history.pause") }
        verifyBackTen(app)
        element(app,"history.progress").adjust(toNormalizedSliderPosition:0)
        XCTAssertEqual(element(app,"history.elapsed").label,"00:00")
        tap("history.play")
        waitEnabled(element(app,"history.pause"),timeout:5)
        XCUIDevice.shared.press(.home)
        app.activate()
        waitEnabled(element(app,"history.play"),timeout:10)
        XCTAssertFalse(element(app,"history.pause").exists)
        capture("15 返回前台后没有自行播放")
        #else
        throw XCTSkip("The in-place install test uses a disposable simulator.")
        #endif
    }
}
