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
    @ObservationIgnored private let prepare: @Sendable (MeetingPair) async throws -> InferenceStack
    @ObservationIgnored private var preview: CaptureFeed?
    @ObservationIgnored private var poll: Task<Void,Never>?
    @ObservationIgnored private var opening: Task<Void,Never>?
    // Cancellation stops capture immediately. A native model initializer may
    // still be running, so join it before starting another large allocation.
    @ObservationIgnored private var previousLoad: Task<Void,Never>?
    @ObservationIgnored private var live: LiveWorker?
    @ObservationIgnored private var decoder: ConversationDecoder?
    @ObservationIgnored private var retainedBank: SpeakerBank?
    @ObservationIgnored private var offset = 0
    @ObservationIgnored private var emptyPolls = 0
    @ObservationIgnored private var releaseAfterPause = false
    @ObservationIgnored private var needsReset = false

    let library: MeetingLibrary?
    private(set) var pair: MeetingPair = .chineseEnglish
    private(set) var retention = Retention()
    private(set) var archiveBusy = false
    private(set) var lostAudio = false
    private(set) var lostText = false
    private(set) var lastSaved: MeetingEntry?
    private(set) var saveMessage: String?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var draft: MeetingDraft?

    // When disk retention is off, keep finals in memory only. The live
    // scrolling window can then retire rows without losing a later explicit save.
    @ObservationIgnored private var unsaved = [Caption]()
    @ObservationIgnored private var unsavedBytes = 0
    var isRecording: Bool { state.phase == .live && retention.audio && !lostAudio }
    var retentionStatus: String {
        if isRecording { return "录音中" }
        if lostAudio { return "录音已停止" }
        if retention.audio { return state.phase == .review ? "原音待保存" : "录音已暂停" }
        return retention.text && !lostText ? "仅存字幕" : "未录音"
    }
    func selectPair(_ next:MeetingPair) {
        guard state.phase == .preparation, !state.hasMeeting else { return }
        pair = next
        choice = .single(lane:0,lock:pair.defaultLock)
    }
    // Rebinding is allowed only across a drained pause, on the same verified
    // physical channel. It cannot create a split route or bypass a stale proof.
    var canChangeLock: Bool { canResume && plan?.bindings.count == 1 }
    func changeLock(_ language: Language?) {
        guard canChangeLock,let prior = plan,let binding = prior.bindings.first,
              language.map(pair.languages.contains) ?? pair.automatic else { return }
        plan = prior.relocking(to:language)
        choice = .single(lane:binding.index,lock:language)
    }
    func setRetention(_ next: Retention) {
        guard state.phase == .preparation, !state.hasMeeting, library != nil else { return }
        if retention != next && (next.audio && !retention.audio || next.text && !retention.text) {
            state.consent = false
        }
        retention = next
        saveMessage = nil
    }
    func acknowledgeSaved() { lastSaved = nil }

    convenience init(device: AudioDevice,library:MeetingLibrary? = nil,
                     prepare: @escaping @Sendable () async throws -> InferenceStack) {
        self.init(pairDevice:device,library:library) { _ in try await prepare() }
    }
    init(pairDevice device:AudioDevice, library:MeetingLibrary?,
         prepare:@escaping @Sendable (MeetingPair) async throws -> InferenceStack) {
        self.library = library
        self.device = device
        self.prepare = prepare
        state.permission = device.permission
        device.signal = { [weak self] signal in self?.handle(signal) }
    }
    private func newDraft(plan:Retention,channels:Int) throws -> MeetingDraft {
        guard let library else { throw ArchiveError.unavailable }
        do {
            return try MeetingDraft(store:library,plan:plan,channels:channels,pair:pair,created:startedAt) {
                [weak self] id,problem in
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.draft?.id == id else { return }
                    switch problem {
                    case .audio:
                        self.lostAudio = true
                        self.notice = "录音已停止。请检查可用空间或文件保护状态。字幕仍可使用，已写入的原音可在结束后保存。"
                    case .text:
                        self.lostText = true
                        self.notice = "字幕写入中断。请检查本机空间或文件保护状态，历史可能不完整。"
                    }
                }
            }
        } catch let error as ArchiveError { throw error }
        catch { throw ArchiveError.unavailable }
    }
    var canTryDual: Bool { device.canTryDual }
    var validPlan: CapturePlan? {
        guard let route, let proof else { return nil }
        return try? CapturePlan(choice,proof:proof,current:route,pair:pair)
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
            choice = .single(lane:first.id,lock:pair.defaultLock)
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
        if let opening {
            opening.cancel()
            previousLoad = opening
            self.opening = nil
        }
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
        let selected = pair
        let prepare = self.prepare
        let cached = decoder
        let continuity = retainedBank ?? SpeakerBank()
        let prior = previousLoad
        previousLoad = nil
        opening = Task { [weak self] in
            do {
                // Preserve the chain for rapid cancel, retry, cancel sequences.
                // Awaiting a task does not block the UI thread.
                if let prior { await prior.value }
                try Task.checkCancellation()
                let next: ConversationDecoder
                if let cached { next = cached }
                else { next = ConversationDecoder(try await prepare(selected),bank:continuity) }
                try Task.checkCancellation()
                guard let self, self.state.generation == token, self.state.phase == .loading else { return }
                self.state.permission = self.device.permission
                guard self.state.permission == .granted else { throw LocalFailure.permission }
                let feed = try self.device.open(self.request)
                try candidate.verify(feed.route)
                let first = !self.state.hasMeeting
                if first {
                    self.startedAt = Date()
                    self.lastSaved = nil
                    if self.retention.enabled {
                        self.draft = try self.newDraft(plan:self.retention,channels:candidate.bindings.count)
                    }
                }
                let worker = try LiveWorker(input:feed,plan:candidate,offset:self.offset,decoder:next,
                                            recording:self.draft?.plan.audio == true ? self.draft : nil) { [weak self] event in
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
                if !self.state.hasMeeting,let abandoned = self.draft {
                    self.draft = nil
                    Task { try? await abandoned.discard() }
                }
                self.state.cancelSetup()
                self.opening = nil
                self.plan = nil
                let failure = error as? LocalFailure ?? .engine
                switch failure {
                case .missing, .damaged, .incompatible, .catalog, .model: self.state.installed = false
                default: break
                }
                self.notice = (error as? ArchiveError)?.localizedDescription ?? failure.localizedDescription
            }
        }
    }
    private func receive(_ event: CaptureEvent,token: Int) {
        guard token == state.generation, state.acceptsEvents else { return }
        switch event {
        case .captions(.warning(let failure)): notice = failure.localizedDescription
        case .captions(let update):
            apply(update)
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
            let pending = Set(captions.rows.filter { !$0.final && !$0.interrupted || $0.waiting }.map(\.id))
            captions.closeDrafts()
            for row in captions.rows where pending.contains(row.id) { archive(row) }
            #if DEBUG && targetEnvironment(simulator)
            if state.phase == .finishing, device is TestDevice, retention.text, !retention.audio,
               ProcessInfo.processInfo.arguments.contains("-SyntheticLongMeeting") {
                injectSyntheticFinals(605)
            }
            #endif
            draft?.checkpoint()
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
        let prior = previousLoad
        previousLoad = Task.detached(priority:.utility) {
            if let prior { await prior.value }
            _ = retired.take()
        }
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
    // Every final is forwarded before it can leave the 600-row live window.
    // Incomplete drafts become eligible only when draining an input.
    private func apply(_ update:CaptionUpdate) {
        guard captions.apply(update) else { return }
        revision &+= 1
        switch update {
        case .translation(let id,_,let final,_) where final:
            if let row = captions.rows.first(where: { $0.id == id }) { archive(row) }
        case .original(let row) where row.final && !row.waiting: archive(row)
        default: break
        }
    }
    private func archive(_ row: Caption) {
        guard row.settled && !row.waiting else { return }
        if retention.text { draft?.appendCaption(row); return }
        let bytes = 480 + row.original.utf8.count + (row.translated?.utf8.count ?? 0)
        guard !lostText,unsaved.count < 100000,unsavedBytes+bytes <= 30*1024*1024 else {
            if !lostText { notice = "本场文字超出暂存容量。之后的字幕只能实时查看，建议结束后分场继续。" }
            lostText = true
            return
        }
        var saved = row
        saved.stable = ""
        unsaved.append(saved)
        unsavedBytes += bytes
    }
    #if DEBUG && (SWIFT_PACKAGE || targetEnvironment(simulator))
    // A compressed sequence of final events through the production reducer.
    // No audio is attached to synthetic lines. Excluded from device builds.
    func injectSyntheticFinals(_ count:Int) {
        guard device is TestDevice,!retention.audio else { return }
        for index in 1...max(1,count) {
            let line = Caption(id:UUID(),lane:0,start:index*16000,end:index*16000+8000,
                source:pair.first,speaker:1,original:"合成记录 \(index)",final:true,flags:[],destination:pair.second)
            apply(.original(line))
            apply(.translation(line.id,end:line.end,final:true,result:Translation(text:"Synthetic line \(index)")))
        }
    }
    #endif
    func save(title:String,keep:Retention) async -> Bool {
        guard state.phase == .review,!archiveBusy,keep.enabled else { return false }
        archiveBusy = true
        saveMessage = nil
        defer { archiveBusy = false }
        do {
            guard !keep.audio || retention.audio else { throw ArchiveError.empty }
            if draft == nil {
                guard keep.text && !unsaved.isEmpty else { throw ArchiveError.empty }
                draft = try newDraft(plan:Retention(text:true),channels:1)
            }
            guard let draft else { throw ArchiveError.unavailable }
            let latest = !retention.text && keep.text ? unsaved : []
            let saved = try await draft.save(title:title,frames:offset,keep:keep,lateText:latest)
            self.draft = nil
            resetReview()
            self.lastSaved = saved
            return true
        } catch {
            saveMessage = ArchiveError.describe(error)
            return false
        }
    }
    func clear() {
        guard state.phase == .review,!archiveBusy else { return }
        guard let draft else { resetReview(); return }
        archiveBusy = true
        Task { [self] in
            defer { archiveBusy = false }
            do {
                try await draft.discard()
                self.draft = nil
                resetReview()
            } catch { notice = ArchiveError.remove.localizedDescription }
        }
    }
    private func resetReview() {
        state.clear()
        notice = nil
        saveMessage = nil
        retention = Retention()
        lostAudio = false
        lostText = false
        lastSaved = nil
        offset = 0
        elapsed = 0
        revision = 0
        captions = CaptionBook()
        unsaved = []
        unsavedBytes = 0
        choice = .single(lane:0,lock:pair.defaultLock)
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
