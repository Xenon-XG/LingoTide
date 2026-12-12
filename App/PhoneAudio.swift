import AVFoundation
import AudioToolbox
import UIKit

// Construct this outside MainActor. A render callback cannot perform a
// main-actor hop and must not allocate Swift arrays or retain a PCM buffer.
private func microphoneTap(_ ring: CaptureRing) -> AVAudioNodeTapBlock {
    { buffer, _ in
        guard let planes = buffer.floatChannelData else { return }
        ring.push(planes,channels: Int(buffer.format.channelCount),
                  frames: Int(buffer.frameLength),stride: buffer.stride)
    }
}

@MainActor
final class PhoneAudio: AudioDevice {
    private let session = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var captured: ActiveRoute?
    private var tokens: [NSObjectProtocol] = []
    private var sessionActive = false
    var signal: ((DeviceSignal) -> Void)?
    var permission: Permission {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        default: return .unknown
        }
    }
    var canTryDual: Bool {
        if #available(iOS 26.2, *) { return true }
        return false
    }
    var choices: [InputPort] {
        let available = session.availableInputs ?? []
        return available.map { Self.port($0) }
    }
    func requestPermission() async -> Permission {
        if permission == .unknown { _ = await AVAudioApplication.requestRecordPermission() }
        return permission
    }
    private static func port(_ p: AVAudioSessionPortDescription) -> InputPort {
        let kind: PortKind
        switch p.portType {
        case .builtInMic: kind = .builtIn
        case .usbAudio: kind = .usb
        case .lineIn: kind = .line
        case .headsetMic: kind = .wiredHeadset
        case .bluetoothHFP: kind = .hfp
        case .bluetoothLE: kind = .bluetoothLE
        default: kind = .other
        }
        return InputPort(id: p.uid,name: p.portName,kind: kind,
                         channels: (p.channels ?? []).map { "\($0.channelNumber) · \($0.channelName)" },
                         dataSource: p.selectedDataSource?.dataSourceName ?? "")
    }
    private func usesDual() -> Bool {
        if #available(iOS 26.2, *) { return session.category == .multiRoute && session.mode == .dualRoute }
        return false
    }
    private func route(format: AVAudioFormat,mapped: Bool) -> ActiveRoute {
        ActiveRoute(ports: session.currentRoute.inputs.map { Self.port($0) },
                    sampleRate: format.sampleRate,hardwareChannels: session.inputNumberOfChannels,
                    clientChannels: Int(format.channelCount),dualMode: usesDual(),channelMapAccepted: mapped)
    }
    private func applyIdentityMap(_ input: AVAudioInputNode, count: Int) -> Bool {
        guard count > 1, count <= 32, let unit = input.audioUnit else { return false }
        // Input scope element 1: each client channel takes its hardware index.
        // Keep the full hardware ordering until each language selects a lane.
        let map = (0..<count).map { Int32($0) }
        let size = UInt32(count*MemoryLayout<Int32>.stride)
        let written = map.withUnsafeBytes { raw in
            AudioUnitSetProperty(unit,kAudioOutputUnitProperty_ChannelMap,kAudioUnitScope_Input,1,raw.baseAddress,size)
        }
        guard written == noErr else { return false }
        return mapMatches(input,count:count)
    }
    private func mapMatches(_ input: AVAudioInputNode, count: Int) -> Bool {
        guard (2...32).contains(count), let unit = input.audioUnit else { return false }
        let map = (0..<count).map { Int32($0) }
        let size = UInt32(count*MemoryLayout<Int32>.stride)
        var returned = [Int32](repeating: -1,count: count)
        var actual = size
        let read = returned.withUnsafeMutableBytes { raw in
            AudioUnitGetProperty(unit,kAudioOutputUnitProperty_ChannelMap,kAudioUnitScope_Input,1,raw.baseAddress!,&actual)
        }
        return read == noErr && actual == size && returned == map
    }
    func open(_ request: InputRequest) throws -> CaptureFeed {
        close()
        guard permission == .granted else { throw LocalFailure.permission }
        do {
            if request.dual {
                guard #available(iOS 26.2, *) else { throw LocalFailure.splitInvalid }
                try session.setCategory(.multiRoute,mode: .dualRoute,options: [.allowBluetoothHFP])
            } else {
                try session.setCategory(.playAndRecord,mode: .default,options: [.allowBluetoothHFP])
            }
            // Preferences, never assumptions. HFP and external hardware may
            // negotiate other packet sizes and sample rates.
            try? session.setPreferredIOBufferDuration(0.020)
            try session.setActive(true)
            sessionActive = true
            if !request.dual {
                if let uid = request.preferredPort {
                    guard let port = session.availableInputs?.first(where: { $0.uid == uid }) else { throw LocalFailure.routeChanged }
                    try session.setPreferredInput(port)
                    guard session.currentRoute.inputs.contains(where: { $0.uid == uid }) else { throw LocalFailure.routeChanged }
                } else {
                    try session.setPreferredInput(nil)
                }
            }
            let activePorts = session.currentRoute.inputs.map { Self.port($0) }
            let maxChannels = session.maximumInputNumberOfChannels
            if maxChannels > 1 && (request.dual || activePorts.contains(where: { $0.kind.canExposeChannels })) {
                try? session.setPreferredInputNumberOfChannels(min(32,maxChannels))
            } else if maxChannels >= 1 {
                try? session.setPreferredInputNumberOfChannels(1)
            }
            guard session.isInputAvailable else { throw LocalFailure.audio }
            let engine = AVAudioEngine()
            let node = engine.inputNode
            let hardware = node.inputFormat(forBus: 0)
            let format = node.outputFormat(forBus: 0)
            let n = Int(format.channelCount)
            guard hardware.sampleRate > 0, hardware.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
                  (1...32).contains(n), abs(hardware.sampleRate-format.sampleRate)<0.5,
                  (8_000...192_000).contains(format.sampleRate) else { throw LocalFailure.audio }
            let mapped = n > 1 && Int(hardware.channelCount) == n && applyIdentityMap(node,count: n)
            let live = route(format: format,mapped: mapped)
            guard !live.lanes.isEmpty else { throw LocalFailure.audio }
            if request.dual && (!live.dualMode || !live.isParallel || live.ports.count != 2) {
                throw LocalFailure.splitInvalid
            }
            let queue = try CaptureRing(channels: n,capacity: Int(format.sampleRate*1.5))
            guard TLInstallInputTap(node,format,microphoneTap(queue)) else { throw LocalFailure.audio }
            self.engine = engine
            guard TLStartInputEngine(engine) else { throw LocalFailure.audio }
            captured = live
            guard stillMatches(live) else { throw LocalFailure.routeChanged }
            return CaptureFeed(route: live,ring: queue)
        } catch {
            close()
            if let known = error as? LocalFailure { throw known }
            throw request.dual ? LocalFailure.splitInvalid : LocalFailure.audio
        }
    }
    func stillMatches(_ original: ActiveRoute) -> Bool {
        guard let engine, engine.isRunning, captured == original, permission == .granted else { return false }
        let format = engine.inputNode.outputFormat(forBus: 0)
        if original.channelMapAccepted && !mapMatches(engine.inputNode,count:original.clientChannels) { return false }
        return route(format: format,mapped: original.channelMapAccepted) == original &&
            abs(session.sampleRate-original.sampleRate) < 0.5
    }
    func close() {
        captured = nil
        if let engine { TLStopInputEngine(engine) }
        engine = nil
        if sessionActive {
            try? session.setActive(false,options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
    }
    init() {
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, action: @escaping @MainActor @Sendable (PhoneAudio,Notification) -> Void) {
            tokens.append(center.addObserver(forName: name,object: nil,queue: .main) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    action(self,event)
                }
            })
        }
        observe(AVAudioSession.routeChangeNotification) { driver,_ in driver.signal?(.route) }
        observe(.AVAudioEngineConfigurationChange) { driver,note in
            guard let changed = note.object as? AVAudioEngine, changed === driver.engine else { return }
            driver.signal?(.route)
        }
        observe(AVAudioSession.interruptionNotification) { driver,note in
            guard let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            driver.signal?(.interruption(type == .began))
        }
        observe(AVAudioSession.mediaServicesWereResetNotification) { driver,_ in driver.signal?(.reset) }
        observe(AVAudioSession.mediaServicesWereLostNotification) { driver,_ in driver.signal?(.audioLost) }
        observe(ProcessInfo.thermalStateDidChangeNotification) { driver,_ in driver.refreshPower() }
        observe(.NSProcessInfoPowerStateDidChange) { driver,_ in driver.refreshPower() }
        observe(UIApplication.didReceiveMemoryWarningNotification) { driver,_ in driver.signal?(.memory) }
    }
    func refreshPower() {
        let info = ProcessInfo.processInfo
        signal?(.thermal(info.isLowPowerModeEnabled || info.thermalState == .serious, info.thermalState == .critical))
    }
    deinit { for t in tokens { NotificationCenter.default.removeObserver(t) } }
}
