#if DEBUG
import Foundation

// Injected only by the XCUITest launch flag. This file is excluded from the
// Release app by conditional compilation. It never opens the microphone.
@MainActor
final class TestDevice: AudioDevice {
    var permission: Permission
    var canTryDual = true
    var choices: [InputPort] = [
        .init(id:"test-mic",name:"合成输入",kind:.builtIn,channels:["Mono"]),
        .init(id:"test-usb",name:"测试声卡",kind:.usb,channels:["A","B"])
    ]
    var signal: ((DeviceSignal) -> Void)?
    var active: ActiveRoute?
    var switches = 0
    var closes = 0
    var automated = true
    var sampleFile: URL?
    var failNext = false
    var nextPermission: Permission = .granted
    private var pulse: Task<Void,Never>?
    private(set) var feed: CaptureFeed?
    init(permission: Permission = .granted) {
        self.permission = ProcessInfo.processInfo.arguments.contains("-DenyMicrophone") ? .denied : permission
    }
    deinit { pulse?.cancel() }
    func requestPermission() async -> Permission {
        permission = nextPermission
        return permission
    }
    func open(_ request: InputRequest) throws -> CaptureFeed {
        if failNext { failNext = false; throw LocalFailure.audio }
        guard permission == .granted else { throw LocalFailure.permission }
        close()
        switches += 1
        if let sampleFile { return try digital(sampleFile) }
        var ports = [request.preferredPort == "test-usb" ? choices[1] : choices[0]]
        if request.dual { ports = [choices[0],InputPort(id:"test-hfp",name:"合成耳麦",kind:.hfp,channels:["HFP"])] }
        let n = ports.reduce(0) { $0+$1.channels.count }
        let route = ActiveRoute(ports:ports,sampleRate:16000,hardwareChannels:n,clientChannels:n,
                                dualMode:request.dual,channelMapAccepted:true)
        let input = CaptureFeed(route:route,ring:try CaptureRing(channels:n,capacity:64000))
        active = route
        feed = input
        if automated {
            // Match a microphone tap: a busy main actor (alert, screenshot,
            // accessibility query) must not stop the synthetic sample clock.
            // Capture only this session's ring, never the next open device.
            let textOnly = ProcessInfo.processInfo.arguments.contains("-SyntheticLongMeeting") && switches >= 2
            pulse = Task.detached(priority: .userInitiated) { [input] in
                var frame = 0
                while !Task.isCancelled {
                    let part = frame%116
                    Self.send(textOnly ? -1 : part<43 ? 0 : part>=58 && part<101 ? n-1 : -1, to: input)
                    frame += 1
                    do { try await Task.sleep(nanoseconds:32_000_000) } catch { break }
                }
            }
        }
        return input
    }
    // This path is only used by the optional simulator integration test. It
    // does not bypass the real on-disk model catalog or the inference stack.
    // Accept only the three fixed synthetic test clips, never arbitrary recordings.
    private func digital(_ path: URL) throws -> CaptureFeed {
        let flags = ProcessInfo.processInfo.arguments
        // One real-model UI case opens a 16 kHz source, pauses, and re-probes
        // a 48 kHz USB source. A live pass plays each phrase exactly once.
        let swap = flags.contains("-TwoSyntheticInputs") && path.lastPathComponent == "room.wav"
        let usb = swap && switches >= 3
        let selected = usb ? path.deletingLastPathComponent().appendingPathComponent("japanese.wav") : path
        let digest = try LocalStore.digest(selected)
        let chinese = "16107d43f1971df18a4b28563091bb8151b0b4b3279b53f97f7c99bc800f4311"
        let japanese = "7431916c1d920ba255daf1615a8e3c755081717d493c77f2af3996b31dcb13dc"
        guard [chinese,japanese,"de97f82b0ab4f41701c96596724e3cd018318d6d9710a818ed0b85eb210f483d"].contains(digest),
              !swap || digest == (usb ? japanese : chinese) else { throw LocalFailure.unsafeFile }
        let clip = try PCM(selected)
        guard clip.rate == 16000,clip.channels.count == 1 else { throw LocalFailure.audio }
        choices = usb ? [.init(id:"fixture-usb",name:"合成 USB",kind:.usb,channels:["Mono"])] :
            [.init(id:"fixture-room",name:"合成会场",kind:.builtIn,channels:["Mono"])]
        canTryDual = false
        let ratio = usb ? 3 : 1
        let route = ActiveRoute(ports:choices,sampleRate:Double(16000*ratio),hardwareChannels:1,clientChannels:1,
                                dualMode:false,channelMapAccepted:false)
        let ring = try CaptureRing(channels:1,capacity:64000*ratio)
        let input = CaptureFeed(route:route,ring:ring)
        active = route
        feed = input
        let excerpt = digest == japanese && (usb || flags.contains("-EnglishExcerpt"))
        let mono = excerpt ? Array(clip.channels[0].suffix(58744)) : swap ? Array(clip.channels[0].prefix(35200)) : clip.channels[0]
        let samples = usb ? mono.flatMap { [$0,$0,$0] } : mono
        let chunk = 512*ratio
        // Probe input can loop while the user chooses a channel. During a
        // real-model meeting play the fixed sample once, then keep delivering
        // silence on the same clock so the UI can be operated after the clip.
        let once = switches.isMultiple(of:2)
        pulse = Task.detached(priority: .userInitiated) { [ring,samples] in
            let start = DispatchTime.now().uptimeNanoseconds
            var step: UInt64 = 0
            while !Task.isCancelled {
                let blocks = UInt64((samples.count+chunk-1)/chunk)
                let from = Int(step%blocks)*chunk
                let to = min(from+chunk,samples.count)
                var block = once && step >= blocks ? [Float](repeating:0,count:chunk) : Array(samples[from..<to])
                if once && block.count < chunk { block += [Float](repeating:0,count:chunk-block.count) }
                let n = block.count
                block.withUnsafeMutableBufferPointer { p in
                    _ = ring.push([p.baseAddress!],channels:1,frames:n,stride:1)
                }
                step += 1
                let target = start+step*32_000_000
                let now = DispatchTime.now().uptimeNanoseconds
                if target > now {
                    do { try await Task.sleep(nanoseconds:target-now) } catch { return }
                } else { await Task.yield() }
            }
        }
        return input
    }
    func push(_ index: Int) {
        guard let feed else { return }
        Self.send(index, to: feed)
    }
    private nonisolated static func send(_ index: Int, to feed: CaptureFeed) {
        var a = [Float](repeating:0,count:512), b = a
        if index == 0 { a = (0..<512).map { 0.09*sin(Float($0)*0.154) } }
        if index == 1 { b = (0..<512).map { 0.10*sin(Float($0)*0.220) } }
        a.withUnsafeMutableBufferPointer { pa in b.withUnsafeMutableBufferPointer { pb in
            let data = [pa.baseAddress!,pb.baseAddress!]
            feed.ring.push(data,channels:feed.route.clientChannels,frames:512,stride:1)
        }}
    }
    func stillMatches(_ route: ActiveRoute) -> Bool { active == route }
    func close() {
        if feed != nil { closes += 1 }
        pulse?.cancel()
        pulse = nil
        active = nil
        feed = nil
    }
}

enum TestModels {
    private final class Gate: SpeechDetecting {
        func score(_ frame: [Float]) throws -> Float { Meter.measure(frame).peak > 0.01 ? 0.99 : 0.01 }
        func reset() {}
    }
    private final class Voice: AcousticRecognizing {
        let pair:MeetingPair
        init(_ pair:MeetingPair) { self.pair = pair }
        func transcribe(_ samples: [Float],lock: Language?) throws -> Hypothesis {
            if lock == .english { return Hypothesis(text:"Please send the report.",detected:.english) }
            switch pair.first {
            case .japanese: return Hypothesis(text:"会議は午後三時に始まります。",detected:.japanese)
            case .tagalog: return Hypothesis(text:"Magsisimula ang pulong ng alas tres.",detected:.tagalog)
            default: return Hypothesis(text:"会议下午三点开始。",detected:.chinese)
            }
        }
        func embedding(_ samples: [Float]) throws -> [Float] {
            [Float(1)]+Array(repeating:Float(0),count:191)
        }
    }
    private final class Bilingual: Translating {
        let pair:MeetingPair
        init(_ pair:MeetingPair) { self.pair = pair }
        func translate(_ text: String,from language: Language,beam: Int) throws -> Translation {
            if language != .english { return Translation(text:"The meeting starts at three.") }
            switch pair.first {
            case .japanese: return Translation(text:"報告書を送ってください。")
            case .tagalog: return Translation(text:"Ipadala ang ulat.")
            default: return Translation(text:"请发送报告。")
            }
        }
    }
    static func stack(pair:MeetingPair = .chineseEnglish) -> InferenceStack {
        InferenceStack(acoustic:Voice(pair),interpreter:Bilingual(pair),pair:pair,detector:{ Gate() })
    }
}
#endif
