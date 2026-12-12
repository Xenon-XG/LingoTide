import Foundation
import CTinglan

/// A producer on the audio render thread and exactly one serial consumer.
/// An invalid buffer or back-pressure invalidates the stream instead of splicing audio.
final class CaptureRing: @unchecked Sendable {
    let channels: Int
    private let handle: OpaquePointer
    init(channels: Int, capacity: Int) throws {
        guard (1...32).contains(channels), (1...768_000).contains(capacity),
              let p = tl_ring_open(Int32(channels),Int32(capacity)) else { throw LocalFailure.audio }
        self.channels = channels
        handle = p
    }
    @discardableResult
    func push(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames: Int, stride: Int) -> Bool {
        let pointers = UnsafeRawPointer(data).assumingMemoryBound(to: UnsafePointer<Float>?.self)
        return tl_ring_push(handle,pointers,Int32(channels),Int32(frames),Int32(stride)) == 1
    }
    func pop(maximum: Int = 4096) -> [[Float]]? {
        guard (1...65536).contains(maximum) else { return nil }
        var storage = [Float](repeating: 0, count: maximum*channels)
        let count = Int(tl_ring_pop(handle,&storage,Int32(maximum)))
        guard count > 0 else { return nil }
        return (0..<channels).map { c in Array(storage[c*maximum..<(c*maximum+count)]) }
    }
    var lost: UInt64 { tl_ring_lost(handle) }
    deinit { tl_ring_close(handle) }
}

// Streaming polyphase, windowed-sinc resampler. Phase and history survive tap
// boundaries; no implicit downmix across languages. DC/rumble high pass at 75 Hz.
struct Resampler {
    private let step: Double
    private let taps: Int
    private let coefficients: [[Float]]
    private var history: [Float]
    private var position: Double
    private var previousInput: Float = 0
    private var previousOutput: Float = 0
    init(rate: Double) {
        step = rate/16_000
        let half = min(112, max(16,Int(ceil(rate/16000))*10))
        taps = 2*half
        history = [Float](repeating: 0,count: half)
        position = Double(half)
        let cutoff = 0.92*min(1,16_000/rate)
        coefficients = (0..<128).map { phase -> [Float] in
            let fraction = Double(phase)/128
            var kernel: [Double] = []
            for k in (1-half)...half {
                let x = Double(k)-fraction
                let value = abs(x) < 1e-10 ? cutoff : sin(.pi*cutoff*x)/(.pi*x)
                let w = 0.42+0.5*cos(.pi*x/Double(half))+0.08*cos(2 * .pi*x/Double(half))
                kernel.append(value*w)
            }
            let total = kernel.reduce(0,+)
            return kernel.map { Float($0/total) }
        }
    }
    mutating func convert(_ input: [Float]) -> [Float] {
        var result = [Float]()
        result.reserveCapacity(Int(Double(input.count)/step)+2)
        if step == 1 {
            for x in input { result.append(filter(x.isFinite ? x : 0)) }
            return result
        }
        for x in input { history.append(x.isFinite ? x : 0) }
        let half = taps/2
        while Int(position)+half < history.count {
            let index = Int(position)
            let table = coefficients[min(127,Int((position-Double(index))*128))]
            let offset = index-half+1
            var sample: Float = 0
            for i in 0..<taps { sample += history[offset+i]*table[i] }
            result.append(filter(sample))
            position += step
        }
        let consumed = max(0,Int(position)-half)
        if consumed > 0 { history.removeFirst(consumed); position -= Double(consumed) }
        return result
    }
    private mutating func filter(_ input: Float) -> Float {
        let result = 0.971*(previousOutput+input-previousInput)
        previousOutput = result
        previousInput = input
        return max(-1,min(1,result))
    }
}

struct SpillDecision: Equatable {
    var mute: Int?
    var correlated = false
    var mirrored = false
}
struct SpillGuard {
    private var previous = [[Float]](repeating: [Float](repeating: 0,count: 512),count: 2)
    private var mirrors = 0
    // Compare both directions over a short acoustic delay. A level advantage
    // alone can never suppress the quiet side; independent turns survive.
    mutating func decide(_ frames: [[Float]], meters: [Meter]) -> SpillDecision {
        guard frames.count == 2, frames.allSatisfy({ $0.count == 512 }), meters.count == 2 else { return .init() }
        defer { previous = frames }
        guard min(meters[0].db,meters[1].db) > -63 else { mirrors = 0; return .init() }
        let a = previous[0]+frames[0], b = previous[1]+frames[1]
        var best: Float = 0
        var bestLag = 0
        func similarity(_ lag: Int, step: Int) -> Float {
            let offsetA = min(512,512+lag), offsetB = min(512,512-lag)
            var dot: Float = 0, xx: Float = 0, yy: Float = 0
            var i = 0
            while i < 512 {
                let x = a[offsetA+i], y = b[offsetB+i]
                dot += x*y; xx += x*x; yy += y*y
                i += step
            }
            return abs(dot)/sqrt(max(1e-16,xx*yy))
        }
        // Test every lag, including a path delayed by an odd sample count.
        // Subsample within each candidate, then verify at full bandwidth.
        for lag in -512...512 {
            let c = similarity(lag,step: 8)
            if c > best { best = c; bestLag = lag }
        }
        best = 0
        for lag in max(-512,bestLag-4)...min(512,bestLag+4) { best = max(best,similarity(lag,step: 1)) }
        let gap = abs(meters[0].db-meters[1].db)
        mirrors = best > 0.992 && gap < 4 ? mirrors+1 : 0
        let bleed = best > 0.74 && gap > 6.5
        return SpillDecision(mute: bleed ? (meters[0].db < meters[1].db ? 0 : 1) : nil,
                             correlated: best > 0.74, mirrored: mirrors >= 9)
    }
}

struct LevelControl {
    private(set) var floor: Float = -63
    private var gain: Float = 1
    private var room: [Float] = []
    private var update = 0
    mutating func apply(_ frame: [Float], meter: Meter, speech: Float) -> [Float] {
        // Wait for some background evidence at a hot start. After that,
        // the rolling lower quantile must also see speech frames, otherwise
        // sustained VAD hangover can freeze a stale estimate indefinitely.
        let eligible = update > 0 || speech < 0.95 || meter.db <= floor+2.5
        if eligible {
            room.append(meter.db)
            if room.count > 94 { room.removeFirst() }
            update += 1
        }
        if eligible && update % 4 == 0 {
            let quiet = room.sorted()[room.count/8]
            let estimate = min(-29,max(-78,quiet+0.7))
            if update <= 20 || estimate < floor { floor = estimate }
            else { floor += min(1.6,(estimate-floor)*0.12) }
        }
        // Smoothly attenuate stationary background in non-speech gaps. Keep
        // a quiet pre-roll; a hard gate can remove short consonants.
        let snr = meter.db-floor
        let target: Float = snr < 2 && speech < 0.65 ? 0.60 :
            min(2.8,max(0.78,pow(10,(-28-meter.db)/20)))
        let previous = gain
        gain += (target-gain)*(target < gain ? 0.17 : 0.06)
        gain = min(gain,0.96/max(0.001,meter.peak))
        let delta = (gain-previous)/Float(max(frame.count,1))
        var value = previous
        return frame.map { x in value += delta; return max(-0.99,min(0.99,x*value)) }
    }
}
