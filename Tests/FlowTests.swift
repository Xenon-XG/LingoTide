#if DEBUG
import XCTest
import Foundation
#if SWIFT_PACKAGE
@testable import TinglanCore
#else
@testable import Tinglan
#endif

// Native runtimes may finish allocating a large session after cancellation.
// Hold the first loader open without using timers or blocking a Swift thread.
private actor WarmupProbe {
    private var first: CheckedContinuation<Void,Never>?
    private(set) var pairs = [MeetingPair]()
    private(set) var maxActive = 0
    private var active = 0
    func start(_ pair:MeetingPair) async {
        pairs.append(pair)
        active += 1
        maxActive = max(active,maxActive)
        if pairs.count == 1 { await withCheckedContinuation { first = $0 } }
        active -= 1
    }
    func unblock() {
        first?.resume()
        first = nil
    }
}

@MainActor final class FlowTests: XCTestCase {
    private func until(_ room: MeetingCoordinator, _ phase: Phase, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 {
            if room.state.phase == phase { return }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        XCTFail("Expected \(phase), saw \(room.state.phase), \(room.notice ?? "-")",file:file,line:line)
    }
    private func prepared(_ device: TestDevice, assets: Bool = true) -> MeetingCoordinator {
        device.automated = false
        let room = MeetingCoordinator(device:device) { TestModels.stack() }
        room.setInstalled(assets)
        room.setConsent(true)
        return room
    }
    private func preview(_ room: MeetingCoordinator,_ device: TestDevice) {
        room.probe()
        device.push(0)
        room.tickPreview()
        XCTAssertEqual(room.state.phase,.probing)
    }
    private func started() async throws -> (MeetingCoordinator,TestDevice) {
        let device = TestDevice()
        let room = prepared(device)
        preview(room,device)
        room.begin()
        try await until(room,.live)
        return (room,device)
    }
    #if SWIFT_PACKAGE
    func testSimulatorPCMAdapterOnlyAcceptsKnownSyntheticClip() async throws {
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let sample = root.appendingPathComponent("Verification/Fixtures/room.wav")
        let d = TestDevice()
        d.sampleFile = root.appendingPathComponent("Resources/Models.json")
        XCTAssertThrowsError(try d.open(.init())) { XCTAssertEqual($0 as? LocalFailure,.unsafeFile) }
        d.sampleFile = sample
        let input = try d.open(.init())
        defer { d.close() }
        XCTAssertEqual(input.route.sampleRate,16000)
        XCTAssertFalse(d.canTryDual)
        try await Task.sleep(nanoseconds:150_000_000)
        let data = try XCTUnwrap(input.ring.pop())
        XCTAssertEqual(data.count,1)
        XCTAssertGreaterThanOrEqual(data[0].count,512)
    }
    func testStalledMainActorDuringReplay() async throws {
        let d = TestDevice()
        let room = prepared(d)
        defer { d.close() }
        d.automated = true
        d.sampleFile = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Verification/Fixtures/room.wav")
        room.probe()
        for _ in 0..<100 {
            if room.validPlan != nil { break }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        XCTAssertNotNil(room.validPlan)
        room.begin()
        try await until(room,.live)
        try await Task.sleep(nanoseconds:500_000_000)
        // Simulate the main actor stalled while the audio consumer is free.
        _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 2.8)
        try await Task.sleep(nanoseconds:500_000_000)
        XCTAssertEqual(room.state.phase,.live)
        XCTAssertNil(room.notice)
        room.finish()
        try await until(room,.review)
    }
    #endif
    func testInferenceHandoffCanOnlyBeTakenOnce() async {
        let handoff = InferenceHandoff(TestModels.stack())
        let winners = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<16 { group.addTask { handoff.take() != nil } }
            var count = 0
            for await didReceive in group where didReceive { count += 1 }
            return count
        }
        XCTAssertEqual(winners, 1)
        XCTAssertNil(handoff.take())
    }
    func testDualDeviceFailureOnlyFallsBackInsidePreview() async throws {
        let d = TestDevice()
        let room = prepared(d)
        preview(room,d)
        d.failNext = true
        room.probe(.init(dual:true))
        XCTAssertEqual(room.state.phase,.probing)
        XCTAssertNotNil(room.notice)
        XCTAssertFalse(room.request.dual)
        XCTAssertEqual(room.choice,.single(lane:0,lock:nil))
        XCTAssertNil(room.validPlan)
        d.push(0)
        room.tickPreview()
        XCTAssertEqual(room.validPlan?.bindings.count,1)
        room.choice = .separate(chinese:0,english:1)
        room.begin()
        XCTAssertEqual(room.state.phase,.probing)
        XCTAssertFalse(room.state.hasMeeting)
        room.cancelSetup()
    }
    func testDualLostBetweenCalibrationAndCaptureDoesNotGoLive() async throws {
        let d = TestDevice()
        let room = prepared(d)
        room.probe(.init(dual:true))
        for i in [0,1] { for _ in 0..<10 { d.push(i); room.tickPreview() } }
        room.choice = .separate(chinese:0,english:1)
        XCTAssertNotNil(room.validPlan)
        d.failNext = true
        room.begin()
        try await until(room,.preparation)
        XCTAssertNil(room.plan)
        XCTAssertNil(d.feed)
        XCTAssertNotNil(room.notice)
        XCTAssertFalse(room.state.hasMeeting)
    }
    func testLivePermissionRevocationWinsOverGenericRouteChange() async throws {
        let (room,device) = try await started()
        device.permission = .denied
        device.signal?(.route)
        try await until(room,.paused)
        XCTAssertNil(room.plan)
        XCTAssertEqual(room.state.cause,.permission)
        XCTAssertFalse(room.state.canProbe)
        room.finish()
        room.clear()
    }
    func testMirrorAfterCalibrationIsRejectedWhileLive() async throws {
        let d = TestDevice()
        let room = prepared(d)
        room.probe(.init(dual:true))
        for i in [0,1] { for _ in 0..<10 { d.push(i); room.tickPreview() } }
        room.choice = .separate(chinese:0,english:1)
        room.begin()
        try await until(room,.live)
        var samples = (0..<512).map { Float(sin(Double($0)*0.18)*0.19) }
        guard let ring = d.feed?.ring else { return XCTFail("missing feed") }
        for _ in 0..<14 {
            samples.withUnsafeMutableBufferPointer { p in
                XCTAssertTrue(ring.push([p.baseAddress!,p.baseAddress!],channels:2,frames:512,stride:1))
            }
        }
        try await until(room,.paused)
        XCTAssertNil(room.plan)
        XCTAssertEqual(room.state.cause,.route)
        XCTAssertFalse(room.canResume)
        room.finish()
    }
    func testEntryToReviewAndExplicitClear() async throws {
        let (room,device) = try await started()
        for _ in 0..<45 { device.push(0) }
        for _ in 0..<17 { device.push(-1) }
        room.pause()
        XCTAssertNil(device.feed)
        try await until(room,.paused)
        XCTAssertTrue(room.canResume)
        XCTAssertEqual(room.captions.rows.count,1)
        XCTAssertEqual(room.captions.rows.first?.translated,"The meeting starts at three.")
        XCTAssertTrue(room.captions.rows.allSatisfy(\.final))
        let old = room.captions.rows
        room.resume()
        try await until(room,.live)
        for _ in 0..<25 { device.push(0) }
        room.finish()
        try await until(room,.review)
        XCTAssertNil(device.feed)
        XCTAssertEqual(room.captions.rows.count,2)
        XCTAssertEqual(old.first,room.captions.rows.first)
        room.clear()
        XCTAssertFalse(room.state.consent)
        XCTAssertFalse(room.state.hasMeeting)
        XCTAssertEqual(room.state.phase,.preparation)
        XCTAssertTrue(room.captions.rows.isEmpty)
        XCTAssertEqual(room.elapsed,0)
    }
    func testMissingFilesOrNoConsentCannotStart() async {
        let phone = TestDevice()
        let room = prepared(phone,assets:false)
        room.setConsent(false); room.probe()
        XCTAssertNil(phone.feed)
        XCTAssertEqual(room.state.phase,.preparation)
        room.setConsent(true); preview(room,phone); room.begin()
        XCTAssertEqual(room.state.phase,.probing)
        XCTAssertFalse(room.state.canStart)
        room.cancelSetup()
        XCTAssertNil(phone.feed)
    }
    func testRevokedPermissionStopsAndInvalidatesResume() async throws {
        let (room,device) = try await started()
        room.foreground(false)
        device.permission = .denied
        room.foreground(true)
        try await until(room,.paused)
        XCTAssertFalse(room.canResume)
        XCTAssertNil(room.plan)
        XCTAssertEqual(room.state.permission,.denied)
        XCTAssertNil(device.feed)
        room.finish()
        XCTAssertEqual(room.state.phase,.review)
    }
    func testInitialDenialAndLaterGrant() async {
        let device = TestDevice(permission:.unknown)
        device.nextPermission = .denied
        let room = prepared(device)
        await room.permit()
        room.probe()
        XCTAssertEqual(room.state.permission,.denied)
        XCTAssertNil(device.feed)
        device.permission = .granted
        room.foreground(true)
        preview(room,device)
        room.cancelSetup()
    }
    func testPortRemovedWhileSpeakingRequiresFreshEvidence() async throws {
        let (room,d) = try await started()
        d.active = routeForTest(1,kind:.hfp)
        d.signal?(.route)
        try await until(room,.paused)
        XCTAssertNil(room.plan)
        XCTAssertFalse(room.canResume)
        XCTAssertEqual(room.state.cause,.route)
        room.resume()
        XCTAssertEqual(room.state.phase,.paused)
        preview(room,d)
        room.begin()
        try await until(room,.live)
        room.finish()
        try await until(room,.review)
    }
    func testInterruptionDoesNotAutoRestart() async throws {
        let (room,d) = try await started()
        d.signal?(.interruption(true))
        try await until(room,.paused)
        room.resume()
        XCTAssertFalse(room.canResume)
        XCTAssertNil(d.feed)
        d.signal?(.interruption(false))
        XCTAssertEqual(room.state.phase,.paused)
        XCTAssertTrue(room.canResume)
        room.resume()
        try await until(room,.live)
        room.pause()
        room.finish()
        try await until(room,.review)
    }
    func testThermalAndMediaReset() async throws {
        let (room,d) = try await started()
        d.signal?(.thermal(true,false))
        XCTAssertTrue(room.light)
        d.signal?(.thermal(true,true))
        try await until(room,.paused)
        XCTAssertFalse(room.canResume)
        d.signal?(.thermal(false,false))
        XCTAssertTrue(room.canResume)
        room.resume()
        try await until(room,.live)
        d.signal?(.reset)
        try await until(room,.paused)
        XCTAssertFalse(room.canResume)
        room.finish()
    }
    func testNoInputTimeoutAndReopenFailureShowState() async throws {
        let device = TestDevice()
        let room = prepared(device)
        room.probe()
        for _ in 0..<40 { room.tickPreview() }
        XCTAssertEqual(room.state.phase,.preparation)
        XCTAssertNotNil(room.notice)
        preview(room,device)
        device.failNext = true
        room.begin()
        try await until(room,.preparation)
        XCTAssertNil(device.feed)
        XCTAssertNotNil(room.notice)
    }
    func testDamagedPackOnOpenFailsClosed() async throws {
        let d = TestDevice()
        d.automated = false
        let room = MeetingCoordinator(device:d) { throw LocalFailure.damaged("识别模型") }
        room.setConsent(true)
        room.setInstalled(true)
        preview(room,d); room.begin()
        try await until(room,.preparation)
        XCTAssertFalse(room.state.installed)
        XCTAssertNil(d.feed)
    }
    func testCancellingWarmUpRejectsLateSession() async throws {
        let d = TestDevice()
        d.automated = false
        let room = MeetingCoordinator(device:d) {
            try? await Task.sleep(nanoseconds:35_000_000)
            return TestModels.stack()
        }
        room.setConsent(true)
        room.setInstalled(true)
        preview(room,d)
        room.begin()
        room.cancelSetup()
        try await Task.sleep(nanoseconds:80_000_000)
        XCTAssertEqual(room.state.phase,.preparation)
        XCTAssertEqual(d.switches,1)
        XCTAssertNil(d.feed)
    }
    func testRapidReopenWaitsForCancelledModelWarmUp() async throws {
        let device = TestDevice()
        device.automated = false
        let probe = WarmupProbe()
        let room = MeetingCoordinator(pairDevice:device,library:nil) { pair in
            await probe.start(pair)
            return TestModels.stack(pair:pair)
        }
        room.setInstalled(true)
        room.setConsent(true)
        room.selectPair(.tagalogEnglish)
        preview(room,device)
        room.begin()
        for _ in 0..<300 {
            if !(await probe.pairs).isEmpty { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        let initial = await probe.pairs
        XCTAssertEqual(initial,[.tagalogEnglish])
        room.cancelSetup()
        // Simulate a second cancellation while waiting for a non-cancellable
        // initializer. Only the last language is allowed to open the microphone.
        room.selectPair(.chineseEnglish)
        preview(room,device)
        room.begin()
        try await Task.sleep(nanoseconds:40_000_000)
        XCTAssertNil(device.feed)
        room.cancelSetup()
        room.selectPair(.japaneseEnglish)
        preview(room,device)
        room.begin()
        try await Task.sleep(nanoseconds:40_000_000)
        let pending = await probe.pairs
        let state = room.state.phase
        await probe.unblock()
        XCTAssertEqual(pending,[.tagalogEnglish])
        XCTAssertEqual(state,.loading)
        try await until(room,.live)
        let ordered = await probe.pairs
        let peak = await probe.maxActive
        XCTAssertEqual(ordered,[.tagalogEnglish,.japaneseEnglish])
        XCTAssertEqual(peak,1)
        XCTAssertEqual(room.plan?.pair,.japaneseEnglish)
        XCTAssertEqual(device.switches,4)
        room.finish()
        try await until(room,.review)
    }
    func testPacedDualFixtureDeliversBothLanguages() async throws {
        let d = TestDevice()
        let room = prepared(d)
        defer { d.close() }
        room.probe(.init(dual:true))
        for i in [0,1] { for _ in 0..<10 { d.push(i); room.tickPreview() } }
        room.choice = .separate(chinese:0,english:1)
        XCTAssertNotNil(room.validPlan)
        d.automated = true
        room.begin()
        try await until(room,.live)
        for _ in 0..<120 {
            if room.state.phase != .live || room.captions.rows.filter({ $0.final && !$0.waiting }).count >= 2 { break }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        XCTAssertEqual(room.state.phase,.live)
        XCTAssertNil(room.notice)
        let rows = room.captions.rows.filter { $0.final && !$0.waiting }.prefix(2)
        XCTAssertEqual(rows.map(\.lane),[0,1])
        XCTAssertEqual(rows.map(\.source),[.chinese,.english])
        XCTAssertEqual(rows.compactMap(\.translated),["The meeting starts at three.","请发送报告。"])
        room.finish()
        try await until(room,.review)
        XCTAssertNil(d.feed)
    }
    func testIndependentInputMappingIsActuallyUsed() async throws {
        let d = TestDevice()
        let room = prepared(d)
        room.probe(.init(dual:true))
        for _ in 0..<10 { d.push(1); room.tickPreview() }
        room.choice = .separate(chinese:1,english:0)
        XCTAssertNil(room.validPlan)
        for _ in 0..<10 { d.push(0); room.tickPreview() }
        XCTAssertNotNil(room.validPlan)
        room.begin()
        try await until(room,.live)
        for _ in 0..<49 { d.push(0) }
        for _ in 0..<17 { d.push(-1) }
        for _ in 0..<48 { d.push(1) }
        room.finish()
        try await until(room,.review)
        XCTAssertEqual(room.captions.rows.map(\.source),[.english,.chinese])
        XCTAssertEqual(room.captions.rows.map(\.lane),[0,1])
    }
    func testOverrunPausesInsteadOfJoiningFragments() async throws {
        let (room,d) = try await started()
        guard let feed = d.feed else { return XCTFail("no input") }
        var input = [Float](repeating:0.2,count:64001)
        input.withUnsafeMutableBufferPointer { p in
            XCTAssertFalse(feed.ring.push([p.baseAddress!],channels:1,frames:64001,stride:1))
        }
        try await until(room,.paused)
        XCTAssertEqual(room.state.cause,.overload)
        XCTAssertNil(d.feed)
        room.finish()
    }
}
#endif
