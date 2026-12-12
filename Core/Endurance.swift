#if SWIFT_PACKAGE
import Foundation

// Faster-than-real-time pressure test. No wall-time pacing or disk recording.
// Keep the same VAD state, tokenizers, speaker bank and caption ledger throughout.
private struct Interval: Encodable {
    let pass: Int, sampleClock: Int
    let seconds: Double, light: Bool
    let drafts: Int, finals: Int, translated: Int, residentKiB: Int?
    let rows: Int, retired: Int, voices: Int
}
private struct Endurance: Encodable {
    let source: String, sourceSeconds: Double, wallSeconds: Double
    let finalLines: Int, translated: Int, drafts: Int, retained: Int, retired: Int
    let unfinished: Int, checkpoints: [Interval]
}
private func residentKiB() -> Int? {
    #if os(Linux)
    let rss = try? String(contentsOfFile:"/proc/self/status",encoding:.utf8)
        .split(separator:"\n").first { $0.hasPrefix("VmRSS:") }
    return rss.flatMap { Int($0.filter(\.isNumber)) }
    #else
    return nil
    #endif
}

extension ReplaySuite {
    public static func endurance(_ args: [String]) throws {
        guard args.count == 5, let passes = Int(args[4]), (1...240).contains(passes) else { throw LocalFailure.notPrepared }
        let catalog = try ModelCatalog.load(URL(fileURLWithPath:args[0]))
        let folder = URL(fileURLWithPath:args[1])
        let store = LocalStore(root:folder,catalog:catalog)
        for asset in catalog.assets { try store.validate(folder.appendingPathComponent(asset.file),asset) }
        let input = URL(fileURLWithPath:args[3])
        let pcm = try PCM(input)
        let n = pcm.channels.count
        let route = ActiveRoute(ports:[.init(id:"loop",name:"synthetic",kind:.usb,channels:(0..<n).map(String.init))],
            sampleRate:Double(pcm.rate),hardwareChannels:n,clientChannels:n,dualMode:false,channelMapAccepted:true)
        var proof = MicProof(route:route)
        pcm.frames { data in proof.observe(levels:data.map(Meter.measure),frames:data[0].count) }
        let select: InputChoice = n == 1 ? .single(lane:0,lock:nil) : .separate(chinese:0,english:1)
        let plan = try CapturePlan(select,proof:proof,current:route)
        let models = try InferenceStack(directory:folder)
        let decoder = ConversationDecoder(models)
        let front = try AudioProcessor(plan:plan,makeDetector:models.makeDetector)
        var book = CaptionBook(), checkpoints: [Interval] = []
        var drafts = 0, finals = 0, complete = 0
        func submit(_ slices:[SpeechSlice]) throws {
            for slice in slices {
                try decoder.consume(slice,light:front.light) { event in
                    switch event {
                    case .original(let caption): if caption.final { finals += 1 } else { drafts += 1 }
                    case .translation(_,_,true,let result): if !result.text.isEmpty { complete += 1 }
                    default: break
                    }
                    book.apply(event)
                }
            }
        }
        let start = now()
        for pass in 1...passes {
            // Toggle the very same economical decode path used on iOS.
            front.light = ((pass-1)/5) % 2 == 1
            let before = now(), a=drafts, b=finals, c=complete
            try pcm.frames { frames in try submit(front.accept(frames)) }
            if pass == passes { try submit(front.flush()) }
            let dt = now()-before
            checkpoints.append(.init(pass:pass,sampleClock:front.cursor,seconds:dt,light:front.light,
                drafts:drafts-a,finals:finals-b,translated:complete-c,residentKiB:residentKiB(),
                rows:book.rows.count,retired:book.retired,voices:decoder.bank.count))
            if pass == 1 || pass % 5 == 0 {
                print("pass",pass,"audioSeconds",front.cursor/16000,"retained",book.rows.count,
                      "retired",book.retired,"complete",complete,"residentKiB",checkpoints.last?.residentKiB ?? -1)
            }
        }
        let record = Endurance(source:input.lastPathComponent,
            sourceSeconds:Double(pcm.channels[0].count*passes)/Double(pcm.rate),wallSeconds:now()-start,
            finalLines:finals,translated:complete,drafts:drafts,retained:book.rows.count,retired:book.retired,
            unfinished:book.rows.filter { !$0.final || $0.waiting }.count,checkpoints:checkpoints)
        let writer = JSONEncoder()
        writer.outputFormatting = [.prettyPrinted,.sortedKeys]
        try writer.encode(record).write(to:URL(fileURLWithPath:args[2]),options:.atomic)
        guard record.finalLines > 0, record.translated == record.finalLines, record.unfinished == 0,
              record.retained <= book.limit,record.retained+record.retired == record.finalLines else { throw LocalFailure.engine }
        print("PASS",record.sourceSeconds,"s of simulated audio in",record.wallSeconds,"s.")
    }
}
#endif
