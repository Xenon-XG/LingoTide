#if SWIFT_PACKAGE || DEBUG
import Foundation
import CTinglan

struct PCM {
    let channels: [[Float]]
    let rate: Int
    init(_ url: URL) throws {
        let data = [UInt8](try Data(contentsOf: url))
        func word(_ i: Int) -> Int { Int(data[i]) | Int(data[i+1]) << 8 }
        func dword(_ i: Int) -> Int { word(i) | word(i+2) << 16 }
        guard data.count >= 44, String(decoding: data[0..<4],as: UTF8.self) == "RIFF",
              String(decoding: data[8..<12],as: UTF8.self) == "WAVE" else { throw LocalFailure.audio }
        var cursor = 12, sampleRate = 0, n = 0, payload: Range<Int>?
        while cursor+8 <= data.count {
            let group = String(decoding: data[cursor..<(cursor+4)],as: UTF8.self)
            let size = dword(cursor+4)
            cursor += 8
            guard cursor+size <= data.count else { throw LocalFailure.audio }
            if group == "fmt " {
                guard size >= 16, word(cursor) == 1, word(cursor+14) == 16 else { throw LocalFailure.audio }
                n = word(cursor+2)
                sampleRate = dword(cursor+4)
            } else if group == "data" { payload = cursor..<(cursor+size) }
            cursor += size+size%2
        }
        guard (1...2).contains(n), (8000...192000).contains(sampleRate),
              let range = payload, range.count % (2*n) == 0 else { throw LocalFailure.audio }
        var values = [[Float]](repeating: [],count: n)
        for k in stride(from: range.lowerBound,to: range.upperBound,by: 2*n) {
            for lane in 0..<n { values[lane].append(Float(Int16(truncatingIfNeeded: word(k+2*lane)))/32768) }
        }
        self.rate = sampleRate
        self.channels = values
    }
    func frames(_ block: ([[Float]]) throws -> Void) rethrows {
        let length = channels[0].count
        let packet = max(1,rate*32/1000)
        for start in stride(from: 0,to: length,by: packet) {
            let end = min(length,start+packet)
            try block(channels.map { Array($0[start..<end]) })
        }
    }
}

#endif
#if SWIFT_PACKAGE
private struct ReplayLine: Codable {
    let start: Double, end: Double
    let lang: String, original: String, translation: String
    let lane: Int, speaker: Int?
    let flags: [String]
    let completionAudioTime: Double
    let processingMS: Double
}
private struct Trial: Codable {
    let file: String
    let duration: Double
    let blocked: Bool
    let samples: Int
    let seconds: Double
    let drafts: Int
    let partialTranslations: Int
    let orphanDrafts: Int
    let final: [ReplayLine]
}
private struct Measurement: Codable {
    let runtime: String, version: String
    let graphOptimization: Bool
    let modelBytes: Int64
    let verifySeconds: Double
    let loadSeconds: Double
    let trials: [Trial]
}
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds)/1e9 }

public enum ReplaySuite {
    public static func prepare(_ args: [String]) async throws {
        guard args.count == 2 else { throw LocalFailure.notPrepared }
        let catalog = try ModelCatalog.load(URL(fileURLWithPath: args[0]))
        let folder = URL(fileURLWithPath: args[1],isDirectory: true)
        let store = LocalStore(root: folder.appendingPathComponent("TinglanModels"),catalog: catalog)
        let installer = ModelInstaller(store: store)
        let result = try await installer.perform(.fetch) { progress in
            if progress.received == progress.total { print("Transfer complete",progress.total) }
        }
        print("Verified", result.present.count,"files",result.installedBytes(catalog),"bytes")
        try store.requireReady()
    }
    public static func run(_ args: [String],pairID: String = "zh-en",lock:String? = nil) throws {
        guard args.count >= 4, let pair = MeetingPair(rawValue:pairID) else { throw LocalFailure.notPrepared }
        let catalog = try ModelCatalog.load(URL(fileURLWithPath:args[0])).selected(pair)
        let folder = URL(fileURLWithPath: args[1],isDirectory: true)
        let store = LocalStore(root: folder,catalog: catalog)
        let before = now()
        for asset in catalog.assets { try store.validate(folder.appendingPathComponent(asset.file),asset) }
        let verified = now()
        let models = try InferenceStack(directory:folder,pair:pair)
        let loaded = now()
        var trials = [Trial]()
        for file in args.dropFirst(3) {
            let inputURL = URL(fileURLWithPath: file)
            let pcm = try PCM(inputURL)
            let seconds = Double(pcm.channels[0].count)/Double(pcm.rate)
            let n = pcm.channels.count
            let route = ActiveRoute(ports: [.init(id: "synthetic",name: "Synthetic",kind: .usb,
                        channels: (0..<n).map { String($0) })],sampleRate: Double(pcm.rate),
                        hardwareChannels: n,clientChannels: n,dualMode: false,channelMapAccepted: true)
            var proof = MicProof(route: route)
            pcm.frames { data in proof.observe(levels: data.map(Meter.measure),frames: data[0].count) }
            let forced = pair.languages.first { $0.tag == lock }
            guard lock == nil || (forced != nil && n == 1) else { throw LocalFailure.notPrepared }
            let input: InputChoice = n == 1 ? .single(lane:0,lock:forced ?? pair.defaultLock) : .separate(chinese: 0,english: 1)
            guard let plan = try? CapturePlan(input,proof:proof,current:route,pair:pair) else {
                trials.append(Trial(file: inputURL.lastPathComponent,duration: seconds,blocked: true,
                    samples: pcm.channels[0].count,seconds: 0,drafts: 0,partialTranslations: 0,orphanDrafts: 0,final: []))
                print(inputURL.lastPathComponent,"rejected by channel proof")
                continue
            }
            let decoder = ConversationDecoder(models)
            var book = CaptionBook()
            let front = try AudioProcessor(plan: plan,makeDetector: models.makeDetector)
            let start = now()
            var drafts = 0, bilingual = 0, times: [UUID:(Double,Double)] = [:]
            func apply(_ slices: [SpeechSlice]) throws {
                for slice in slices {
                    let began = now()
                    try decoder.consume(slice) { update in
                        if case .original(let caption) = update, !caption.final { drafts += 1 }
                        if case let .translation(id,_,final,_) = update {
                            if final { times[id] = (Double(front.cursor)/16000,(now()-began)*1000) }
                            else { bilingual += 1 }
                        }
                        book.apply(update)
                    }
                }
            }
            try pcm.frames { data in try apply(front.accept(data)) }
            try apply(front.flush())
            let elapsed = now()-start
            let final = book.rows.filter(\.final).map { row -> ReplayLine in
                let t = times[row.id] ?? (-1,-1)
                return ReplayLine(start: Double(row.start)/16000,end: Double(row.end)/16000,
                    lang: row.source.tag,original: row.original,translation: row.translated ?? "",
                    lane: row.lane,speaker: row.speaker,flags: row.flags.map(\.rawValue).sorted(),
                    completionAudioTime: t.0,processingMS: t.1)
            }
            trials.append(Trial(file: inputURL.lastPathComponent,duration: seconds,blocked: false,samples: pcm.channels[0].count,
                    seconds: elapsed,drafts: drafts,partialTranslations: bilingual,
                    orphanDrafts: book.rows.filter { !$0.final }.count,final: final))
            print(inputURL.lastPathComponent, "final",final.count,"partial",drafts,"RTF",String(format: "%.3f",elapsed/seconds))
        }
        let result = Measurement(runtime: String(cString: tl_runtime_version()),version: catalog.version,graphOptimization: models.optimized,
            modelBytes: catalog.byteCount,verifySeconds: verified-before,loadSeconds: loaded-verified,trials: trials)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        try encoder.encode(result).write(to: URL(fileURLWithPath: args[2]), options: .atomic)
    }
}
#endif
