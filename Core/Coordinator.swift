import Foundation
import Observation

// Native decoder objects are confined to one owner. Protect a single handoff
// instead of treating their mutable inference state as safe for parallel use.
// The producer must stop using the object before publishing this container.
final class InferenceHandoff<Value: AnyObject>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Value?
    init(_ value: Value) { pending = value }
    func take() -> Value? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }
}

@Observable @MainActor
final class MeetingCoordinator {
    private(set) var state = MeetingState()
    private(set) var ports: [InputPort] = []
    private(set) var request = InputRequest()
    private(set) var route: ActiveRoute?
    private(set) var proof: MicProof?
    private(set) var meters: [Meter] = []
    private(set) var plan: CapturePlan?
    private(set) var captions = CaptionBook()
    private(set) var elapsed = 0
    private(set) var waiting = 0
    private(set) var notice: String?
    private(set) var light = false
    private(set) var optimized = true
    private(set) var revision = 0
    var choice: InputChoice = .single(lane: 0,lock: nil)
    @ObservationIgnored private let device: AudioDevice
    @ObservationIgnored private let prepare: @Sendable () async throws -> InferenceStack
    @ObservationIgnored private var preview: CaptureFeed?
    @ObservationIgnored private var poll: Task<Void,Never>?
    @ObservationIgnored private var opening: Task<Void,Never>?
    @ObservationIgnored private var live: LiveWorker?
    @ObservationIgnored private var decoder: ConversationDecoder?
    @ObservationIgnored private var retainedBank: SpeakerBank?
    @ObservationIgnored private var offset = 0
    @ObservationIgnored private var emptyPolls = 0
    @ObservationIgnored private var releaseAfterPause = false
    @ObservationIgnored private var needsReset = false

    init(device: AudioDevice, prepare: @escaping @Sendable () async throws -> InferenceStack) {
        self.device = device
        self.prepare = prepare
        state.permission = device.permission
        device.signal = { [weak self] signal in self?.handle(signal) }
    }
    var canTryDual: Bool { device.canTryDual }
    var validPlan: CapturePlan? {
        guard let route, let proof else { return nil }
        return try? CapturePlan(choice,proof: proof,current: route)
    }
    var canResume: Bool {
        state.phase == .paused && state.canProbe && state.installed && plan != nil && !needsReset
    }
    func setConsent(_ value: Bool) { if state.phase == .preparation { state.consent = value } }
    func setInstalled(_ available: Bool) {
        state.installed = available
        if !available && state.phase == .live { pause(.failed) }
    }
    func permit() async {
        guard state.phase == .preparation || state.phase == .paused else { return }
        state.permission = await device.requestPermission()
        if state.permission == .denied { notice = LocalFailure.permission.localizedDescription }
        else { notice = nil }
    }
    func clearNotice() { notice = nil }
    func foreground(_ active: Bool) {
        state.inForeground = active
        if !active {
            if state.phase == .live || state.phase == .loading || state.phase == .probing { pause(.background) }
        } else {
            state.permission = device.permission
            if state.permission != .granted && state.hasMeeting { invalidate(.permission) }
        }
    }
    func probe(_ selection: InputRequest = InputRequest()) {
        if state.phase == .probing { cancelSetup() }
        guard state.phase == .preparation || state.phase == .paused else { return }
        do {
            state.permission = device.permission
            try state.probe()
            // A failed two-device preview must never become a usable split
            // binding. Return to one visible input and require a fresh start.
            var selected = selection
            let input: CaptureFeed
            var fallback: String?
            do {
                input = try device.open(selection)
            } catch {
                guard selection.dual, device.permission == .granted else { throw error }
                device.close()
                selected = InputRequest()
                input = try device.open(selected)
                fallback = "未检测到可同时使用的内建麦克风与耳麦。已切回系统输入试麦，请确认后再开会。"
            }
            guard let first = input.route.lanes.first else { throw LocalFailure.audio }
            if state.hasMeeting && request != selected { plan = nil; needsReset = true }
            request = selected
            ports = device.choices
            route = input.route
            proof = MicProof(route: input.route)
            choice = .single(lane: first.id,lock: nil)
            preview = input
            meters = []
            emptyPolls = 0
            notice = fallback
            poll = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 65_000_000) } catch { break }
                    guard !Task.isCancelled else { break }
                    self?.tickPreview()
                }
            }
        } catch {
            cancelSetup()
            notice = (error as? LocalFailure ?? .audio).localizedDescription
        }
    }
    func tickPreview() {
        guard state.phase == .probing,let feed = preview else { return }
        guard device.stillMatches(feed.route),feed.ring.lost == 0 else { invalidate(.route); return }
        var received = false
        var evidence = proof
        var values: [Meter] = []
        while let block = feed.ring.pop(maximum: 2048) {
            received = true
            values = block.map(Meter.measure)
            evidence?.observe(levels: values,frames: block[0].count)
        }
        if received {
            emptyPolls = 0
            proof = evidence
            meters = values
        } else {
            emptyPolls += 1
            if emptyPolls > 36 { cancelSetup(); notice = LocalFailure.timeOut.localizedDescription }
        }
    }
    private func closeProbe() {
        poll?.cancel()
        poll = nil
        preview = nil
        device.close()
        meters = []
    }
    func cancelSetup() {
        guard state.phase == .loading || state.phase == .probing else { return }
        opening?.cancel()
        opening = nil
        closeProbe()
        state.cancelSetup()
        proof = nil
        route = nil
    }
    func begin() {
        guard state.phase == .probing, let valid = validPlan else {
            notice = LocalFailure.splitInvalid.localizedDescription; return
        }
        open(valid)
    }
    func resume() {
        guard canResume,let plan else { return }
        do { try state.probe(); open(plan) }
        catch { notice = error.localizedDescription }
    }
    private func open(_ candidate: CapturePlan) {
        let token: Int
        do { token = try state.start(hasValidPlan: true) }
        catch { notice = error.localizedDescription; return }
        closeProbe()
        proof = nil
        route = nil
        notice = nil
        let prepare = self.prepare
        let cached = decoder
        let continuity = retainedBank ?? SpeakerBank()
        opening = Task { [weak self] in
            do {
                let next: ConversationDecoder
                if let cached { next = cached }
                else { next = ConversationDecoder(try await prepare(),bank: continuity) }
                try Task.checkCancellation()
                guard let self, self.state.generation == token, self.state.phase == .loading else { return }
                self.state.permission = self.device.permission
                guard self.state.permission == .granted else { throw LocalFailure.permission }
                let feed = try self.device.open(self.request)
                try candidate.verify(feed.route)
                let worker = try LiveWorker(input: feed,plan: candidate,offset: self.offset,decoder: next) { [weak self] event in
                    DispatchQueue.main.async { [weak self] in self?.receive(event,token: token) }
                }
                try self.state.opened(token)
                self.optimized = next.models.optimized
                self.plan = candidate
                self.needsReset = false
                self.retainedBank = nil
                self.decoder = next
                self.live = worker
                self.opening = nil
                worker.start(light: self.light)
            } catch {
                guard let self, self.state.generation == token else { return }
                self.device.close()
                self.state.cancelSetup()
                self.opening = nil
                self.plan = nil
                let failure = error as? LocalFailure ?? .engine
                switch failure {
                case .missing, .damaged, .incompatible, .catalog, .model: self.state.installed = false
                default: break
                }
                self.notice = failure.localizedDescription
            }
        }
    }
    private func receive(_ event: CaptureEvent,token: Int) {
        guard token == state.generation, state.acceptsEvents else { return }
        switch event {
        case .captions(.warning(let failure)): notice = failure.localizedDescription
        case .captions(let update):
            if captions.apply(update) { revision &+= 1 }
        case let .meter(values,cursor,depth):
            guard state.phase == .live else { return }
            meters = values
            elapsed = cursor/16000
            waiting = depth
            state.permission = device.permission
            if state.permission != .granted { invalidate(.permission) }
            else if let plan, !device.stillMatches(plan.route) { invalidate(.route) }
        case .failed(let failure):
            if failure == .overload { pause(.overload) }
            else if failure == .routeChanged || failure == .splitInvalid { invalidate(.route) }
            else { invalidate(.failed) }
            notice = failure.localizedDescription
        case .drained(let cursor):
            offset = cursor
            elapsed = cursor/16000
            waiting = 0
            meters = []
            live = nil
            captions.closeDrafts()
            state.drained(token)
            if state.phase == .review { release() }
            else if releaseAfterPause { discardDecoder() }
        }
    }
    func pause(_ reason: PauseCause = .user) {
        let previous = state.phase
        if previous == .loading || previous == .probing { cancelSetup() }
        state.pause(reason)
        if previous == .live {
            device.close()
            live?.stop(keepTail: reason == .user)
        }
    }
    private func invalidate(_ reason: PauseCause) {
        plan = nil
        needsReset = true
        pause(reason)
        notice = reason.message
    }
    func finish() {
        let previous = state.phase
        if previous == .probing || previous == .loading { cancelSetup() }
        state.finish()
        if previous == .live {
            device.close()
            live?.stop(keepTail: true)
        } else if state.phase == .review { release() }
    }
    private func discardDecoder() {
        if state.phase == .paused, let decoder { retainedBank = decoder.bank }
        releaseAfterPause = false
        // The decoder queue has drained. Move final release off the UI thread.
        guard let retired = decoder.map({ InferenceHandoff($0) }) else { return }
        decoder = nil
        DispatchQueue.global(qos: .utility).async { _ = retired.take() }
    }
    private func release() {
        discardDecoder()
        retainedBank = nil
        plan = nil
        meters = []
        ports = []
        proof = nil
        route = nil
        request = .init()
    }
    func clear() {
        guard state.phase == .review else { return }
        state.clear()
        notice = nil
        offset = 0
        elapsed = 0
        revision = 0
        captions = CaptionBook()
        choice = .single(lane: 0,lock: nil)
        needsReset = false
    }
    func handle(_ event: DeviceSignal) {
        switch event {
        case .route:
            state.permission = device.permission
            if state.permission != .granted && (state.phase == .live || state.phase == .probing || state.phase == .loading) {
                invalidate(.permission)
            } else if state.phase == .live,let plan, !device.stillMatches(plan.route) { invalidate(.route) }
            else if state.phase == .probing,let route, !device.stillMatches(route) { invalidate(.route) }
            else if state.phase == .probing { ports = device.choices }
        case .interruption(let began):
            state.interruption = began
            if began { pause(.system) }
        case .reset, .audioLost:
            if state.phase == .live || state.phase == .probing || state.phase == .loading || state.phase == .paused {
                invalidate(.route)
            }
        case let .thermal(economy,critical):
            light = economy || critical
            state.thermalCritical = critical
            live?.setLight(light)
            if critical { pause(.temperature) }
        case .memory:
            if state.phase == .live || state.phase == .pausing {
                releaseAfterPause = true
                pause(.overload)
            } else if state.phase == .paused { discardDecoder() }
            else if state.phase == .loading { cancelSetup(); notice = LocalFailure.engine.localizedDescription }
        }
    }
}
