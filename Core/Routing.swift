import Foundation

enum PortKind: String, Codable, Hashable, Sendable {
    case builtIn, usb, line, wiredHeadset, hfp, bluetoothLE, other
    var canExposeChannels: Bool { self == .usb || self == .line }
    var wireless: Bool { self == .hfp || self == .bluetoothLE }
    var secondary: Bool { self == .wiredHeadset || wireless }
}

struct InputPort: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var kind: PortKind
    // Order from AVAudioSessionPortDescription.channels, never channelNumber - 1.
    var channels: [String]
    var dataSource: String = ""
}
struct InputLane: Identifiable, Hashable, Sendable {
    let id: Int
    let portID: String
    let name: String
    let kind: PortKind
}

struct ActiveRoute: Hashable, Sendable {
    var ports: [InputPort]
    var sampleRate: Double
    var hardwareChannels: Int
    var clientChannels: Int
    var dualMode: Bool
    var channelMapAccepted: Bool
    var hasValidFormat: Bool {
        (8_000...192_000).contains(sampleRate) && (1...32).contains(clientChannels) &&
        !ports.isEmpty && Set(ports.map(\.id)).count == ports.count
    }
    var isParallel: Bool {
        guard hasValidFormat, clientChannels >= 2,
              hardwareChannels == clientChannels, channelMapAccepted,
              ports.allSatisfy({ !$0.channels.isEmpty }),
              ports.reduce(0, { $0+$1.channels.count }) == clientChannels else { return false }
        if ports.count == 1 { return ports[0].kind.canExposeChannels }
        return ports.count == 2 && dualMode &&
            ports.contains(where: { $0.kind == .builtIn }) &&
            ports.contains(where: { $0.kind.secondary })
    }
    var lanes: [InputLane] {
        guard hasValidFormat else { return [] }
        guard isParallel else {
            // No unsound guesses about the order of two devices.
            guard ports.count == 1 else { return [] }
            return [InputLane(id: 0,portID: ports[0].id,name: ports[0].name,kind: ports[0].kind)]
        }
        var answer: [InputLane] = []
        var global = 0
        for port in ports {
            for (local,_) in port.channels.enumerated() {
                defer { global += 1 }
                // A built-in array can deliver stereo; those are not independently
                // selectable microphone capsules. Offer only the first mix.
                guard local == 0 || port.kind.canExposeChannels else { continue }
                let suffix = port.kind.canExposeChannels && port.channels.count > 1 ? " · 声道 \(local+1)" : ""
                answer.append(InputLane(id: global,portID: port.id,name: port.name+suffix,kind: port.kind))
            }
        }
        return answer
    }
    var explanation: String {
        if lanes.isEmpty { return "当前输入与实际声道不一致，请切回单路重新检测。" }
        if isParallel && ports.count > 1 { return "检测到两个同时工作的输入。请先分别对着两支麦克风说话。" }
        if isParallel { return "同一设备提供多个声道。请确认两支麦克风没有被硬件混音。" }
        if ports.first?.kind == .builtIn { return "内建阵列由 iOS 统一处理。可共用输入自动判断语言，或锁定一种语言。" }
        if ports.first?.kind.wireless == true { return "耳麦当前提供一路输入。蓝牙通话带宽可能影响远场识别。" }
        return "当前只有一路可靠输入。可切换设备，共用输入自动判断语言或锁定语言。"
    }
}

struct Meter: Equatable, Sendable {
    var db: Float
    var peak: Float
    static let quiet = Meter(db: -96,peak: 0)
    static func measure(_ samples: [Float]) -> Self {
        guard !samples.isEmpty else { return .quiet }
        var power: Float = 0, peak: Float = 0
        for x in samples where x.isFinite { power += x*x; peak = max(peak, abs(x)) }
        return Meter(db: max(-96,10*log10(max(1e-10,power/Float(samples.count)))), peak: peak)
    }
    var fraction: Double { min(1,max(0, Double(db+64)/60)) }
    var guidance: String {
        if peak >= 0.985 { return "太响，请稍远一点" }
        if db < -55 { return "等待声音" }
        if db < -38 { return "偏轻，请靠近一点" }
        return "音量合适"
    }
}

struct PairKey: Hashable, Sendable {
    let left: Int, right: Int
}
struct MicProof: Equatable, Sendable {
    let route: ActiveRoute
    private(set) var dominant: Set<PairKey> = []
    private var dwell: [PairKey:Double] = [:]
    private(set) var received = false
    // A brief independent level test for each ordered pair. Never persist
    // this evidence or infer independence just from nominal channel count.
    mutating func observe(levels: [Meter], frames: Int) {
        guard levels.count == route.clientChannels, frames > 0, route.hasValidFormat else { return }
        received = true
        guard route.isParallel else { return }
        for a in route.lanes {
            for b in route.lanes where b.id != a.id {
                let key = PairKey(left: a.id,right: b.id)
                if levels[a.id].db >= -48 && levels[a.id].db-levels[b.id].db >= 8 && levels[a.id].peak < 0.985 {
                    dwell[key,default: 0] += min(0.12, Double(frames)/route.sampleRate)
                    if dwell[key,default: 0] >= 0.19 { dominant.insert(key) }
                } else { dwell[key] = 0 }
            }
        }
    }
    init(route: ActiveRoute) { self.route = route }
    func heard(_ a: Int, against b: Int) -> Bool { dominant.contains(PairKey(left: a,right: b)) }
    func allows(_ a: Int,_ b: Int) -> Bool { a != b && heard(a,against: b) && heard(b,against: a) }
}
enum InputChoice: Equatable, Sendable {
    case single(lane: Int, lock: Language?)
    case separate(chinese: Int, english: Int)
}
struct LaneBinding: Equatable, Sendable {
    let index: Int
    let lock: Language?
}
struct CapturePlan: Equatable, Sendable {
    let route: ActiveRoute
    private(set) var bindings: [LaneBinding]
    let pair: MeetingPair
    init(_ choice: InputChoice, proof: MicProof, current: ActiveRoute, pair: MeetingPair = .chineseEnglish) throws {
        self.pair = pair
        guard current == proof.route else { throw LocalFailure.routeChanged }
        guard proof.received else { throw LocalFailure.notPrepared }
        let ids = Set(current.lanes.map(\.id))
        switch choice {
        case let .single(lane,lock):
            guard ids.contains(lane), pair.automatic || lock != nil, lock.map({ pair.languages.contains($0) }) ?? true else { throw LocalFailure.audio }
            bindings = [LaneBinding(index: lane,lock: lock)]
        case let .separate(zh,en):
            guard current.isParallel, ids.contains(zh), ids.contains(en), proof.allows(zh,en) else {
                throw LocalFailure.splitInvalid
            }
            bindings = [LaneBinding(index: zh,lock: pair.first), LaneBinding(index: en,lock: pair.second)]
        }
        route = current
    }
    func relocking(to lock: Language?) -> Self {
        guard bindings.count == 1,let binding = bindings.first,
              lock.map(pair.languages.contains) ?? pair.automatic else { return self }
        var copy = self
        copy.bindings = [LaneBinding(index:binding.index,lock:lock)]
        return copy
    }
    func verify(_ live: ActiveRoute) throws {
        guard live == route else { throw LocalFailure.routeChanged }
    }
    var summary: String {
        bindings.compactMap { binding in
            guard let name = route.lanes.first(where: { $0.id == binding.index })?.name else { return nil }
            return (binding.lock?.title ?? pair.shortTitle+"自动") + " · " + name
        }.joined(separator: "\n")
    }
}
