import SwiftUI
import AVFoundation
import Combine
import Observation

@MainActor @Observable
private final class ReviewPlayer {
    private(set) var playing = false
    private(set) var seconds:TimeInterval = 0
    private(set) var warning:String?
    @ObservationIgnored private var player:AVAudioPlayer?
    @ObservationIgnored private var source:URL?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var duration:Double = 0
    private var session:AVAudioSession { .sharedInstance() }

    func set(_ item:ArchivedMeeting) {
        stop()
        source = item.sound
        duration = Double(item.soundFrames)/16_000
        warning = nil
        seconds = 0
    }
    func seek(_ position:TimeInterval) {
        guard position.isFinite else { return }
        seconds = max(0,min(duration,position))
        player?.currentTime = seconds
    }
    func play(from frame:Int? = nil) {
        guard let file = source,duration > 0,FileManager.default.isReadableFile(atPath:file.path) else {
            pause()
            warning = "原音无法读取，请解锁后重新打开本场。"
            return
        }
        if let frame { seek(Double(frame)/16_000) }
        else if seconds >= duration { seek(0) }
        do {
            if !active {
                try session.setCategory(.playback,mode:.spokenAudio)
                try session.setActive(true)
                active = true
            }
            if player == nil {
                let audio = try AVAudioPlayer(contentsOf:file,fileTypeHint:AVFileType.wav.rawValue)
                guard abs(audio.duration-duration) < 0.05, audio.prepareToPlay() else { throw ArchiveError.corrupt }
                player = audio
            }
            guard let audio = player else { throw ArchiveError.corrupt }
            audio.currentTime = seconds
            guard audio.play() else { throw ArchiveError.unavailable }
            playing = true
            warning = nil
        } catch {
            release()
            warning = "无法播放。请检查音频输出或原音文件后重试。"
        }
    }
    func refresh() {
        guard playing,let audio = player else { return }
        if audio.isPlaying {
            seconds = max(0,min(audio.currentTime,duration))
        } else {
            // Do not auto-resume after an interruption, even if the system
            // suggests it. A meeting must never resume onto a new output.
            if seconds >= duration-0.4 { seconds = duration }
            else { warning = "播放已中断，请检查输出设备。" }
            release()
        }
    }
    private func release() {
        player?.stop()
        player = nil
        playing = false
        if active {
            active = false
            try? session.setActive(false,options:.notifyOthersOnDeactivation)
        }
    }
    func pause(reason:String? = nil) {
        guard playing || active else { return }
        if let audio = player {
            audio.pause()
            if audio.currentTime > 0 { seconds = audio.currentTime }
        }
        release()
        if let reason { warning = reason }
    }
    func stop() {
        release()
        source = nil
    }
}

struct HistoryPanel: View {
    let library:MeetingLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var entries:[MeetingEntry] = []
    @State private var loading = true
    @State private var version = 0
    @State private var error:String?
    @State private var path = [UUID]()
    var body: some View {
        NavigationStack(path:$path) {
            Group {
                if loading { ProgressView("正在读取本机历史…") }
                else if let error {
                    ContentUnavailableView {
                        Label("暂时无法读取",systemImage:"lock")
                    } description: { Text(error) } actions: { Button("重试") { version += 1 } }
                } else if entries.isEmpty {
                    ContentUnavailableView("还没有保存的会议",systemImage:"clock",
                        description:Text("会前选择要保留的内容，或在会议结束后保存字幕。原音需要事先开启录制。"))
                        .accessibilityIdentifier("history.empty")
                } else {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:12) {
                            Label("本机历史 · 应用不上传或云同步",systemImage:"lock.shield")
                                .font(.footnote).foregroundStyle(.secondary).padding(.bottom,4)
                            ForEach(entries) { entry in
                                Button { path.append(entry.id) } label: {
                                    HistoryRow(entry:entry)
                                }.buttonStyle(.plain).accessibilityIdentifier("history.entry")
                            }
                        }.padding(18)
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
                .background(Palette.canvas).navigationTitle("会议历史")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("history.done")
                } }
                .navigationDestination(for:UUID.self) { id in
                    HistoryDetail(library:library,id:id) {
                        entries.removeAll { $0.id == id }
                        path.removeAll()
                        version += 1
                    }
                }
                .task(id:version) { await refresh() }
        }
    }
    private func refresh() async {
        loading = true
        error = nil
        let store = library
        let job = Task.detached(priority:.userInitiated) { try store.list() }
        do {
            let items = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel() }
            try Task.checkCancellation()
            entries = items
        } catch is CancellationError { return }
        catch { self.error = "请解锁设备并重试。" }
        loading = false
    }
}

private struct HistoryRow: View {
    let entry:MeetingEntry
    var body: some View {
        Surface {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:5) {
                    Text(entry.displayTitle).font(.headline).multilineTextAlignment(.leading).lineLimit(3)
                    Text(entry.dateLabel).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength:5)
                Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            if entry.damaged {
                StatePill(text:"信息损坏 · 仍可删除",color:Palette.warm)
            } else if entry.unfinished {
                StatePill(text:"上次未结束 · 查看可恢复内容",color:Palette.warm)
            } else {
                HStack(alignment:.firstTextBaseline,spacing:12) {
                    StatePill(text:entry.pair.shortTitle+" · "+entry.duration)
                    if entry.retained.text { Label("\(entry.count) 条",systemImage:"captions.bubble") }
                    if entry.retained.audio { Label("原音",systemImage:"waveform") }
                }.font(.caption.weight(.medium))
                if entry.partialAudio || entry.partialText {
                    Text("部分内容未写入").font(.footnote).foregroundStyle(Palette.warm)
                }
            }
        }.accessibilityElement(children:.combine)
    }
}

private struct HistoryDetail: View {
    let library:MeetingLibrary
    let id:UUID
    let deleted:() -> Void
    @Environment(\.scenePhase) private var scene
    @State private var player = ReviewPlayer()
    @State private var meeting:ArchivedMeeting?
    @State private var failure:String?
    @State private var deleteError:String?
    @State private var confirming = false
    @State private var deleting = false
    @State private var reload = 0
    @State private var reading = ReadingOptions()
    @State private var onlyReview = false
    @State private var query = ""
    @State private var showSearch = false
    @State private var filtered = [Caption]()
    @State private var activeLine:UUID?
    @State private var follow = false

    var body: some View {
        Group {
            if let meeting { content(meeting) }
            else if let failure {
                ContentUnavailableView {
                    Label("无法打开这场会议",systemImage:"exclamationmark.triangle")
                } description: { Text(failure) } actions: {
                    Button("重新读取") { reload += 1 }
                }
            } else { ProgressView("正在校验本机内容…") }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Palette.canvas)
        .navigationTitle(meeting?.entry.displayTitle ?? "查看会议").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) {
                Button {
                    player.pause()
                    confirming = true
                } label: { Image(systemName:"trash").foregroundStyle(.red) }
                .accessibilityLabel("删除这场会议").accessibilityIdentifier("history.delete").disabled(deleting)
            }
        }
        .task(id:reload) { await load() }
        .onChange(of:scene) { _,next in if next != .active { player.pause(); follow = false } }
        .onDisappear { player.stop() }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { note in
            guard (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue == AVAudioSession.InterruptionType.began.rawValue else { return }
            player.pause(reason:"系统中断播放。确认输出后可手动继续。")
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)) { note in
            guard let value = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue,
                  let reason = AVAudioSession.RouteChangeReason(rawValue:value),
                  reason == .oldDeviceUnavailable || reason == .newDeviceAvailable || reason == .noSuitableRouteForCategory else { return }
            player.pause(reason:"音频设备有变化。请确认输出后再播放。")
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.mediaServicesWereResetNotification)) { _ in
            player.pause(reason:"音频服务已重置，请重新播放。")
        }
        .alert("删除这场会议？",isPresented:$confirming) {
            Button("永久删除",role:.destructive) { Task { await remove() } }
                .accessibilityIdentifier("history.confirmDelete")
            Button("取消",role:.cancel) {}
        } message: { Text("本机字幕、关联原音和会议信息将一起删除，无法撤销。") }
        .alert("删除未完成",isPresented:Binding(get:{ deleteError != nil },set:{ if !$0 { deleteError = nil } })) {
            Button("知道了") { deleteError = nil }
        } message: { Text(deleteError ?? "") }
        .interactiveDismissDisabled(deleting)
    }

    private func load() async {
        failure = nil
        let store = library, key = id
        let job = Task.detached(priority:.userInitiated) { try store.open(key) }
        do {
            let result = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel() }
            try Task.checkCancellation()
            meeting = result
            player.set(result)
            filtered = result.captions
        } catch is CancellationError { return }
        catch { failure = ArchiveError.corrupt.localizedDescription }
    }
    private func remove() async {
        deleting = true
        player.stop()
        let store = library, key = id
        do {
            try await Task.detached(priority:.userInitiated) { try store.delete(key) }.value
            deleted()
        } catch {
            deleteError = ArchiveError.remove.localizedDescription
            if let meeting { player.set(meeting) }
            deleting = false
        }
    }
    private func filter(_ item:ArchivedMeeting) {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        filtered = item.captions.filter {
            (!onlyReview || !$0.flags.isEmpty) && (term.isEmpty ||
                $0.original.localizedCaseInsensitiveContains(term) ||
                ($0.translated ?? "").localizedCaseInsensitiveContains(term))
        }
        follow = false
    }
    private func selected(_ seconds:Double) -> UUID? {
        let frame = Int(seconds*16000)
        var start = 0,end = filtered.count
        while start < end {
            let mid = (start+end)/2
            if filtered[mid].start <= frame { start = mid+1 } else { end = mid }
        }
        guard start > 0 else { return nil }
        let row = filtered[start-1]
        return row.end > frame && !row.flags.contains(.gap) ? row.id : nil
    }
    private func content(_ item:ArchivedMeeting) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:12) {
                    overview(item)
                    if filtered.isEmpty && !item.captions.isEmpty {
                        Text("没有符合条件的字幕").frame(maxWidth:.infinity).foregroundStyle(.secondary)
                    }
                    ForEach(filtered) { row in
                        ArchiveLine(row:row,reading:reading,canSeek:item.canSeek(row),
                            hasRecording:item.sound != nil,active:activeLine == row.id) {
                            player.play(from:row.start)
                            follow = true
                        }.id(row.id)
                    }
                }.padding(16)
            }.scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture(minimumDistance:15).onChanged { _ in follow = false })
            .onChange(of:query) { _,_ in filter(item) }
            .onChange(of:onlyReview) { _,_ in filter(item) }
            .onChange(of:player.seconds) { _,value in
                let next = selected(value)
                if next != activeLine {
                    activeLine = next
                    if let next,follow { proxy.scrollTo(next,anchor:.center) }
                }
            }
            .safeAreaInset(edge:.bottom,spacing:0) {
                if item.sound != nil {
                    AudioControls(player:player,frames:item.soundFrames,follow:$follow)
                }
            }
        }
    }
    private func overview(_ item:ArchivedMeeting) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(item.entry.dateLabel+" · "+item.entry.pair.shortTitle+" · "+item.entry.duration)
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            ForEach(item.warnings,id:\.self) { warning in
                Notice(message:warning).accessibilityIdentifier("history.warning")
            }
            if !item.captions.isEmpty {
                HStack {
                    Text("\(item.captions.count) 条字幕").font(.headline)
                        .accessibilityIdentifier("history.count")
                    Spacer()
                    Button {
                        showSearch.toggle()
                        if !showSearch { query = ""; onlyReview = false }
                    } label: { Image(systemName:showSearch ? "xmark.circle" : "magnifyingglass").frame(width:44,height:44) }
                        .accessibilityLabel(showSearch ? "关闭搜索" : "搜索字幕").accessibilityIdentifier("history.search")
                    Menu {
                        Picker("字号",selection:$reading.size) {
                            ForEach(ReadingOptions.Size.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }
                        Picker("显示",selection:$reading.mode) {
                            ForEach(ReadingOptions.Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: { Image(systemName:"textformat.size").frame(width:44,height:44) }
                        .accessibilityLabel("历史阅读设置")
                }
                if showSearch {
                    TextField("查找原文或译文",text:$query).textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled().accessibilityIdentifier("history.query")
                    Toggle("只看待核",isOn:$onlyReview).font(.subheadline)
                }
                if item.sound != nil {
                    Text("点按字幕，从这句话开始回听。").font(.footnote).foregroundStyle(.secondary)
                }
            } else if !item.entry.retained.text {
                Label("仅保存了原音",systemImage:"waveform").foregroundStyle(.secondary)
            }
        }
    }
}

private struct ArchiveLine: View {
    let row:Caption
    let reading:ReadingOptions
    let canSeek:Bool
    let hasRecording:Bool
    let active:Bool
    let seek:() -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            if canSeek {
                Button(action:seek) {
                    TranscriptCard(row:row,options:reading,inHistory:true)
                }.buttonStyle(.plain).accessibilityIdentifier("history.jump")
                    .accessibilityHint("从 \(row.stamp) 播放原音")
            } else {
                TranscriptCard(row:row,options:reading,inHistory:true)
                    .accessibilityIdentifier("history.line")
                if hasRecording { Label("此处无可定位原音",systemImage:"waveform.slash").font(.caption).foregroundStyle(.secondary) }
            }
        }.overlay(RoundedRectangle(cornerRadius:20).stroke(active ? Palette.accent : Color.clear,lineWidth:2))
    }
}

private struct AudioControls: View {
    let player:ReviewPlayer
    let frames:Int
    @Binding var follow:Bool
    private let ticks = Timer.publish(every:0.15,on:.main,in:.common).autoconnect()
    private var duration:Double { Double(frames)/16_000 }
    var body: some View {
        BottomBar {
            if let warning = player.warning {
                Text(warning).font(.footnote).foregroundStyle(Palette.warm).accessibilityIdentifier("history.playbackWarning")
            }
            HStack(spacing:10) {
                Text(TimeLabel.format(Int(player.seconds))).accessibilityIdentifier("history.elapsed")
                // Dragging, accessibility adjustments and jump buttons all use
                // the same committed playback clock. A cancelled drag must not
                // leave the time label stuck on a private preview value.
                Slider(value:Binding(get:{ player.seconds },set:{ position in
                    follow = false
                    player.seek(position)
                }),in:0...max(duration,0.001))
                    .accessibilityLabel("播放进度").accessibilityIdentifier("history.progress")
                Text(TimeLabel.format(Int(duration))).accessibilityIdentifier("history.duration")
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing:28) {
                Button { player.seek(player.seconds-10) } label: {
                    Image(systemName:"gobackward.10").font(.title2).frame(width:48,height:48).contentShape(Rectangle())
                }.accessibilityLabel("后退十秒").accessibilityIdentifier("history.back10")
                Button {
                    if player.playing { player.pause() }
                    else { follow = true; player.play() }
                } label: {
                    Image(systemName:player.playing ? "pause.fill" : "play.fill")
                        .foregroundStyle(.white).font(.title2).frame(width:52,height:52)
                        .background(Palette.sea,in:Circle()).contentShape(Rectangle())
                }.accessibilityLabel(player.playing ? "暂停播放" : "播放原音")
                    .accessibilityIdentifier(player.playing ? "history.pause" : "history.play")
                Button { player.seek(player.seconds+10) } label: {
                    Image(systemName:"goforward.10").font(.title2).frame(width:48,height:48).contentShape(Rectangle())
                }.accessibilityLabel("前进十秒").accessibilityIdentifier("history.forward10")
            }.buttonStyle(.plain).foregroundStyle(Palette.accent)
        }.onReceive(ticks) { _ in if player.playing { player.refresh() } }
    }
}
