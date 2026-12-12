import XCTest
import Foundation
#if SWIFT_PACKAGE
@testable import TinglanCore
#else
@testable import Tinglan
#endif

final class PipelineTests: XCTestCase {
    func testCalendarNormalizationPreservesDurationsAndAuditsMismatch() {
        XCTAssertEqual(Weekdays.expand("周一再定，周五交。"),"星期一再定，星期五交。")
        XCTAssertEqual(Weekdays.expand("每两周一次，本周一共五人。"),"每两周一次，本周一共五人。")
        XCTAssertTrue(DetailCheck.check(source:"Monday",target:"星期五").contains(.date))
        XCTAssertTrue(DetailCheck.check(source:"下周五",target:"Next week").contains(.date))
        XCTAssertFalse(DetailCheck.check(source:"Saturday",target:"周六").contains(.date))
        XCTAssertFalse(DetailCheck.check(source:"Sunday",target:"星期天").contains(.date))
    }
    func testSingleUncertainWordSignalsReview() {
        let h = Hypothesis(text:"Check the contract",detected:.english,tokenScore:0.91,weakestScore:0.19)
        XCTAssertTrue(Direction.resolve(h,forced:nil).flags.contains(.uncertain))
    }
    func testSustainedImmediateSpeechIsNotClassifiedAsBackground() {
        let x = (0..<512).map { Float(0.05*cos(Double($0)*0.1)) }
        var level = LevelControl()
        for _ in 0..<80 { _ = level.apply(x,meter:Meter.measure(x),speech:0.99) }
        XCTAssertLessThan(level.floor,Meter.measure(x).db-4)
        let quieter = x.map { $0/7 }
        for _ in 0..<50 { _ = level.apply(quieter,meter:Meter.measure(quieter),speech:0.02) }
        XCTAssertLessThan(abs(level.floor-Meter.measure(quieter).db),3)
    }
    func testCurrencyAndNumberAuditPreservesBothTexts() {
        XCTAssertTrue(DetailCheck.check(source:"The total is $5,000.",target:"预算为5000元").contains(.unit))
        XCTAssertFalse(DetailCheck.check(source:"$5,000",target:"5000美元").contains(.unit))
        XCTAssertTrue(DetailCheck.check(source:"Five percent",target:"五个").contains(.unit))
        XCTAssertFalse(DetailCheck.check(source:"预计下降百分之五",target:"Down 5%").contains(.unit))
        XCTAssertTrue(DetailCheck.check(source:"10 items",target:"12 件").contains(.translation))
        XCTAssertFalse(DetailCheck.hasValues("我们一起确认一下。"))
        let id = UUID()
        var book = CaptionBook()
        book.apply(.original(.init(id:id,lane:0,start:0,end:100,source:.english,speaker:nil,
                                   original:"$500",final:true,flags:[])))
        book.apply(.translation(id,end:100,final:true,result:Translation(text:"五百元")))
        XCTAssertEqual(book.rows.first?.original,"$500")
        XCTAssertEqual(book.rows.first?.translated,"五百元")
        XCTAssertTrue(book.rows[0].flags.contains(.unit))
    }
    func testAbortedDraftIsVisibleButCannotGrowTheHistory() {
        var book = CaptionBook(limit:5)
        for i in 0..<65 {
            let row = Caption(id:UUID(),lane:0,start:i,end:i+1,source:.chinese,speaker:nil,
                              original:"片段",final:false,flags:[])
            book.apply(.original(row))
            book.closeDrafts()
            XCTAssertFalse(book.apply(.translation(row.id,end:i+1,final:false,result:Translation(text:"late"))))
        }
        XCTAssertEqual(book.rows.count,5)
        XCTAssertEqual(book.retired,60)
        XCTAssertTrue(book.rows.allSatisfy(\.interrupted))
    }
    func testIncrementalTextRevisionsAndLateTranslation() {
        var book = CaptionBook()
        let id = UUID()
        func row(_ text: String, _ end: Int,final: Bool = false) -> Caption {
            Caption(id:id,lane:0,start:100,end:end,source:.english,speaker:nil,original:text,final:final,flags:[])
        }
        book.apply(.original(row("Please sen",4000)))
        book.apply(.original(row("Please send it",8000)))
        XCTAssertEqual(book.rows.first?.stable,"Please ")
        XCTAssertFalse(book.apply(.translation(id,end:4000,final:false,result:Translation(text:"过时"))))
        XCTAssertFalse(book.apply(.original(row("late",5500))))
        XCTAssertTrue(book.apply(.original(row("Please send it.",7800,final:true))))
        XCTAssertFalse(book.apply(.original(row("draft",9000))))
        XCTAssertFalse(book.apply(.discard(id)))
        XCTAssertTrue(book.apply(.translation(id,end:7800,final:true,result:Translation(text:"请发送。"))))
        XCTAssertFalse(book.apply(.translation(id,end:7800,final:true,result:Translation(text:"重复"))))
        XCTAssertEqual(book.rows.first?.translated,"请发送。")
        XCTAssertEqual(book.rows.count,1)
        XCTAssertEqual(CaptionBook.common("我们明年","我们明天"),"我们明")
    }
    func testChronologicalDisplayAndBoundedMemory() {
        var book = CaptionBook(limit:4)
        for i in [5,2,4,1,3,6] {
            book.apply(.original(.init(id:UUID(),lane:0,start:i,end:i+1,source:.english,speaker:nil,original:"t",final:true,flags:[])))
        }
        XCTAssertEqual(book.retired,2)
        XCTAssertEqual(book.rows.map(\.start),[3,4,5,6])
        book.closeDrafts()
        XCTAssertTrue(book.rows.allSatisfy { $0.flags.contains(.gap) })
    }
    func testLanguageLockNumericAndMixedEvidence() {
        let mixed = Direction.resolve(.init(text:"请 check 一下",detected:.chinese),forced:nil)
        XCTAssertEqual(mixed.source,.chinese)
        XCTAssertTrue(mixed.flags.contains(.mixed))
        let forced = Direction.resolve(.init(text:"Hello",detected:.english),forced:.chinese)
        XCTAssertEqual(forced.source,.chinese)
        XCTAssertTrue(forced.flags.contains(.language))
        let amount = Direction.resolve(.init(text:"5000",detected:nil,tokenScore:0.55),forced:nil,previous:.english)
        XCTAssertEqual(amount.source,.english)
        XCTAssertTrue(amount.flags.isSuperset(of:[.language,.number,.uncertain]))
    }
    func testBoundaryTrimNeverErasesEnglishSubstrings() {
        XCTAssertEqual(ConversationDecoder.trimRepeatedBoundary("we can","can help"),"help")
        XCTAssertEqual(ConversationDecoder.trimRepeatedBoundary("a plan","planet"),"planet")
        XCTAssertEqual(ConversationDecoder.trimRepeatedBoundary("会议结束。","结束之后"),"之后")
        XCTAssertEqual(ConversationDecoder.trimRepeatedBoundary("对","对"),"对")
    }
    func testDraftCoalescingFinalPriorityAndBound() throws {
        var q = SliceBacklog(maximumFinals:2)
        let a = UUID(),b = UUID()
        func s(_ id: UUID, _ end: Int,_ final: Bool) -> SpeechSlice {
            SpeechSlice(id:id,lane:0,lock:nil,start:0,end:end,samples:[0],flags:[],isFinal:final)
        }
        try q.append(s(a,1,false)); try q.append(s(a,2,false))
        XCTAssertEqual(q.jobs.map(\.end),[2])
        try q.append(s(b,3,true)); try q.append(s(a,4,true))
        XCTAssertEqual(q.jobs.map(\.end),[3,4])
        XCTAssertThrowsError(try q.append(s(UUID(),6,true)))
        XCTAssertEqual(q.next()?.id,b)
    }
    func testSpeakerAnonymousClusteringNoIdentityForAmbiguity() {
        var bank = SpeakerBank()
        var a = [Float](repeating:0,count:192), b = a
        a[0] = 1; b[1] = 1
        XCTAssertEqual(bank.assign(a,seconds:0.42,clean:true),.unknown)
        XCTAssertEqual(bank.assign(a,seconds:2,clean:true).number,1)
        XCTAssertEqual(bank.assign(b,seconds:2,clean:true).number,2)
        XCTAssertEqual(bank.assign(a,seconds:1.5,clean:true).number,1)
        XCTAssertEqual(bank.assign(zip(a,b).map{($0+$1)*0.7071},seconds:2,clean:true),.unknown)
        XCTAssertEqual(bank.count,2)
    }
    func testASecondObservationIsRequiredForBorderlineVoices() {
        var bank = SpeakerBank()
        var a = [Float](repeating:0,count:192), b = a
        a[0] = 1; b[0] = 0.365; b[1] = sqrt(1-b[0]*b[0])
        XCTAssertEqual(bank.assign(a,seconds:2,clean:true).number,1)
        XCTAssertEqual(bank.assign(b,seconds:1.2,clean:true),.unknown)
        XCTAssertEqual(bank.assign(b,seconds:1.8,clean:false),.unknown)
        let second = bank.assign(b,seconds:1.8,clean:true)
        XCTAssertEqual(second.number,2)
        XCTAssertTrue(second.uncertain)
        XCTAssertTrue(bank.assign(b,seconds:0.87,clean:true).uncertain)
        XCTAssertFalse(bank.assign(b,seconds:1.3,clean:true).uncertain)
        XCTAssertEqual(bank.count,2)
    }
    func testIndependentVoicesVersusDelayedLeakAndMirrors() {
        var gate = SpillGuard()
        let signal: [Float] = (0..<512).map { index in
            let t = Double(index)
            let first: Double = sin(t * 0.231) * 0.29
            let second: Double = sin(t * 0.172) * 0.2
            return Float(first + second)
        }
        let other: [Float] = (0..<512).map { index in
            let t = Double(index)
            return Float(cos(t * 0.51) * 0.08)
        }
        func check(_ a:[Float],_ b:[Float]) -> SpillDecision {
            gate.decide([a,b],meters:[Meter.measure(a),Meter.measure(b)])
        }
        XCTAssertNil(check(signal,other).mute)
        let delayed = Array(signal.suffix(48)+signal.dropLast(48)).map{ $0*0.21 }
        XCTAssertEqual(check(signal,delayed).mute,1)
        for _ in 0..<12 { _ = check(signal,signal) }
        XCTAssertTrue(check(signal,signal).mirrored)
        XCTAssertFalse(check(signal,other).mirrored)
    }
    func testDelayedWidebandLeakAtOddSamples() {
        var rng: UInt32 = 61
        func noise() -> [Float] {
            (0..<512).map { _ in
                rng = 1664525 &* rng &+ 1013904223
                return (Float(rng)/Float(UInt32.max)-0.5)*0.7
            }
        }
        let first = noise(), second = noise()
        let echo = (Array(first.suffix(101))+Array(second.dropLast(101))).map { $0*0.22 }
        var spill = SpillGuard()
        let silence = [Float](repeating:0,count:512)
        _ = spill.decide([first,silence],meters:[Meter.measure(first),.quiet])
        let decision = spill.decide([second,echo],meters:[Meter.measure(second),Meter.measure(echo)])
        XCTAssertEqual(decision.mute,1)
        let unrelated = noise().map { $0*0.1 }
        let clear = spill.decide([first,unrelated],meters:[Meter.measure(first),Meter.measure(unrelated)])
        XCTAssertNil(clear.mute)
        XCTAssertFalse(clear.correlated)
    }
    func testResamplePacketBoundariesAntiAliasAndHFP() {
        func tone(_ frequency: Double,_ rate: Int) -> [Float] {
            let angularFrequency = 2.0 * Double.pi * frequency
            return (0..<rate).map { index in
                let phase = angularFrequency * Double(index) / Double(rate)
                return Float(0.1 * sin(phase))
            }
        }
        for rate in [8000,16000,24000,44100,48000,96000] {
            var a = Resampler(rate:Double(rate)), b = a
            let input = tone(440,rate)
            let once = a.convert(input)
            var split: [Float] = []
            for i in stride(from:0,to:input.count,by:357) {
                split += b.convert(Array(input[i..<min(input.count,i+357)]))
            }
            XCTAssertLessThan(abs(once.count-16000),40)
            XCTAssertLessThanOrEqual(abs(once.count-split.count),1)
            let difference = zip(once,split).map { abs($0-$1) }.max() ?? 0
            XCTAssertLessThan(difference,0.001)
            XCTAssertGreaterThan(Meter.measure(once).db,-26)
        }
        var down = Resampler(rate:48000)
        XCTAssertLessThan(Meter.measure(Array(down.convert(tone(12000,48000)).dropFirst(200))).db,-70)
    }
    func testOverlapAndSpeakerTransitionAreSeparate() {
        var x = Array(repeating:Float(0.1),count:48000)
        for i in 22400..<25600 { x[i] = 0 }
        let a = [Int32](repeating:1,count:80),b = [Int32](repeating:2,count:80)
        let change = TurnMap(classes:a+Array(repeating:0,count:12)+b,samples:x)
        XCTAssertEqual(change.cuts.count,1)
        XCTAssertFalse(change.overlap)
        let overlap = TurnMap(classes:a+Array(repeating:5,count:17)+b,samples:x)
        XCTAssertTrue(overlap.overlap)
        XCTAssertTrue(overlap.cuts.isEmpty)
    }
    func testLongTimerAndSampling() {
        XCTAssertEqual(TimeLabel.format(-1),"00:00")
        XCTAssertEqual(TimeLabel.format(3606),"1:00:06")
        XCTAssertEqual(TimeLabel.format(7301),"2:01:41")
    }
}
