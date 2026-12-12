import XCTest
import CTinglan
#if SWIFT_PACKAGE
@testable import TinglanCore
#else
@testable import Tinglan
#endif

func routeForTest(_ channels: Int = 2,kind: PortKind = .usb,rate: Double = 16000) -> ActiveRoute {
    ActiveRoute(ports: [InputPort(id:"primary",name:"Input",kind: kind,channels:(0..<channels).map { "ch\($0)" })],
                sampleRate: rate,hardwareChannels: channels,clientChannels: channels,dualMode: false,channelMapAccepted: true)
}
func proofForTest(_ route: ActiveRoute, lanes: [Int]) -> MicProof {
    var proof = MicProof(route: route)
    for lane in lanes {
        var levels = Array(repeating: Meter.quiet,count: route.clientChannels)
        levels[lane] = Meter(db: -20,peak: 0.5)
        for _ in 0..<10 { proof.observe(levels: levels,frames: Int(route.sampleRate/32)) }
    }
    return proof
}
func singlePlan(rate: Double = 16000, lock: Language? = nil) throws -> CapturePlan {
    let route = routeForTest(1,kind: .builtIn,rate: rate)
    return try CapturePlan(.single(lane: 0,lock: lock),proof: proofForTest(route,lanes: [0]),current: route)
}

final class RouteTests: XCTestCase {
    func testBuiltInArrayAndSingleHFPDoNotBecomeIndependentMics() throws {
        for kind: PortKind in [.builtIn,.hfp,.bluetoothLE,.other,.wiredHeadset] {
            let route = routeForTest(2,kind: kind)
            let proof = proofForTest(route,lanes: [0,1])
            XCTAssertEqual(route.lanes.map(\.id),[0])
            XCTAssertThrowsError(try CapturePlan(.separate(chinese: 0,english: 1),proof: proof,current: route))
            let plan = try CapturePlan(.single(lane: 0,lock: .english),proof: proof,current: route)
            XCTAssertEqual(plan.bindings,[LaneBinding(index: 0,lock: .english)])
        }
    }
    func testMultiplePortsNeedActualDualModeAndExactOffset() throws {
        var route = routeForTest(2,kind: .builtIn)
        route.ports.append(.init(id:"hfp",name:"Earphone",kind: .hfp,channels: ["speech"]))
        route.hardwareChannels = 3
        route.clientChannels = 3
        XCTAssertTrue(route.lanes.isEmpty)
        route.dualMode = true
        XCTAssertEqual(route.lanes.map(\.id),[0,2])
        let proof = proofForTest(route,lanes: [0,2])
        let plan = try CapturePlan(.separate(chinese: 2,english: 0),proof: proof,current: route)
        XCTAssertEqual(plan.bindings.map(\.index),[2,0])
        XCTAssertEqual(plan.bindings.map(\.lock),[.chinese,.english])
        route.ports.reverse()
        XCTAssertThrowsError(try plan.verify(route))
        XCTAssertThrowsError(try CapturePlan(.separate(chinese: 2,english: 0),proof: proof,current: route))
    }
    func testRejectDuplicatedChannelsAndOneSidedEvidence() throws {
        let route = routeForTest()
        var proof = MicProof(route: route)
        for _ in 0..<200 { proof.observe(levels: [.init(db:-20,peak:0.1),.init(db:-20,peak:0.1)],frames:512) }
        XCTAssertFalse(proof.allows(0,1))
        let one = proofForTest(route,lanes: [0])
        XCTAssertFalse(one.allows(0,1))
        let two = proofForTest(route,lanes: [1,0])
        XCTAssertThrowsError(try CapturePlan(.separate(chinese: 1,english: 1),proof: two,current: route))
        XCTAssertThrowsError(try CapturePlan(.separate(chinese: 0,english: 3),proof: two,current: route))
        _ = try CapturePlan(.separate(chinese: 1,english: 0),proof: two,current: route)
    }
    func testMissingMetadataAndRejectedChannelMap() {
        var r = routeForTest()
        r.ports[0].channels = []
        XCTAssertFalse(r.isParallel)
        r = routeForTest()
        r.channelMapAccepted = false
        XCTAssertFalse(r.isParallel)
        r = routeForTest()
        r.hardwareChannels = 1
        XCTAssertFalse(r.isParallel)
        r.sampleRate = 0
        XCTAssertTrue(r.lanes.isEmpty)
    }
    func testUnplugOrBluetoothRateChangeInvalidatesPlan() throws {
        let route = routeForTest(1,kind:.hfp,rate:16000)
        let plan = try CapturePlan(.single(lane:0,lock:nil),proof: proofForTest(route,lanes:[0]),current:route)
        XCTAssertThrowsError(try plan.verify(routeForTest(1,kind:.hfp,rate:8000)))
        XCTAssertThrowsError(try plan.verify(routeForTest(1,kind:.builtIn)))
        XCTAssertNoThrow(try plan.verify(route))
    }
    func testRingExactlyPreservesChannelsAndRejectsOverflow() throws {
        let ring = try CaptureRing(channels:2,capacity:5)
        func push(_ a: [Float], _ b: [Float]) -> Bool {
            var a = a, b = b
            return a.withUnsafeMutableBufferPointer { pa in b.withUnsafeMutableBufferPointer { pb in
                let inputs = [pa.baseAddress!,pb.baseAddress!]
                return ring.push(inputs,channels:2,frames:pa.count,stride:1)
            }}
        }
        XCTAssertTrue(push([1,2,3],[7,8,9]))
        XCTAssertEqual(ring.pop(maximum:2),[[1,2],[7,8]])
        XCTAssertTrue(push([4,5,6,7],[10,11,12,13]))
        XCTAssertFalse(push([8],[14]))
        XCTAssertEqual(ring.lost,1)
        XCTAssertEqual(ring.pop(maximum:8),[[3,4,5,6,7],[9,10,11,12,13]])
        XCTAssertNil(ring.pop())
    }
    func testRingInterleavedStride() throws {
        let ring = try CaptureRing(channels:2,capacity:4)
        var x: [Float] = [1,2,3,4,5,6]
        x.withUnsafeMutableBufferPointer { p in
            XCTAssertTrue(ring.push([p.baseAddress!,p.baseAddress!+1],channels:2,frames:3,stride:2))
        }
        XCTAssertEqual(ring.pop(),[[1,3,5],[2,4,6]])
    }
}
