import Foundation

struct SpeechSlice: Sendable {
    var id: UUID
    let lane: Int
    let lock: Language?
    let start: Int
    let end: Int
    let samples: [Float]
    var flags: Set<Review>
    let isFinal: Bool
    // Sample clock, not wall time, so pausing does not add artificial gaps.
    var duration: Double { Double(samples.count)/16000 }
    func part(_ range: Range<Int>, keepingID: Bool) -> SpeechSlice {
        SpeechSlice(id: keepingID ? id : UUID(),lane: lane,lock: lock,start: start+range.lowerBound,
                    end: start+range.upperBound,samples: Array(samples[range]),
                    flags: flags.union([.boundary]),isFinal: true)
    }
}

private struct Segmenter {
    static let size = 512
    static let roll = 7
    let binding: LaneBinding
    private var prefix: [[Float]] = []
    private var recent: [Bool] = []
    private var active = false
    private var sinceDraft = 0, trailing = 0, voiced = 0, weak = 0, noisy = 0
    private var start = 0
    private var id = UUID()
    private var flags: Set<Review> = []
    private var audio: [Float] = []
    private var continued = false
    init(binding: LaneBinding) { self.binding = binding }

    mutating func accept(_ frame: [Float], at offset: Int, score: Float, meter: Meter, floor: Float,
                         concurrent: Bool, spill: Bool, light: Bool) -> [SpeechSlice] {
        let aboveRoom = meter.db-floor
        let enoughEnergy = aboveRoom > 2.3 || score > 0.91 && aboveRoom > 0.8
        let speech = (score >= (active ? 0.28 : 0.43) || aboveRoom > 8 && score > 0.23)
            && enoughEnergy && meter.db > -68
        if !active {
            prefix.append(frame)
            if prefix.count > Self.roll { prefix.removeFirst() }
            recent.append(speech)
            if recent.count > 3 { recent.removeFirst() }
            guard recent.filter({$0}).count >= 2 else { return [] }
            start = offset - (prefix.count-1)*Self.size
            audio = prefix.flatMap { $0 }
            prefix.removeAll(keepingCapacity: true)
            recent.removeAll(keepingCapacity: true)
            active = true
            if continued { flags.insert(.boundary) }
            continued = false
        } else {
            audio.append(contentsOf: frame)
        }
        if speech {
            trailing = 0
            voiced += 1
            if meter.db < -43 { weak += 1 }
            if meter.db-floor < 8 { noisy += 1 }
            if concurrent { flags.insert(.overlap) }
            if meter.peak >= 0.985 { flags.insert(.clipped) }
        } else { trailing += 1 }
        if spill { flags.insert(.leak) }
        sinceDraft += 1
        // End quickly on a real silence. Avoid chopping isolated consonants.
        let gap = audio.count > 50_000 ? 14 : 18
        let hard = audio.count >= 110_592 // 6.912 s
        let phrase = audio.count > 76_800 && trailing >= 4
        if trailing >= gap || hard || phrase {
            if hard { flags.insert(.boundary) }
            return finish(continueAudio: hard && speech)
        }
        let interval = light ? 48 : (audio.count > 50_000 ? 34 : 24)
        if sinceDraft >= interval && trailing < 4 && voiced >= 4 {
            sinceDraft = 0
            return [snapshot(final: false)]
        }
        return []
    }
    private func snapshot(final: Bool) -> SpeechSlice {
        var issues = flags
        if weak > max(2,voiced/3) { issues.insert(.weak) }
        if noisy > max(3,voiced/3) { issues.insert(.noisy) }
        if voiced < 7 { issues.insert(.uncertain) }
        // Retain a short tail for final consonants and stop markers.
        let remove = max(0,trailing-7)*Self.size
        let frames = remove == 0 ? audio : Array(audio.dropLast(remove))
        return SpeechSlice(id: id,lane: binding.index,lock: binding.lock,start: start,
                           end: start+frames.count,samples: frames,flags: issues,isFinal: final)
    }
    mutating func finish(continueAudio: Bool = false) -> [SpeechSlice] {
        let result = active && voiced >= 2 && audio.count >= 1600 ? [snapshot(final: true)] : []
        let history = continueAudio ? Array(audio.suffix(3*Self.size)) : []
        self = Segmenter(binding: binding)
        if continueAudio {
            continued = true
            for i in stride(from: 0,to: history.count,by: Self.size) {
                prefix.append(Array(history[i..<(i+Self.size)]))
            }
        }
        return result
    }
}

final class AudioProcessor {
    private let plan: CapturePlan
    private let detectors: [SpeechDetecting]
    private var converters: [Resampler]
    private var levels: [LevelControl]
    private var segments: [Segmenter]
    private var spill = SpillGuard()
    private var buffers: [[Float]]
    private(set) var cursor: Int
    var light = false
    var recording: MeetingDraft?
    init(plan: CapturePlan, offset: Int = 0, makeDetector: () throws -> SpeechDetecting) throws {
        self.plan = plan
        self.cursor = offset
        self.detectors = try plan.bindings.map { _ in try makeDetector() }
        self.converters = plan.bindings.map { _ in Resampler(rate: plan.route.sampleRate) }
        self.levels = plan.bindings.map { _ in LevelControl() }
        self.segments = plan.bindings.map(Segmenter.init(binding:))
        self.buffers = plan.bindings.map { _ in [] }
    }
    func accept(_ channels: [[Float]]) throws -> [SpeechSlice] {
        guard channels.count == plan.route.clientChannels, let n = channels.first?.count,
              n > 0, n <= 65536, channels.allSatisfy({ $0.count == n }) else { throw LocalFailure.routeChanged }
        for (i,binding) in plan.bindings.enumerated() {
            let data = converters[i].convert(channels[binding.index])
            buffers[i].append(contentsOf: data)
        }
        var output: [SpeechSlice] = []
        var read = 0
        while buffers[0].count-read >= 512 {
            guard buffers.allSatisfy({$0.count >= read+512}) else { throw LocalFailure.audio }
            var frames = buffers.map { Array($0[read..<(read+512)]) }
            let meters = frames.map(Meter.measure)
            let decision = spill.decide(frames,meters: meters)
            if decision.mirrored { throw LocalFailure.splitInvalid }
            // Only selected lanes at the caption clock, before VAD, spill suppression and gain.
            recording?.appendPCM(frames,at:cursor)
            if let i = decision.mute { frames[i] = [Float](repeating: 0,count: 512) }
            var scores: [Float] = []
            for i in frames.indices {
                let p = try detectors[i].score(frames[i])
                scores.append(i == decision.mute ? 0 : p)
            }
            let overlap = scores.count == 2 && scores.indices.allSatisfy { scores[$0] >= 0.48 && meters[$0].db-levels[$0].floor > 3 }
            for i in frames.indices {
                let frame = levels[i].apply(frames[i],meter: meters[i],speech: scores[i])
                output += segments[i].accept(frame,at: cursor,score: scores[i],meter: meters[i],
                    floor: levels[i].floor,concurrent: overlap,spill: decision.correlated,light: light)
            }
            cursor += 512
            read += 512
        }
        if read > 0 { for i in buffers.indices { buffers[i].removeFirst(read) } }
        return output
    }
    func flush() throws -> [SpeechSlice] {
        var result: [SpeechSlice] = []
        // Drain the sinc tail and the last subframe on an intentional stop.
        let silence = [Float](repeating: 0,count: Int(ceil(plan.route.sampleRate*0.035)))
        result += try accept(Array(repeating: silence,count: plan.route.clientChannels))
        for i in segments.indices {
            result += segments[i].finish()
            buffers[i].removeAll()
            detectors[i].reset()
        }
        return result
    }
}
