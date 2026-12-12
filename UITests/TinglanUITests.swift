import XCTest

extension XCTestCase {
    func waitEnabled(_ element: XCUIElement, timeout: TimeInterval = 12,
                     file: StaticString = #filePath, line: UInt = #line) {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, file: file, line: line)
    }


    func secondsShown(_ element:XCUIElement, file:StaticString = #filePath, line:UInt = #line) -> Int {
        let label = element.label
        let parts = label.split(separator:":").compactMap { Int($0) }
        XCTAssertTrue((2...3).contains(parts.count),"Missing clock: \(label)",file:file,line:line)
        return parts.reduce(0) { $0 * 60 + $1 }
    }
    func verifyClock(_ elapsed:XCUIElement,seconds:Int,file:StaticString = #filePath,line:UInt = #line) {
        let target = String(format:"%02d:%02d",seconds/60,seconds%60)
        let applied = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@",target),object:elapsed)
        if XCTWaiter.wait(for:[applied],timeout:4) != .completed {
            let image = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            image.name = "播放时间未更新"
            image.lifetime = .keepAlways
            add(image)
            XCTFail("Playback clock \(elapsed.label), expected \(target)",file:file,line:line)
        }
    }
    func verifyBackTen(_ app:XCUIApplication, file:StaticString = #filePath, line:UInt = #line) {
        let elapsed = app.descendants(matching:.any).matching(identifier:"history.elapsed").firstMatch
        let before = secondsShown(elapsed,file:file,line:line)
        XCTAssertGreaterThan(before,0,file:file,line:line)
        let back = app.buttons.matching(identifier:"history.back10").firstMatch
        waitEnabled(back,file:file,line:line)
        XCTAssertTrue(back.isHittable,file:file,line:line)
        back.tap()
        verifyClock(elapsed,seconds:max(0,before-10),file:file,line:line)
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
            let picture = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            picture.name = "未呈现确认 · " + id
            picture.lifetime = .keepAlways
            add(picture)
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

extension TinglanUITests {
    private func configure(_ app:XCUIApplication,text:Bool,audio:Bool) {
        tap(app,"home.retention")
        let sound = element(app,"retention.audio")
        XCTAssertTrue(sound.waitForExistence(timeout:8))
        XCTAssertEqual(sound.value as? String,"已关闭")
        XCTAssertEqual(element(app,"retention.text").value as? String,"已关闭")
        if text { tap(app,"retention.text") }
        if audio {
            tap(app,"retention.audio")
            XCTAssertEqual(sound.value as? String,"已开启")
            capture("本次留存与录音同意")
        }
        tap(app,"retention.apply")
        acknowledgeAndOpenProbe(app)
        waitEnabled(element(app,"probe.start"))
        tap(app,"probe.start")
        waitEnabled(element(app,"meeting.pause"))
        if audio { XCTAssertTrue(element(app,"meeting.recording").waitForExistence(timeout:5)) }
        else { XCTAssertFalse(element(app,"meeting.recording").exists) }
    }
    private func finishAndSave(_ app:XCUIApplication) {
        tap(app,"meeting.end")
        tapConfirmation(app,id:"meeting.confirmEnd",labels:["结束并回看"])
        waitEnabled(element(app,"review.save"),timeout:20)
        tap(app,"review.save")
        waitEnabled(element(app,"save.commit"))
        capture("存入本机历史")
        tap(app,"save.commit")
        XCTAssertTrue(element(app,"home.saved").waitForExistence(timeout:18))
    }
    private func reopen(_ app:XCUIApplication,nonce:String,damage:Bool = false) -> XCUIApplication {
        app.terminate()
        let relaunched = launch(["-HistoryNonce",nonce,"-DenyMicrophone","-MissingModels"] + (damage ? ["-CorruptTestRecording"] : []))
        XCTAssertTrue(element(relaunched,"home.prepare").waitForExistence(timeout:12))
        XCTAssertFalse(element(relaunched,"home.probe").exists)
        tap(relaunched,"home.history")
        waitEnabled(element(relaunched,"history.entry"))
        capture("重启后无权限缺模型查看历史")
        tap(relaunched,"history.entry")
        return relaunched
    }
    private func removeHistory(_ app:XCUIApplication) {
        tap(app,"history.delete")
        tapConfirmation(app,id:"history.confirmDelete",labels:["永久删除"])
        XCTAssertTrue(element(app,"history.empty").waitForExistence(timeout:10))
        XCTAssertFalse(element(app,"history.entry").exists)
        XCTAssertFalse(element(app,"history.play").exists)
    }
    func testSaveRestartPlaySeekAndDeleteWithoutMicOrModels() {
        let nonce = UUID().uuidString
        let first = launch(["-HistoryNonce",nonce])
        configure(first,text:true,audio:true)
        XCTAssertTrue(element(first,"caption.final").waitForExistence(timeout:12))
        capture("持续录音标记")
        tap(first,"meeting.pause")
        waitEnabled(element(first,"meeting.resume"))
        XCTAssertFalse(element(first,"meeting.recording").exists)
        tap(first,"meeting.resume")
        XCTAssertTrue(element(first,"meeting.recording").waitForExistence(timeout:8))
        XCTAssertTrue(first.descendants(matching:.any).matching(identifier:"caption.final").element(boundBy:2).waitForExistence(timeout:16))
        finishAndSave(first)
        let app = reopen(first,nonce:nonce)
        waitEnabled(element(app,"history.play"))
        let jump = element(app,"history.jump")
        XCTAssertTrue(jump.waitForExistence(timeout:8))
        XCTAssertTrue(jump.label.contains("会议") && jump.label.contains("meeting"))
        capture("本机历史双语回看")
        let progress = element(app,"history.progress")
        let elapsed = element(app,"history.elapsed")
        XCTAssertTrue(progress.exists)
        tap(app,"history.play")
        XCTAssertTrue(element(app,"history.pause").waitForExistence(timeout:5))
        let began = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != '00:00'"),object:elapsed)
        XCTAssertEqual(XCTWaiter.wait(for:[began],timeout:6),.completed)
        tap(app,"history.pause")
        waitEnabled(element(app,"history.play"))
        progress.adjust(toNormalizedSliderPosition:0.64)
        XCTAssertNotEqual(elapsed.label,"00:00")
        capture("播放已暂停并拖动进度")
        verifyBackTen(app)
        let length = secondsShown(element(app,"history.duration"))
        let afterBack = secondsShown(elapsed)
        tap(app,"history.forward10")
        verifyClock(elapsed,seconds:min(length,afterBack+10))
        capture("暂停时前后跳转十秒")
        progress.adjust(toNormalizedSliderPosition:0)
        verifyClock(elapsed,seconds:0)
        let target = app.descendants(matching:.any).matching(identifier:"history.jump").element(boundBy:1)
        XCTAssertTrue(target.waitForExistence(timeout:5))
        if !target.isHittable {
            if target.frame.midY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
        }
        target.tap()
        XCTAssertTrue(element(app,"history.pause").waitForExistence(timeout:5))
        XCTAssertNotEqual(elapsed.label,"00:00")
        capture("点按字幕从第二句开始回听")
        removeHistory(app)
        app.terminate()
        let clean = launch(["-HistoryNonce",nonce])
        tap(clean,"home.history")
        XCTAssertTrue(element(clean,"history.empty").waitForExistence(timeout:10))
    }
    func test605FinalsPersistAcrossTermination() {
        let nonce = UUID().uuidString
        let app = launch(["-HistoryNonce",nonce,"-SyntheticLongMeeting"])
        configure(app,text:true,audio:false)
        finishAndSave(app)
        let opened = reopen(app,nonce:nonce)
        XCTAssertTrue(element(opened,"history.count").waitForExistence(timeout:15))
        XCTAssertTrue(element(opened,"history.count").label.contains("605"))
        let head = element(opened,"history.line")
        XCTAssertTrue(head.waitForExistence(timeout:8))
        XCTAssertTrue(head.label.contains("合成记录 1") && head.label.contains("Synthetic line 1"))
        XCTAssertFalse(element(opened,"history.play").exists)
        capture("605 条定稿重启后保留第一条")
        tap(opened,"history.search")
        let query = element(opened,"history.query")
        XCTAssertTrue(query.waitForExistence(timeout:5))
        query.tap()
        query.typeText("605")
        let last = opened.descendants(matching:.any).matching(NSPredicate(format:"identifier == %@ AND label CONTAINS %@",
            "history.line","Synthetic line 605")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout:8))
        capture("历史搜索最后一条")
        removeHistory(opened)
    }
    func testDiscardAndDamageLeaveNoPlayableFile() {
        let nonce = UUID().uuidString
        let app = launch(["-HistoryNonce",nonce])
        configure(app,text:true,audio:true)
        XCTAssertTrue(element(app,"caption.final").waitForExistence(timeout:12))
        tap(app,"meeting.end")
        tapConfirmation(app,id:"meeting.confirmEnd",labels:["结束并回看"])
        tap(app,"review.clear")
        tapConfirmation(app,id:"review.confirmClear",labels:["清空并返回"])
        tap(app,"home.history")
        XCTAssertTrue(element(app,"history.empty").waitForExistence(timeout:10))
        tap(app,"history.done")
        configure(app,text:true,audio:true)
        XCTAssertTrue(element(app,"caption.final").waitForExistence(timeout:12))
        finishAndSave(app)
        let damaged = reopen(app,nonce:nonce,damage:true)
        XCTAssertTrue(element(damaged,"history.warning").waitForExistence(timeout:10))
        XCTAssertTrue(element(damaged,"history.line").exists)
        XCTAssertFalse(element(damaged,"history.play").exists)
        capture("原音损坏仍可读字幕")
        removeHistory(damaged)
    }
    func testRecoverInterruptedDraftAfterProcessTermination() {
        let nonce = UUID().uuidString
        let app = launch(["-HistoryNonce",nonce])
        configure(app,text:true,audio:true)
        XCTAssertTrue(element(app,"caption.final").waitForExistence(timeout:12))
        let open = reopen(app,nonce:nonce)
        XCTAssertTrue(element(open,"history.warning").waitForExistence(timeout:10))
        XCTAssertTrue(element(open,"history.jump").waitForExistence(timeout:6))
        waitEnabled(element(open,"history.play"))
        capture("意外退出后恢复未结束的会议")
        removeHistory(open)
    }
    func testLanguageSelectionAndExplicitDirection() {
        let app = launch()
        tap(app,"home.languages")
        waitEnabled(element(app,"languages.tl-en"))
        capture("语言组合与独立离线包")
        tap(app,"languages.tl-en")
        XCTAssertTrue(element(app,"home.languages").waitForExistence(timeout:8))
        XCTAssertTrue((element(app,"home.languages").value as? String)?.contains("菲律宾语") == true)
        acknowledgeAndOpenProbe(app)
        XCTAssertFalse(app.buttons["菲英自动"].exists)
        waitEnabled(element(app,"probe.start"))
        tap(app,"probe.start")
        let row = element(app,"caption.final")
        XCTAssertTrue(row.waitForExistence(timeout:12))
        XCTAssertTrue(row.label.contains("pulong"))
        tap(app,"meeting.pause")
        waitEnabled(element(app,"meeting.resume"))
        let english = app.buttons["英语"].firstMatch
        XCTAssertTrue(english.waitForExistence(timeout:5))
        english.tap()
        capture("暂停切换菲英方向")
        tap(app,"meeting.resume")
        let opposite = app.descendants(matching:.any).matching(NSPredicate(format:"identifier == %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "caption.final","report","ulat")).firstMatch
        XCTAssertTrue(opposite.waitForExistence(timeout:15))
        tap(app,"meeting.end")
        tapConfirmation(app,id:"meeting.confirmEnd",labels:["结束并回看"])
        tap(app,"review.clear")
        tapConfirmation(app,id:"review.confirmClear",labels:["清空并返回"])
    }
}
