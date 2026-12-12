import Foundation

struct Caption: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    let lane: Int
    let start: Int
    let end: Int
    let source: Language
    let speaker: Int?
    let original: String
    let final: Bool
    var translated: String?
    var flags: Set<Review>
    var stable: String = ""
    var waiting: Bool = true
    var destination: Language? = nil
    var target: Language { destination ?? source.target }
    var interrupted: Bool { !final && flags.contains(.gap) }
    var settled: Bool { final || interrupted }
    var speakerName: String { speaker.map { "发言人 \($0)" } ?? "发言人待定" }
    var stamp: String { TimeLabel.format(start/16_000) }
}

enum TimeLabel {
    static func format(_ seconds: Int) -> String {
        let t = max(0,seconds)
        let short = String(format: "%02d:%02d",(t/60)%60,t%60)
        return t < 3600 ? short : String(format: "%d:",t/3600)+short
    }
}

enum CaptionUpdate: Sendable {
    case original(Caption)
    case translation(UUID, end: Int, final: Bool, result: Translation)
    case discard(UUID)
    case warning(LocalFailure)
}
struct CaptionBook {
    private(set) var rows: [Caption] = []
    private(set) var retired = 0
    let limit: Int
    init(limit: Int = 600) { self.limit = max(4,limit) }

    static func common(_ first: String,_ second: String) -> String {
        let prefix = String(zip(first,second).prefix(while: { $0 == $1 }).map(\.0))
        if first == second { return first }
        if let last = prefix.last, last.isASCII, last.isLetter {
            return String(prefix.reversed().drop(while: { $0.isASCII && $0.isLetter }).reversed())
        }
        return prefix
    }
    @discardableResult mutating func apply(_ update: CaptionUpdate) -> Bool {
        switch update {
        case .original(var incoming):
            guard !incoming.original.isEmpty else { return false }
            if let i = rows.firstIndex(where: { $0.id == incoming.id }) {
                let prior = rows[i]
                guard !prior.settled, incoming.final || incoming.end > prior.end else { return false }
                incoming.stable = incoming.final ? incoming.original : Self.common(prior.original,incoming.original)
                if prior.original == incoming.original && prior.source == incoming.source && !incoming.final {
                    incoming.translated = prior.translated
                }
                rows[i] = incoming
            } else {
                if incoming.final { incoming.stable = incoming.original }
                let i = rows.firstIndex { ($0.start,$0.lane) > (incoming.start,incoming.lane) } ?? rows.endIndex
                rows.insert(incoming,at: i)
                while rows.count > limit, let old = rows.firstIndex(where: \.settled) {
                    rows.remove(at: old)
                    retired += 1
                }
            }
        case let .translation(id,end,final,result):
            guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].end == end,
                  rows[i].final == final, rows[i].waiting else { return false }
            rows[i].translated = result.text.isEmpty ? nil : result.text
            rows[i].waiting = false
            rows[i].flags.formUnion(result.flags)
            rows[i].flags.formUnion(DetailCheck.check(source:rows[i].original,target:result.text))
        case .discard(let id):
            guard let i = rows.firstIndex(where: { $0.id == id && !$0.final }) else { return false }
            rows.remove(at: i)
        case .warning: return false
        }
        return true
    }
    mutating func closeDrafts() {
        for index in rows.indices where !rows[index].final || rows[index].waiting {
            rows[index].waiting = false
            rows[index].flags.formUnion([.gap,.incomplete])
        }
    }
}

final class InferenceStack {
    let acoustic: AcousticRecognizing
    let interpreter: Translating
    let makeDetector: () throws -> SpeechDetecting
    let optimized: Bool
    let pair: MeetingPair
    init(directory: URL,pair: MeetingPair = .chineseEnglish) throws {
        self.pair = pair
        acoustic = try LocalAcoustics(at:directory,pair:pair)
        let local = try LocalInterpreter(at:directory,pair:pair)
        interpreter = local
        optimized = local.optimized
        makeDetector = { try VoiceDetector(at: directory) }
    }
    init(acoustic: AcousticRecognizing, interpreter: Translating, pair: MeetingPair = .chineseEnglish, detector: @escaping () throws -> SpeechDetecting) {
        self.pair = pair
        self.acoustic = acoustic
        self.interpreter = interpreter
        self.makeDetector = detector
        optimized = false
    }
}

/// One instance per meeting. It owns the short-lived anonymous speaker
/// prototypes. All calls are serialized by the inference worker.
final class ConversationDecoder {
    let models: InferenceStack
    private(set) var bank: SpeakerBank
    private var previous: [Int:Language] = [:]
    private var previousWords: [Int:(String,Int)] = [:]
    private var lastDraft: [UUID:String] = [:]
    init(_ models: InferenceStack, bank: SpeakerBank = SpeakerBank()) { self.models = models; self.bank = bank }
    func consume(_ slice: SpeechSlice, light: Bool = false, emit: (CaptionUpdate) -> Void) throws {
        var input = slice
        if input.isFinal {
            lastDraft[input.id] = nil
            if !input.flags.contains(.overlap) {
                let frames = try models.acoustic.segments(input.samples)
                let turns = TurnMap(classes: frames,samples: input.samples)
                var cuts = turns.cuts
                if turns.overlap || turns.uncertain {
                    input.flags.formUnion([.speaker,.overlap])
                } else if !light && cuts.isEmpty && input.samples.count >= 40_000 {
                    let boundary = try TurnBoundary.inspect(input.samples, using: models.acoustic)
                    if let cut = boundary.split { cuts = [cut] }
                    else if boundary.uncertain { input.flags.insert(.speaker) }
                }
                // A local powerset window can use only three labels. Check
                // long subsegments independently for missed same-language turns.
                if !light && !turns.overlap && !turns.uncertain && !cuts.isEmpty {
                    var corrected = [Int]()
                    var from = 0
                    for to in cuts + [input.samples.count] {
                        if to-from >= 40_000 {
                            let sub = Array(input.samples[from..<to])
                            if let extra = try TurnBoundary.inspect(sub,using:models.acoustic).split {
                                corrected.append(from+extra)
                            }
                        }
                        if to < input.samples.count { corrected.append(to) }
                        from = to
                    }
                    cuts = corrected
                }
                if !cuts.isEmpty {
                    var last = 0
                    for stop in cuts+[input.samples.count] {
                        try process(input.part(last..<stop,keepingID: last == 0),light: light,emit: emit)
                        last = stop
                    }
                    return
                }
            }
        }
        try process(input,light: light,emit: emit)
    }
    // A paused meeting reuses the voice bank, but unfinished hypotheses and
    // language hints cannot carry into a new input assignment.
    func endInput() {
        lastDraft.removeAll()
        previous.removeAll()
        previousWords.removeAll()
    }
    private func process(_ slice: SpeechSlice, light: Bool, emit: (CaptionUpdate) -> Void) throws {
        var h = try models.acoustic.transcribe(slice.samples,lock: slice.lock)
        if slice.flags.contains(.boundary), let (old,end) = previousWords[slice.lane], slice.start < end {
            h.text = Self.trimRepeatedBoundary(old,h.text)
        }
        guard h.text.contains(where: { $0.isLetter || $0.isNumber }) else {
            if slice.isFinal { emit(.discard(slice.id)) }
            return
        }
        let direction = Direction.resolve(h,forced: slice.lock,previous: previous[slice.lane],pair:models.pair)
        let language = direction.source
        var flags = slice.flags.union(direction.flags)
        var number: Int?
        if slice.isFinal {
            let vector = try models.acoustic.embedding(slice.samples)
            let clean = !flags.contains(.speaker) && !flags.contains(.clipped) &&
                (!flags.contains(.overlap) || slice.lock != nil && !flags.contains(.leak))
            let match = bank.assign(vector,seconds: slice.duration,clean: clean)
            number = match.number
            if match.uncertain { flags.insert(.speaker) }
            previous[slice.lane] = language
            previousWords[slice.lane] = (h.text,slice.end)
        }
        let priorDraft = lastDraft[slice.id]
        if !slice.isFinal {
            if priorDraft == h.text { return }
            lastDraft[slice.id] = h.text
        }
        let shouldTranslate = slice.isFinal || (!light && (priorDraft != nil || h.text.count >= 5))
        let row = Caption(id: slice.id,lane: slice.lane,start: slice.start,end: slice.end,source: language,
                          speaker: number,original: h.text,final: slice.isFinal,flags: flags,waiting: shouldTranslate,destination:models.pair.other(language))
        emit(.original(row))
        guard shouldTranslate else { return }
        do {
            let result = try models.interpreter.translate(h.text,from: language,beam: slice.isFinal && !light ? 2 : 1)
            emit(.translation(slice.id,end: slice.end,final: slice.isFinal,result: result))
        } catch {
            emit(.translation(slice.id,end: slice.end,final: slice.isFinal,
                              result: Translation(text: "",flags: [.incomplete])))
            if slice.isFinal { emit(.warning(.translate)) }
        }
    }
    // Trim an exact overlap at a forced chunk boundary only. Preserve real
    // repetitions separated by silence, and avoid clipping within English words.
    static func trimRepeatedBoundary(_ previous: String,_ current: String) -> String {
        let a = previous.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        guard a.count >= 2, current.count >= 3 else { return current }
        for length in stride(from: min(10,a.count,current.count-1),through: 2,by: -1) {
            let head = current.prefix(length)
            guard a.hasSuffix(head) else { continue }
            if head.allSatisfy(\.isASCII) {
                guard length >= 3, current.dropFirst(length).first?.isLetter != true,
                      a.dropLast(length).last?.isLetter != true else { continue }
            }
            return String(current.dropFirst(length)).trimmingCharacters(in: .whitespaces)
        }
        return current
    }
}

// Latest draft wins; finals take precedence over unstarted drafts. Producers
// get explicit back-pressure rather than unbounded arrays of microphone data.
struct SliceBacklog {
    private(set) var jobs: [SpeechSlice] = []
    let maximumFinals: Int
    init(maximumFinals: Int = 8) { self.maximumFinals = maximumFinals }
    mutating func append(_ job: SpeechSlice) throws {
        jobs.removeAll { !$0.isFinal && $0.id == job.id }
        if job.isFinal {
            let finals = jobs.lazy.filter(\.isFinal)
            guard finals.count < maximumFinals, finals.reduce(job.samples.count,{ $0+$1.samples.count }) <= 24*16000 else {
                throw LocalFailure.overload
            }
            jobs.insert(job,at: jobs.firstIndex(where: { !$0.isFinal }) ?? jobs.count)
        } else if jobs.count < 3 && !jobs.contains(where: { $0.isFinal && $0.id == job.id }) {
            jobs.append(job)
        }
    }
    mutating func next() -> SpeechSlice? { jobs.isEmpty ? nil : jobs.removeFirst() }
    mutating func discardDrafts() { jobs.removeAll { !$0.isFinal } }
}
