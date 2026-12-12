import Foundation
import Dispatch

struct InputRequest: Equatable, Sendable {
    var preferredPort: String? = nil
    var dual: Bool = false
}
struct CaptureFeed: Sendable {
    let route: ActiveRoute
    let ring: CaptureRing
}
enum DeviceSignal: Sendable {
    case route, interruption(Bool), reset, audioLost, thermal(Bool,Bool), memory
}
@MainActor protocol AudioDevice: AnyObject {
    var permission: Permission { get }
    var canTryDual: Bool { get }
    var choices: [InputPort] { get }
    var signal: ((DeviceSignal) -> Void)? { get set }
    func requestPermission() async -> Permission
    func open(_ request: InputRequest) throws -> CaptureFeed
    func stillMatches(_ route: ActiveRoute) -> Bool
    func close()
}

enum CaptureEvent: Sendable {
    case captions(CaptionUpdate)
    case meter([Meter], cursor: Int, waiting: Int)
    case failed(LocalFailure)
    case drained(cursor: Int)
}

private final class DecodeQueue: @unchecked Sendable {
    private var pending = SliceBacklog()
    private var consuming = false
    private var light = false
    private var failures = 0
    private let mutex = NSLock()
    private let queue = DispatchQueue(label:"app.tinglan.decode",qos:.userInitiated)
    private let decoder: ConversationDecoder
    private let publish: @Sendable (CaptureEvent) -> Void
    init(decoder: ConversationDecoder,publish: @escaping @Sendable (CaptureEvent) -> Void) {
        self.decoder = decoder
        self.publish = publish
    }
    var depth: Int { mutex.withLock { pending.jobs.count } }
    func submit(_ items: [SpeechSlice],light: Bool) throws {
        let kick = try mutex.withLock { () throws -> Bool in
            self.light = light
            for item in items { try pending.append(item) }
            guard !pending.jobs.isEmpty, !consuming else { return false }
            consuming = true
            return true
        }
        if kick { queue.async { [self] in drain() } }
    }
    private func drain() {
        while true {
            let pair = mutex.withLock { () -> (SpeechSlice?,Bool) in
                let next = pending.next()
                if next == nil { consuming = false }
                return (next, light || pending.jobs.count >= 2)
            }
            guard let item = pair.0 else { return }
            do {
                try decoder.consume(item,light: pair.1) { [publish] in publish(.captions($0)) }
                failures = 0
            } catch {
                failures += 1
                publish(.captions(.discard(item.id)))
                if failures >= 2 { publish(.failed(.engine)) }
                else { publish(.captions(.warning(.engine))) }
            }
        }
    }
    // Only called from the ingest queue after the final submit. Work ahead
    // of this barrier must complete before a pause can be resumed.
    func finish(cursor: Int) {
        mutex.withLock { pending.discardDrafts() }
        queue.async { [self] in
            drain()
            decoder.endInput()
            publish(.drained(cursor: cursor))
        }
    }
}

/// Live pipeline. Ingest, inference and presentation are separately serialized.
/// Audio callbacks never await neural inference or touch the UI.
final class LiveWorker: @unchecked Sendable {
    private let input: CaptureFeed
    private let front: AudioProcessor
    private let back: DecodeQueue
    private let publish: @Sendable (CaptureEvent) -> Void
    private let ingest = DispatchQueue(label: "app.tinglan.ingest",qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var stopping = false, faulted = false
    private var quietPolls = 0, lastMeter = -16000
    init(input: CaptureFeed,plan: CapturePlan,offset: Int,decoder: ConversationDecoder,recording: MeetingDraft? = nil,
         publish: @escaping @Sendable (CaptureEvent) -> Void) throws {
        try plan.verify(input.route)
        self.input = input
        self.publish = publish
        front = try AudioProcessor(plan: plan,offset: offset,makeDetector: decoder.models.makeDetector)
        front.recording = recording
        back = DecodeQueue(decoder: decoder,publish: publish)
    }
    func start(light: Bool) {
        ingest.async { [self] in
            guard !stopping else { return }
            front.light = light
            let source = DispatchSource.makeTimerSource(queue: ingest)
            source.setEventHandler { [weak self] in self?.pump() }
            source.schedule(deadline: .now(),repeating: .milliseconds(20),leeway: .milliseconds(4))
            timer = source
            source.resume()
        }
    }
    func setLight(_ light: Bool) { ingest.async { [self] in front.light = light } }
    private func pump() {
        guard !faulted && !stopping else { return }
        do {
            guard input.ring.lost == 0 else { throw LocalFailure.overload }
            var read = 0
            while read < 6, let channels = input.ring.pop() {
                read += 1
                try back.submit(front.accept(channels),light: front.light)
                if front.cursor-lastMeter >= 2400 {
                    lastMeter = front.cursor
                    publish(.meter(channels.map(Meter.measure),cursor: front.cursor,waiting: back.depth))
                }
            }
            quietPolls = read > 0 ? 0 : quietPolls+1
            if quietPolls > 110 { throw LocalFailure.timeOut }
        } catch {
            faulted = true
            timer?.cancel()
            publish(.failed(error as? LocalFailure ?? .audio))
        }
    }
    func stop(keepTail: Bool) {
        ingest.async { [self] in
            guard !stopping else { return }
            stopping = true
            timer?.cancel()
            timer = nil
            do {
                if keepTail && !faulted && input.ring.lost == 0 {
                    while let channels = input.ring.pop() {
                        try back.submit(front.accept(channels),light: front.light)
                    }
                }
                if !faulted { try back.submit(front.flush(),light: front.light) }
            } catch { publish(.captions(.warning(error as? LocalFailure ?? .engine))) }
            back.finish(cursor: front.cursor)
        }
    }
}
