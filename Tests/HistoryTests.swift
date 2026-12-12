import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TinglanCore
#else
@testable import Tinglan
#endif

private struct TestShelf {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    var root:URL { parent.appendingPathComponent("TinglanHistory",isDirectory:true) }
    var library:MeetingLibrary { MeetingLibrary(root:root) }
    var all:Retention { Retention(text:true,audio:true) }
    func draft(_ keep:Retention? = nil,channels:Int = 1) throws -> MeetingDraft {
        try MeetingDraft(store:library,plan:keep ?? all,channels:channels,pair:.chineseEnglish,created:Date())
    }
    func clean() { try? FileManager.default.removeItem(at:parent) }
    func row(_ n:Int = 0,start:Int = 0) -> Caption {
        Caption(id:UUID(),lane:0,start:start,end:start+512,source:.chinese,speaker:2,
                original:"会议 \(n)",final:true,translated:"Meeting \(n)",flags:[.speaker],waiting:false)
    }
    func write() async throws -> MeetingEntry {
        let draft = try draft()
        draft.appendPCM([[Float](repeating:0.2,count:1024)],at:0)
        draft.appendCaption(row())
        return try await draft.save(title:"  合成周会  ",frames:1024,keep:all)
    }
}

private final class TestSpace: @unchecked Sendable {
    private let lock = NSLock()
    private var available:Int64 = 40_000_000
    func update(_ value:Int64) { lock.withLock { available = value } }
    var bytes:Int64 { lock.withLock { available } }
}

final class HistoryTests: XCTestCase {
    func testEmptyHistoryDoesNotCreateFilesAndUnsafeRootIsRejected() throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        XCTAssertEqual(try shelf.library.list(),[])
        XCTAssertThrowsError(try shelf.draft(Retention()))
        XCTAssertFalse(FileManager.default.fileExists(atPath:shelf.root.path))
        XCTAssertThrowsError(try MeetingLibrary(root:shelf.parent).list())
        XCTAssertThrowsError(try MeetingLibrary(root:shelf.parent).delete(UUID()))
    }
    func testIndependentRetentionChoicesAndDeletion() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        for plan in [Retention(text:true),Retention(audio:true),shelf.all] {
            let draft = try shelf.draft(plan)
            let row = shelf.row()
            draft.appendCaption(row)
            draft.appendCaption(row)
            var pending = shelf.row(1)
            pending.waiting = true
            draft.appendCaption(pending)
            draft.appendPCM([[Float](repeating:0.1,count:1024)],at:0)
            let entry = try await draft.save(title:"  预算  ",frames:1024,keep:plan)
            let reopened = try shelf.library.open(entry.id)
            XCTAssertEqual(entry.title,"预算")
            XCTAssertFalse(entry.unfinished)
            XCTAssertEqual(reopened.captions,plan.text ? [row] : [])
            XCTAssertEqual(reopened.sound != nil,plan.audio)
            XCTAssertEqual(reopened.soundFrames,plan.audio ? 1024 : 0)
            XCTAssertEqual(reopened.warnings,[])
            let folder = shelf.library.directory(entry.id)
            let files = try FileManager.default.contentsOfDirectory(atPath:folder.path)
            XCTAssertEqual(Set(files),Set(["meeting.json"] + (plan.text ? ["captions.jsonl"] : []) + (plan.audio ? ["voice.wav"] : [])))
            #if os(iOS)
            for path in [shelf.root,folder]+files.map({ folder.appendingPathComponent($0) }) {
                XCTAssertEqual(try path.resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup,true)
                let attrs = try FileManager.default.attributesOfItem(atPath:path.path)
                #if !targetEnvironment(simulator)
                XCTAssertEqual(attrs[.protectionKey] as? FileProtectionType,.complete)
                #else
                if let level = attrs[.protectionKey] as? FileProtectionType { XCTAssertEqual(level,.complete) }
                #endif
            }
            #endif
            try shelf.library.delete(entry.id)
            XCTAssertFalse(FileManager.default.fileExists(atPath:folder.path))
        }
        XCTAssertTrue(try shelf.library.list().isEmpty)
    }
    func testDraftAndAtomicReplacementsRemainProtectedAndExcluded() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let draft = try shelf.draft(Retention(audio:true))
        let folder = shelf.library.directory(draft.id)
        func check(_ name:String) throws {
            let file = folder.appendingPathComponent(name)
            XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
            #if os(iOS)
            XCTAssertEqual(try file.resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup,true)
            #if !targetEnvironment(simulator)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath:file.path)[.protectionKey] as? FileProtectionType,.complete)
            #endif
            #endif
        }
        try check("meeting.json")
        try check("voice.wav")
        draft.appendPCM([[Float](repeating:0.2,count:1024)],at:0)
        draft.checkpoint()
        let item = try await draft.save(title:"合成",frames:1024,keep:shelf.all,lateText:[shelf.row()])
        XCTAssertEqual(try shelf.library.open(item.id).captions.count,1)
        try check("meeting.json")
        try check("captions.jsonl")
        try check("voice.wav")
    }
    func testDeselectAnAlreadyCapturedTrackRemovesBytes() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        for keep in [Retention(text:true),Retention(audio:true)] {
            let draft = try shelf.draft()
            draft.appendPCM([[Float](repeating:0.1,count:512)],at:0)
            draft.appendCaption(shelf.row())
            let entry = try await draft.save(title:"",frames:512,keep:keep)
            let folder = shelf.library.directory(entry.id)
            XCTAssertEqual(FileManager.default.fileExists(atPath:folder.appendingPathComponent("voice.wav").path),keep.audio)
            XCTAssertEqual(FileManager.default.fileExists(atPath:folder.appendingPathComponent("captions.jsonl").path),keep.text)
            XCTAssertEqual(entry.retained,keep)
        }
        XCTAssertEqual(try shelf.library.list().count,2)
    }
    func testCorruptedOrMissingSoundCannotInvalidateVerifiedText() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let entry = try await shelf.write()
        let sound = try XCTUnwrap(shelf.library.open(entry.id).sound)
        var bytes = try Data(contentsOf:sound)
        bytes[50] ^= 1
        try bytes.write(to:sound)
        for index in 0...1 {
            if index == 1 { try FileManager.default.removeItem(at:sound) }
            let meeting = try shelf.library.open(entry.id)
            XCTAssertNil(meeting.sound)
            XCTAssertEqual(meeting.captions.first?.translated,"Meeting 0")
            XCTAssertFalse(meeting.canSeek(meeting.captions[0]))
            XCTAssertFalse(meeting.warnings.isEmpty)
        }
        try shelf.library.delete(entry.id)
    }
    func testCorruptTextPreservesSoundAndCorruptIndexIsRemovable() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let entry = try await shelf.write()
        let folder = shelf.library.directory(entry.id)
        try Data("{}".utf8).write(to:folder.appendingPathComponent("captions.jsonl"))
        let item = try shelf.library.open(entry.id)
        XCTAssertNotNil(item.sound)
        XCTAssertTrue(item.captions.isEmpty)
        XCTAssertFalse(item.warnings.isEmpty)
        try Data("{}".utf8).write(to:folder.appendingPathComponent("meeting.json"))
        XCTAssertThrowsError(try shelf.library.open(entry.id))
        XCTAssertEqual(try shelf.library.list().first?.damaged,true)
        try shelf.library.delete(entry.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath:folder.path))
    }
    func testDraftRecoveryAfterTruncatedFinalLineAndStaleWAVHeader() throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let item = MeetingEntry(id:UUID(),created:Date(),title:"",pair:.chineseEnglish,retained:shelf.all,channels:1)
        try shelf.library.prepare(item)
        let dir = shelf.library.directory(item.id)
        let row = shelf.row()
        let data = try JSONEncoder().encode(row)+Data("\n{\"id\":".utf8)
        try shelf.library.newTrack(dir.appendingPathComponent("captions.jsonl"),initial:data).close()
        let voice = MeetingWAV.header(frames:0,channels:1)+Data(repeating:0,count:2048)
        try shelf.library.newTrack(dir.appendingPathComponent("voice.wav"),initial:voice).close()
        let recovered = try shelf.library.open(item.id)
        XCTAssertTrue(recovered.entry.unfinished)
        XCTAssertEqual(recovered.captions,[row])
        XCTAssertEqual(recovered.soundFrames,1024)
        XCTAssertGreaterThanOrEqual(recovered.warnings.count,2)
        let file = try XCTUnwrap(recovered.sound)
        XCTAssertEqual(try Data(contentsOf:file).prefix(44),MeetingWAV.header(frames:1024,channels:1))
        var changed = voice
        changed[8] = 0
        try changed.write(to:file)
        XCTAssertNil(try shelf.library.open(item.id).sound)
    }
    func testFullDiskPreflightFailThenPartialAudioAndRetry() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let space = TestSpace()
        let store = MeetingLibrary(root:shelf.root,space:{ _ in space.bytes })
        func start() throws -> MeetingDraft {
            try MeetingDraft(store:store,plan:shelf.all,channels:1,pair:.chineseEnglish,created:Date())
        }
        space.update(100)
        XCTAssertThrowsError(try start()) { XCTAssertEqual($0 as? ArchiveError,.full) }
        XCTAssertTrue(try store.list().isEmpty)
        space.update(20_000_000)
        let draft = try start()
        space.update(2_000_000)
        for index in 0...8 { draft.appendPCM([[Float](repeating:0.14,count:4000)],at:index*4000) }
        draft.appendCaption(shelf.row(0,start:0))
        draft.appendCaption(shelf.row(1,start:35_000))
        let entry = try await draft.save(title:"",frames:36_000,keep:shelf.all)
        let recovered = try store.open(entry.id)
        XCTAssertEqual(recovered.soundFrames,32_000)
        XCTAssertTrue(recovered.entry.partialAudio)
        XCTAssertTrue(recovered.canSeek(recovered.captions[0]))
        XCTAssertFalse(recovered.canSeek(recovered.captions[1]))
        XCTAssertFalse(recovered.canSeek(shelf.row(2,start:31900)))
        XCTAssertFalse(recovered.warnings.isEmpty)
        space.update(20_000_000)
        let next = try start()
        next.appendPCM([[Float](repeating:0.1,count:1000)],at:0)
        space.update(0)
        do {
            _ = try await next.save(title:"",frames:1000,keep:Retention(audio:true))
            XCTFail("allowed final commit without space")
        } catch { XCTAssertEqual(error as? ArchiveError,.full) }
        space.update(20_000_000)
        let saved = try await next.save(title:"重试",frames:1000,keep:Retention(audio:true))
        XCTAssertEqual(try store.open(saved.id).soundFrames,1000)
    }
    func testMissingTrackRequiresAnExplicitChoiceBeforeSaving() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        for audio in [false,true] {
            let draft = try shelf.draft()
            if audio { draft.appendPCM([[Float](repeating:0.2,count:512)],at:0) }
            else { draft.appendCaption(shelf.row()) }
            do {
                _ = try await draft.save(title:"",frames:512,keep:shelf.all)
                XCTFail("Saved without all requested tracks")
            } catch { XCTAssertEqual(error as? ArchiveError,audio ? .missingText : .missingSound) }
            XCTAssertTrue(try shelf.library.open(draft.id).entry.unfinished)
            let kept = Retention(text:!audio,audio:audio)
            let saved = try await draft.save(title:"",frames:512,keep:kept)
            XCTAssertEqual(try shelf.library.open(saved.id).entry.retained,kept)
        }
    }
    func testLateTextIsAtomicAndCanBeRetriedAfterDiskPressure() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let space = TestSpace()
        let store = MeetingLibrary(root:shelf.root,space:{ _ in space.bytes })
        let draft = try MeetingDraft(store:store,plan:Retention(text:true),channels:1,pair:.chineseEnglish,created:Date())
        let rows = (0..<605).map { shelf.row($0,start:$0*512) }
        space.update(1_048_576)
        do {
            _ = try await draft.save(title:"",frames:605*512,keep:Retention(text:true),lateText:rows)
            XCTFail("Ignored space needed for pending captions")
        } catch { XCTAssertEqual(error as? ArchiveError,.full) }
        XCTAssertTrue(try store.open(draft.id).captions.isEmpty)
        space.update(20_000_000)
        let saved = try await draft.save(title:"",frames:605*512,keep:Retention(text:true),lateText:rows)
        XCTAssertEqual(try store.open(saved.id).captions,rows)
    }
    func testDiscontinuityNeverSplicesAndGapIsNotSeekable() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let draft = try shelf.draft()
        draft.appendPCM([[Float](repeating:0.18,count:1024)],at:0)
        draft.appendPCM([[Float](repeating:0.5,count:512)],at:1800)
        draft.appendPCM([[Float](repeating:0.4,count:512)],at:1024)
        var gap = shelf.row()
        gap.flags.insert(.gap)
        draft.appendCaption(gap)
        let entry = try await draft.save(title:"",frames:2312,keep:shelf.all)
        let recovered = try shelf.library.open(entry.id)
        XCTAssertTrue(entry.partialAudio)
        XCTAssertEqual(recovered.soundFrames,1024)
        XCTAssertFalse(recovered.canSeek(gap))
    }
    func testStereoPCMSelectedLanesAndSafeClipping() throws {
        let lanes:[[Float]] = [[.nan,1.2,0.25],[-2.3,.infinity,-0.25]]
        let real = try MeetingWAV.interleaved(lanes,channels:2)
        XCTAssertEqual(real,Data([0,0,1,128,255,127,0,0,0,32,0,224]))
        XCTAssertThrowsError(try MeetingWAV.interleaved([[1],[2,3]],channels:2))
        XCTAssertEqual(try MeetingWAV.interleaved([[0.25]],channels:2),Data([0,32,0,32]))
        XCTAssertEqual(try MeetingWAV.interleaved([[0.25],[-0.25]],channels:1),Data([0,0]))
    }
    #if DEBUG
    func testRecordedTimeAfterPauseAndDifferentSampleRateAndChannel() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let draft = try shelf.draft()
        var cursor = 0
        var offsets:[Int] = []
        for index in 0...1 {
            let rate = index == 0 ? 16_000 : 48_000
            let route = routeForTest(index+1,kind:index == 0 ? .builtIn : .usb,rate:Double(rate))
            let plan = try CapturePlan(.single(lane:index,lock:nil),proof:proofForTest(route,lanes:[index]),current:route)
            let processor = try AudioProcessor(plan:plan,offset:cursor,makeDetector:TestModels.stack().makeDetector)
            processor.recording = draft
            // Simulate two one-second utterances. USB lane zero is deliberately
            // different from the selected USB lane one and must not be retained.
            let freq = index == 0 ? 380.0 : 820.0
            let x:[Float] = (0..<rate).map { Float(sin(2 * Double.pi * freq * Double($0) / Double(rate))) * 0.3 }
            let blocks = index == 0 ? [x] : [Array(repeating:Float(0),count:rate),x]
            var segments = try processor.accept(blocks)
            segments += try processor.flush()
            let line = try XCTUnwrap(segments.first(where:\.isFinal))
            XCTAssertEqual(line.lane,index)
            XCTAssertGreaterThanOrEqual(line.start,cursor)
            offsets.append(line.start)
            draft.appendCaption(shelf.row(index,start:line.start))
            cursor = processor.cursor
            draft.checkpoint()
            // No PCM while paused. The only clock for the next open is cursor.
            try await Task.sleep(nanoseconds:150_000_000)
        }
        let saved = try await draft.save(title:"合成输入",frames:cursor,keep:shelf.all)
        let historical = try shelf.library.open(saved.id)
        let pcm = try PCM(XCTUnwrap(historical.sound))
        XCTAssertEqual(pcm.rate,16_000)
        XCTAssertEqual(pcm.channels[0].count,cursor)
        XCTAssertTrue((32000...33792).contains(cursor))
        XCTAssertEqual(historical.captions.map(\.start),offsets)
        for (index,row) in historical.captions.enumerated() {
            XCTAssertTrue(historical.canSeek(row))
            let samples = pcm.channels[0][(row.start+2048)..<(row.start+10048)]
            let crossings = zip(samples,samples.dropFirst()).filter { $0.0 < 0 && $0.1 >= 0 }.count
            XCTAssertEqual(Double(crossings)*2,index == 0 ? 380 : 820,accuracy:4)
        }
    }
    #endif
}

#if DEBUG
@MainActor final class HistoryFlowTests: XCTestCase {
    private func wait(_ room:MeetingCoordinator,_ phase:Phase) async throws {
        for _ in 0..<450 {
            if room.state.phase == phase && !room.archiveBusy { return }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        XCTFail("Expected \(phase), saw \(room.state.phase), \(room.notice ?? "-")")
    }
    private func open(_ shelf: TestShelf,_ plan:Retention) async throws -> (TestDevice,MeetingCoordinator) {
        let device = TestDevice()
        device.automated = false
        let room = MeetingCoordinator(device:device,library:shelf.library) { TestModels.stack() }
        room.setInstalled(true)
        XCTAssertEqual(room.retention,Retention())
        room.setConsent(true)
        room.setRetention(plan)
        XCTAssertEqual(room.state.consent,!plan.enabled)
        room.setConsent(true)
        room.probe()
        device.push(0)
        room.tickPreview()
        XCTAssertFalse(room.isRecording)
        XCTAssertTrue(try shelf.library.list().isEmpty)
        room.begin()
        try await wait(room,.live)
        XCTAssertEqual(room.isRecording,plan.audio)
        return (device,room)
    }
    func testNoAudioWithoutOptInAndCannotReconstructItAfterEnd() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let (device,room) = try await open(shelf,Retention())
        room.setRetention(shelf.all)
        XCTAssertEqual(room.retention,Retention())
        for _ in 0..<12 { device.push(0) }
        room.finish()
        try await wait(room,.review)
        XCTAssertFalse(room.captions.rows.isEmpty)
        let refused = await room.save(title:"",keep:Retention(audio:true))
        XCTAssertFalse(refused)
        XCTAssertNotNil(room.saveMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath:shelf.root.path))
        room.clear()
        XCTAssertEqual(room.state.phase,.preparation)
    }
    #if SWIFT_PACKAGE || targetEnvironment(simulator)
    func test605FinalsSurviveLiveLimitAndReopenForBothSaveChoices() async throws {
        for start in [false,true] {
            let shelf = TestShelf()
            defer { shelf.clean() }
            let (_,room) = try await open(shelf,Retention(text:start))
            room.injectSyntheticFinals(605)
            XCTAssertEqual(room.captions.rows.count,600)
            XCTAssertEqual(room.captions.retired,5)
            if !start { XCTAssertTrue(try shelf.library.list().isEmpty) }
            room.finish()
            try await wait(room,.review)
            let saved = await room.save(title:"长会议",keep:Retention(text:true))
            XCTAssertTrue(saved)
            XCTAssertEqual(room.state.phase,.preparation)
            XCTAssertEqual(room.retention,Retention())
            let records = try MeetingLibrary(root:shelf.root).list()
            XCTAssertEqual(records.count,1)
            let meeting = try MeetingLibrary(root:shelf.root).open(XCTUnwrap(records.first).id)
            XCTAssertEqual(meeting.captions.count,605)
            XCTAssertEqual(meeting.captions.first?.original,"合成记录 1")
            XCTAssertEqual(meeting.captions.first?.translated,"Synthetic line 1")
            XCTAssertEqual(meeting.captions.last?.original,"合成记录 605")
            XCTAssertNil(meeting.sound)
        }
    }
    #endif
    func testDiscardRemovesProtectedDraftAndResetsConsent() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let (device,room) = try await open(shelf,shelf.all)
        for _ in 0..<16 { device.push(0) }
        let entry = try XCTUnwrap(shelf.library.list().first)
        XCTAssertTrue(entry.unfinished)
        room.finish()
        try await wait(room,.review)
        room.clear()
        try await wait(room,.preparation)
        XCTAssertFalse(room.isRecording)
        XCTAssertFalse(room.state.consent)
        XCTAssertFalse(room.retention.enabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath:shelf.library.directory(entry.id).path))
    }
    func testInterruptionPermissionRevokedAndAudioOnlyReview() async throws {
        let shelf = TestShelf()
        defer { shelf.clean() }
        let (device,room) = try await open(shelf,Retention(audio:true))
        for _ in 0..<18 { device.push(0) }
        try await Task.sleep(nanoseconds:150_000_000)
        room.handle(.interruption(true))
        try await wait(room,.paused)
        XCTAssertFalse(room.isRecording)
        XCTAssertFalse(room.canResume)
        room.handle(.interruption(false))
        XCTAssertTrue(room.canChangeLock)
        room.changeLock(.english)
        XCTAssertEqual(room.plan?.bindings.first?.lock,.english)
        room.resume()
        try await wait(room,.live)
        XCTAssertTrue(room.isRecording)
        for _ in 0..<15 { device.push(0) }
        try await Task.sleep(nanoseconds:180_000_000)
        device.permission = .denied
        room.handle(.route)
        try await wait(room,.paused)
        XCTAssertFalse(room.canResume)
        XCTAssertFalse(room.isRecording)
        room.finish()
        try await wait(room,.review)
        let success = await room.save(title:"",keep:Retention(audio:true))
        XCTAssertTrue(success)
        let record = try shelf.library.open(XCTUnwrap(room.lastSaved).id)
        XCTAssertNotNil(record.sound)
        XCTAssertGreaterThan(record.soundFrames,10_000)
        XCTAssertTrue(record.captions.isEmpty)
    }
}
#endif
