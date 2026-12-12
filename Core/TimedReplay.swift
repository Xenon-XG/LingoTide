#if SWIFT_PACKAGE
import Foundation

// Console-only device. The same ring, coordinator, workers, clock, pause and
// review paths as the iOS UI are exercised by a paced signed-16 PCM source.
@MainActor private final class Pacer: AudioDevice {
    let permission = Permission.granted
    var canTryDual = false
    private(set) var feed: CaptureFeed?
    var route: ActiveRoute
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
    @MainActor public static func timed(_ args:[String],pairID:String = "zh-en",lock:String? = nil) async throws {
        guard args.count == 4,let pair = MeetingPair(rawValue:pairID) else { throw LocalFailure.notPrepared }
        let catalog = try ModelCatalog.load(URL(fileURLWithPath:args[0])).selected(pair)
        let folder = URL(fileURLWithPath:args[1])
        let file = URL(fileURLWithPath:args[3])
        let pcm = try PCM(file)
        let device = Pacer(pcm)
        let controller = MeetingCoordinator(pairDevice:device,library:nil) { selected in
            try await Task.detached(priority:.userInitiated) {
                let store = LocalStore(root:folder,catalog:catalog)
                for a in catalog.assets { try store.validate(folder.appendingPathComponent(a.file),a) }
                return try InferenceStack(directory:folder,pair:selected)
            }.value
        }
        controller.selectPair(pair)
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
        if pcm.channels.count == 2 && lock == nil { controller.choice = .separate(chinese:0,english:1) }
        else if let lock {
            guard pcm.channels.count == 1, let language = pair.languages.first(where: { $0.tag == lock }) else {
                throw LocalFailure.notPrepared
            }
            controller.choice = .single(lane:0,lock:language)
        }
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

#if SWIFT_PACKAGE
extension ReplaySuite {
    // CLI-only, fixed synthetic sources. Run by Scripts/check-history.py in
    // two separate processes using a fresh, disposable test library.
    @MainActor public static func verifyHistory(_ args:[String]) async throws {
        guard args.count == 5, ["write","open"].contains(args[0]) else { throw LocalFailure.notPrepared }
        let snapshot = URL(fileURLWithPath:args[1],isDirectory:true)
        guard snapshot.lastPathComponent.hasPrefix("TinglanAudit-") else { throw LocalFailure.unsafeFile }
        let store = MeetingLibrary(root:snapshot.appendingPathComponent("TinglanHistory",isDirectory:true))
        let catalog = try ModelCatalog.load(URL(fileURLWithPath:args[2]))
        let folder = URL(fileURLWithPath:args[3],isDirectory:true)
        let fixtures = URL(fileURLWithPath:args[4],isDirectory:true)
        let room = fixtures.appendingPathComponent("room.wav")
        let languages = fixtures.appendingPathComponent("japanese.wav")
        guard try LocalStore.digest(room) == "16107d43f1971df18a4b28563091bb8151b0b4b3279b53f97f7c99bc800f4311",
              try LocalStore.digest(languages) == "7431916c1d920ba255daf1615a8e3c755081717d493c77f2af3996b31dcb13dc" else {
            throw LocalFailure.unsafeFile
        }
        let models = LocalStore(root:folder,catalog:catalog)
        for asset in catalog.assets { try models.validate(folder.appendingPathComponent(asset.file),asset) }
        if args[0] == "open" {
            let records = try store.list()
            guard records.count == 2, let saved = records.first(where:{ $0.retained.audio }),
                  let stress = records.first(where:{ !$0.retained.audio }) else { throw ArchiveError.corrupt }
            let longMeeting = try store.open(stress.id)
            guard longMeeting.captions.count == 605,longMeeting.captions.first?.translated == "Final 1",
                  longMeeting.captions.last?.original == "定稿 605",longMeeting.sound == nil,
                  longMeeting.warnings.isEmpty else { throw ArchiveError.corrupt }
            let history = try store.open(saved.id)
            print("recorded_frames",history.soundFrames,"final_count",history.captions.count,"warnings",history.warnings.count)
            guard let voice = history.sound,history.warnings.isEmpty,history.captions.count == 2 else { throw ArchiveError.corrupt }
            let recorded = try PCM(voice)
            guard recorded.rate == 16000,recorded.channels.count == 1,
                  recorded.channels[0].count == saved.audioFrames,(93_900...95_500).contains(saved.audioFrames)
            else { throw ArchiveError.corrupt }
            let model = try LocalAcoustics(at:folder)
            for (i,caption) in history.captions.enumerated() {
                let expected = i == 0 ? "早上" : "report"
                let translation = i == 0 ? "morning" : "报告"
                print("offset",caption.start,"duration",caption.end-caption.start,"matched_lane",caption.lane)
                guard history.canSeek(caption),caption.lane == i,caption.end <= saved.audioFrames,
                      i == 0 ? caption.start < 16_000 : (35_000...44_000).contains(caption.start),
                      caption.original.lowercased().contains(expected),
                      caption.translated?.lowercased().contains(translation) == true else { throw ArchiveError.corrupt }
                let track = Array(recorded.channels[0][caption.start..<caption.end])
                let repeated = try model.transcribe(track,lock:caption.source)
                print("seek",caption.start,"lane",caption.lane,"source",caption.original,
                      "translation",caption.translated ?? "","decoded_from_wav",repeated.text)
                guard repeated.text.lowercased().contains(expected) else { throw ArchiveError.corrupt }
            }
            try store.delete(saved.id)
            try store.delete(stress.id)
            guard try store.list().isEmpty else { throw ArchiveError.remove }
            print("Verified 605 finals including first and last, both audio seeks, and cascading deletion.")
            return
        }
        guard try store.list().isEmpty else { throw LocalFailure.unsafeFile }
        let source = try PCM(room)
        let first = Array(source.channels[0].prefix(35200))
        let second = try PCM(languages).channels[0].suffix(58744).flatMap { [$0,$0,$0] }
        let device = Pacer(source)
        device.route = ActiveRoute(ports:[.init(id:"synth-a",name:"合成输入",kind:.builtIn,channels:["M"])],
            sampleRate:16000,hardwareChannels:1,clientChannels:1,dualMode:false,channelMapAccepted:false)
        let controller = MeetingCoordinator(device:device,library:store) { try InferenceStack(directory:folder) }
        let retention = Retention(text:true,audio:true)
        controller.setInstalled(true)
        controller.setRetention(retention)
        controller.setConsent(true)
        func wait(_ target:Phase) async throws {
            let until = now()+40
            while controller.state.phase != target && now()<until { try await Task.sleep(nanoseconds:15_000_000) }
            guard controller.state.phase == target else { throw LocalFailure.timeOut }
        }
        for (i,samples) in [first,second].enumerated() {
            if i == 1 {
                // More than a second of wall time, no samples recorded.
                try await Task.sleep(nanoseconds:1_600_000_000)
                device.route = ActiveRoute(ports:[.init(id:"synth-b",name:"合成 USB",kind:.usb,channels:["ignore","speech"])],
                    sampleRate:48000,hardwareChannels:2,clientChannels:2,dualMode:false,channelMapAccepted:true)
            }
            let n = i+1
            controller.probe(InputRequest(preferredPort:device.route.ports.first?.id))
            try device.deliver(Array(repeating:[Float](repeating:0.1,count:1024),count:n))
            controller.tickPreview()
            controller.choice = .single(lane:i,lock:i == 0 ? .chinese : .english)
            guard controller.validPlan != nil else { throw LocalFailure.notPrepared }
            controller.begin()
            try await wait(.live)
            let chunk = Int(device.route.sampleRate*0.032)
            let began = now()
            for index in stride(from:0,to:samples.count,by:chunk) {
                let end = min(samples.count,index+chunk)
                let remaining = began + Double(end)/device.route.sampleRate-now()
                if remaining > 0 { try await Task.sleep(nanoseconds:UInt64(remaining*1e9)) }
                let signal = Array(samples[index..<end])
                let ignore = [Float](repeating:0,count:signal.count)
                try device.deliver(i == 0 ? [signal] : [ignore,signal])
            }
            if i == 0 {
                controller.pause()
                try await wait(.paused)
                guard !controller.isRecording else { throw LocalFailure.audio }
            } else {
                controller.finish()
                try await wait(.review)
            }
        }
        guard await controller.save(title:"双语合成定位",keep:retention) else { throw ArchiveError.unavailable }
        let long = try MeetingDraft(store:store,plan:Retention(text:true),channels:1,pair:.chineseEnglish,created:Date())
        for i in 1...605 {
            long.appendCaption(Caption(id:UUID(),lane:0,start:i*16000,end:i*16000+8000,source:.chinese,speaker:1,
                original:"定稿 \(i)",final:true,translated:"Final \(i)",flags:[],waiting:false))
        }
        _ = try await long.save(title:"605 条合成定稿",frames:606*16000,keep:Retention(text:true))
        try Data("ready".utf8).write(to:snapshot.appendingPathComponent("complete"),options:.atomic)
        // The parent terminates this child once both atomic saves are complete.
        try await Task.sleep(nanoseconds:90_000_000_000)
    }
}
#endif
