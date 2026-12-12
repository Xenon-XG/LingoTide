#if SWIFT_PACKAGE
import Foundation

// Console-only device. The same ring, coordinator, workers, clock, pause and
// review paths as the iOS UI are exercised by a paced signed-16 PCM source.
@MainActor private final class Pacer: AudioDevice {
    let permission = Permission.granted
    var canTryDual = false
    private(set) var feed: CaptureFeed?
    let route: ActiveRoute
    var choices: [InputPort] { route.ports }
    var signal: ((DeviceSignal) -> Void)?
    init(_ input: PCM) {
        let n = input.channels.count
        route = ActiveRoute(ports:[InputPort(id:"usb",name:"合成 USB",kind:.usb,channels:(0..<n).map(String.init))],
                            sampleRate:Double(input.rate),hardwareChannels:n,clientChannels:n,dualMode:false,channelMapAccepted:true)
    }
    func requestPermission() async -> Permission { permission }
    func open(_ request: InputRequest) throws -> CaptureFeed {
        let next = CaptureFeed(route:route,ring:try CaptureRing(channels:route.clientChannels,capacity:Int(route.sampleRate*1.5)))
        feed = next
        return next
    }
    func stillMatches(_ route: ActiveRoute) -> Bool { feed?.route == route }
    func close() { feed = nil }
    func deliver(_ block: [[Float]]) throws {
        guard let feed, block.count == feed.route.clientChannels else { throw LocalFailure.audio }
        var left = block[0]
        var right = block.count > 1 ? block[1] : [0]
        let sent = left.withUnsafeMutableBufferPointer { l in right.withUnsafeMutableBufferPointer { r in
            feed.ring.push([l.baseAddress!,r.baseAddress!],channels:block.count,frames:l.count,stride:1)
        }}
        if !sent { throw LocalFailure.overload }
    }
}

private struct TimedLine: Encodable {
    let start: Double, end: Double
    let original: String, translated: String
    let source: String, speaker: Int?, lane: Int
    let firstDraft: Double?, firstBilingualDraft: Double?, finalVisible: Double
    let flags: [String]
}
private struct TimedResult: Encodable {
    let fixture: String, modelVersion: String
    let load: Double, duration: Double, wall: Double
    let maxBacklog: Int, finalized: [TimedLine], cleared: Bool, optimized: Bool
}
extension ReplaySuite {
    @MainActor public static func timed(_ args: [String]) async throws {
        guard args.count == 4 else { throw LocalFailure.notPrepared }
        let catalog = try ModelCatalog.load(URL(fileURLWithPath:args[0]))
        let folder = URL(fileURLWithPath:args[1])
        let file = URL(fileURLWithPath:args[3])
        let pcm = try PCM(file)
        let device = Pacer(pcm)
        let controller = MeetingCoordinator(device:device) {
            try await Task.detached(priority:.userInitiated) {
                let store = LocalStore(root:folder,catalog:catalog)
                for a in catalog.assets { try store.validate(folder.appendingPathComponent(a.file),a) }
                return try InferenceStack(directory:folder)
            }.value
        }
        controller.setInstalled(true)
        controller.setConsent(true)
        controller.probe()
        // Explicit simulated independent level check for the virtual device.
        for i in pcm.channels.indices {
            let sample = (0..<512).map { Float(0.1*sin(Double($0)*0.23)) }
            var frame = Array(repeating:Array(repeating:Float(0),count:512),count:pcm.channels.count)
            frame[i] = sample
            for _ in 0..<14 { try device.deliver(frame); controller.tickPreview() }
        }
        if pcm.channels.count == 2 { controller.choice = .separate(chinese:0,english:1) }
        let loadStart = now()
        controller.begin()
        while controller.state.phase == .loading && now()-loadStart < 90 {
            try await Task.sleep(nanoseconds:10_000_000)
        }
        guard controller.state.phase == .live else { throw LocalFailure.notPrepared }
        var drafts = [UUID:Double](), translations = [UUID:Double](), finals = [UUID:Double]()
        var high = 0
        let start = now()
        func observe() {
            high = max(high,controller.waiting)
            let t = now()-start
            for row in controller.captions.rows {
                if !row.final && drafts[row.id] == nil { drafts[row.id] = t }
                if !row.final && row.translated != nil && translations[row.id] == nil { translations[row.id] = t }
                if row.final && row.translated != nil && finals[row.id] == nil { finals[row.id] = t }
            }
        }
        let n = pcm.channels[0].count
        let chunk = Int(Double(pcm.rate)*0.032)
        for i in stride(from:0,to:n,by:chunk) {
            let last = min(n,i+chunk)
            let deadline = start+Double(last)/Double(pcm.rate)
            let remaining = deadline-now()
            if remaining > 0 { try await Task.sleep(nanoseconds:UInt64(remaining*1e9)) }
            observe()
            guard controller.state.phase == .live else { throw LocalFailure.audio }
            try device.deliver(pcm.channels.map { Array($0[i..<last]) })
        }
        controller.finish()
        while controller.state.phase == .finishing && now()-start < Double(n)/Double(pcm.rate)+30 {
            try await Task.sleep(nanoseconds:10_000_000)
            observe()
        }
        guard controller.state.phase == .review,device.feed == nil else { throw LocalFailure.timeOut }
        observe()
        let output = controller.captions.rows.map { row in
            TimedLine(start: Double(row.start)/16000,end:Double(row.end)/16000,original:row.original,
                      translated:row.translated ?? "",source:row.source.tag,speaker:row.speaker,lane:row.lane,
                      firstDraft:drafts[row.id],firstBilingualDraft:translations[row.id],
                      finalVisible:finals[row.id] ?? -1,flags:row.flags.map(\.rawValue).sorted())
        }
        controller.clear()
        let record = TimedResult(fixture:file.lastPathComponent,modelVersion:catalog.version,load:start-loadStart,
            duration:Double(n)/Double(pcm.rate),wall:now()-start,maxBacklog:high,finalized:output,
            cleared:controller.captions.rows.isEmpty && !controller.state.hasMeeting,optimized:controller.optimized)
        let writer=JSONEncoder()
        writer.outputFormatting=[.sortedKeys,.prettyPrinted]
        try writer.encode(record).write(to:URL(fileURLWithPath:args[2]),options:.atomic)
        print(record.fixture,"visible",record.finalized.count,"closed",record.cleared,"seconds",record.wall,"maxQueue",record.maxBacklog)
    }
}
#endif
