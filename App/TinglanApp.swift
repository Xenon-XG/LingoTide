import SwiftUI
import UIKit

@main
@MainActor
struct TinglanApp: App {
    @State private var pack: PackController
    @State private var room: MeetingCoordinator
    private let testing: Bool

    init() {
        let store: LocalStore?
        if let url = Bundle.main.url(forResource: "Models",withExtension: "json"),
           let catalog = try? ModelCatalog.load(url),
           let support = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask).first {
            store = LocalStore(root: support.appendingPathComponent("TinglanModels",isDirectory: true),catalog: catalog)
        } else { store = nil }
        let assets = PackController(store: store)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-TinglanUITest") {
            let fixture = TestDevice()
            // Synthetic tests never share the production meeting library.
            let args = ProcessInfo.processInfo.arguments
            let nonce = args.firstIndex(of:"-HistoryNonce").flatMap { $0+1 < args.count ? UUID(uuidString:args[$0+1]) : nil }
            let testRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SyntheticMeetings",isDirectory:true)
                .appendingPathComponent((nonce ?? UUID()).uuidString,isDirectory:true)
                .appendingPathComponent("TinglanHistory",isDirectory:true)
            let history = MeetingLibrary(root:testRoot)
            #if targetEnvironment(simulator)
            if nonce != nil, args.contains("-CorruptTestRecording"),let entry = try? history.list().first,entry.retained.audio {
                let url = history.directory(entry.id).appendingPathComponent("voice.wav")
                try? Data("Intentional invalid synthetic test file".utf8).write(to:url,options:.atomic)
            }
            #endif
            let simulated = MeetingCoordinator(pairDevice:fixture,library:history) { pair in TestModels.stack(pair:pair) }
            _pack = State(initialValue: assets)
            _room = State(initialValue: simulated)
            testing = true
            return
        }
        #endif
        let device: AudioDevice
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-TinglanModelUITest") {
            let replay = TestDevice()
            let root = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let flags = ProcessInfo.processInfo.arguments
            let sample = flags.contains("-JapaneseRoom") ? "japanese.wav" : flags.contains("-TagalogRoom") ? "tagalog.wav" : "room.wav"
            replay.sampleFile = root.appendingPathComponent("TinglanEvidence/"+sample)
            device = replay
        } else { device = PhoneAudio() }
        #else
        device = PhoneAudio()
        #endif
        let meeting = MeetingCoordinator(pairDevice:device,library:.device) { pair in
            guard let base = store else { throw LocalFailure.catalog }
            let work = Task.detached(priority: .userInitiated) {
                let store = LocalStore(root:base.root,catalog:try base.catalog.selected(pair))
                try store.requireReady()
                try Task.checkCancellation()
                let models = try InferenceStack(directory:store.folder,pair:pair)
                try Task.checkCancellation()
                return InferenceHandoff(models)
            }
            let delivery = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: { work.cancel() }
            guard let models = delivery.take() else { throw LocalFailure.engine }
            return models
        }
        (device as? PhoneAudio)?.refreshPower()
        _pack = State(initialValue: assets)
        _room = State(initialValue: meeting)
        testing = false
    }
    var body: some Scene {
        WindowGroup {
            MeetingRoot(room: room,pack: pack,testing: testing)
                .tint(Palette.accent)
                .environment(\.locale,Locale(identifier: "zh-Hans"))
        }
    }
}

enum Panel: String,Identifiable {
    case pack, about, reading, languages, retention, save, history
    var id: String { rawValue }
}

struct MeetingRoot: View {
    @Environment(\.scenePhase) private var scene
    let room: MeetingCoordinator
    let pack: PackController
    let testing: Bool
    @State private var panel: Panel?
    @State private var reading = ReadingOptions()
    private var actualReplay: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("-TinglanModelUITest")
        #else
        return false
        #endif
    }
    private var usable: Bool {
        #if DEBUG
        if testing { return !ProcessInfo.processInfo.arguments.contains("-MissingModels") }
        #endif
        return pack.ready
    }
    var body: some View {
        ZStack {
            Palette.canvas.ignoresSafeArea()
            switch room.state.phase {
            case .preparation:
                Home(room: room,pack: pack,usable: usable,panel: $panel)
            case .probing:
                ProbeScreen(room: room)
            case .loading:
                VStack(spacing: 20) {
                    BrandMark().frame(width: 70,height: 70)
                    ProgressView()
                    Text("正在准备本地引擎").font(.title3.bold())
                    Text("校验语音与翻译模型。出现收音状态后再开始讲话。")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("取消准备") { room.cancelSetup() }.frame(minHeight: 46)
                        .accessibilityIdentifier("loading.cancel")
                }.padding(30)
            case .live, .pausing, .paused, .finishing, .review:
                MeetingScreen(room: room,reading: reading,panel: $panel)
            }
            if scene != .active {
                PrivacyCover()
            }
        }
        .safeAreaInset(edge: .top,spacing:0) {
            if (testing || actualReplay) && scene == .active {
                Text(actualReplay ? "实模型测试 · 合成输入" : "界面测试 · 合成输入").font(.caption.bold())
                    .frame(maxWidth:.infinity).padding(.vertical,4)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .background {
                        Palette.canvas.overlay(Palette.warm.opacity(0.12)).ignoresSafeArea(edges: .top)
                    }
                    .accessibilityIdentifier(actualReplay ? "test.realModels" : "test.synthetic")
            }
        }
        .sheet(item: $panel) { item in
            ZStack {
                switch item {
                case .pack: PackScreen(pack: pack)
                case .about: AboutScreen()
                case .reading:
                    ReadingScreen(options:$reading)
                        .safeAreaInset(edge:.top) { if room.isRecording { RecordingIndicator(room:room).padding(.top,8) } }
                case .languages: LanguagesPanel(room:room,pack:pack)
                case .retention: RetentionPanel(room:room)
                case .save: SavePanel(room:room)
                case .history:
                    if let store = room.library { HistoryPanel(library:store) }
                    else { Notice(message:ArchiveError.unavailable.localizedDescription) }
                }
                if scene != .active { PrivacyCover() }
            }
        }
        .onAppear {
            if !testing && !pack.checked { pack.execute(.check) }
            room.setInstalled(usable)
        }
        .onChange(of: usable) { _,value in room.setInstalled(value) }
        .onChange(of: room.state.phase,initial: true) { _,phase in
            UIApplication.shared.isIdleTimerDisabled = scene == .active && (phase == .live || phase == .probing)
            if phase == .preparation && !room.state.installed && !testing && pack.ready { pack.execute(.check) }
        }
        .onChange(of: scene,initial: true) { _,phase in
            room.foreground(phase == .active)
            UIApplication.shared.isIdleTimerDisabled = phase == .active &&
                (room.state.phase == .live || room.state.phase == .probing)
        }
    }
}

struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Palette.canvas.ignoresSafeArea()
            VStack(spacing: 12) {
                BrandMark().frame(width: 58,height: 58)
                Text("听澜").font(.headline)
                Label("内容已隐藏",systemImage: "lock.fill").font(.footnote).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }
}
