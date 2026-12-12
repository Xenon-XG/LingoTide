import Foundation

enum Permission: Equatable, Sendable { case unknown, granted, denied }
enum Phase: Equatable, Sendable {
    case preparation, probing, loading, live, pausing, paused, finishing, review
    var inMeeting: Bool { self == .live || self == .pausing || self == .paused || self == .finishing }
    var busy: Bool { self == .pausing || self == .finishing || self == .loading }
}
enum PauseCause: Equatable, Sendable {
    case user, route, system, background, permission, overload, temperature, failed
    var message: String {
        switch self {
        case .user: return "已暂停收音，可在确认后继续。"
        case .route: return LocalFailure.routeChanged.localizedDescription
        case .system: return LocalFailure.interrupted.localizedDescription
        case .background: return "离开前台，已暂停收音。"
        case .permission: return LocalFailure.permission.localizedDescription
        case .overload: return LocalFailure.overload.localizedDescription
        case .temperature: return LocalFailure.thermal.localizedDescription
        case .failed: return "音频或推理异常，请重新检查输入。"
        }
    }
}
struct MeetingState: Equatable, Sendable {
    private(set) var phase: Phase = .preparation
    private(set) var generation = 0
    private(set) var cause: PauseCause?
    private(set) var hasMeeting = false
    var permission: Permission = .unknown
    var installed = false
    var consent = false
    var inForeground = true
    var interruption = false
    var thermalCritical = false
    var canProbe: Bool { inForeground && permission == .granted && consent && !interruption && !thermalCritical }
    var canStart: Bool { canProbe && installed && phase == .probing }
    var acceptsEvents: Bool { phase == .live || phase == .pausing || phase == .finishing }
    mutating func probe() throws {
        guard phase == .preparation || phase == .paused else { throw LocalFailure.notPrepared }
        try check()
        phase = .probing
        generation += 1
    }
    mutating func start(hasValidPlan: Bool) throws -> Int {
        try check()
        guard canStart, hasValidPlan else { throw LocalFailure.notPrepared }
        phase = .loading
        generation += 1
        return generation
    }
    mutating func opened(_ token: Int) throws {
        try check()
        guard token == generation, phase == .loading, installed else { throw LocalFailure.notPrepared }
        phase = .live
        hasMeeting = true
        cause = nil
    }
    mutating func cancelSetup() {
        guard phase == .probing || phase == .loading else { return }
        generation += 1
        phase = hasMeeting ? .paused : .preparation
    }
    mutating func pause(_ reason: PauseCause) {
        if phase == .probing || phase == .loading { cancelSetup() }
        if phase == .live { phase = .pausing }
        if phase == .pausing || phase == .paused { cause = reason }
    }
    mutating func finish() {
        guard hasMeeting else { return }
        if phase == .loading || phase == .probing { cancelSetup() }
        if phase == .live || phase == .pausing { phase = .finishing }
        else if phase == .paused { phase = .review; generation += 1 }
    }
    mutating func drained(_ token: Int) {
        guard token == generation else { return }
        if phase == .pausing { phase = .paused; generation += 1 }
        else if phase == .finishing { phase = .review; generation += 1 }
    }
    mutating func clear() {
        guard phase == .review else { return }
        phase = .preparation
        hasMeeting = false
        consent = false
        cause = nil
        generation += 1
    }
    private func check() throws {
        guard permission == .granted else { throw LocalFailure.permission }
        guard !thermalCritical else { throw LocalFailure.thermal }
        guard !interruption else { throw LocalFailure.interrupted }
        guard consent && inForeground else { throw LocalFailure.notPrepared }
    }
}
