import SwiftUI

struct ReadingOptions: Equatable {
    enum Size: String, CaseIterable {
        case normal = "标准", large = "大字", huge = "特大"
        var points: CGFloat {
            switch self { case .normal: return 21; case .large: return 27; case .huge: return 35 }
        }
    }
    enum Mode: String, CaseIterable {
        case both = "双语", translation = "仅译文", original = "仅原文"
    }
    var size = Size.normal
    var mode = Mode.both
}

struct ReadingScreen: View {
    @Binding var options: ReadingOptions
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    Surface {
                        Text("字幕大小").font(.headline)
                        Picker("字幕大小",selection:$options.size) {
                            ForEach(ReadingOptions.Size.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).accessibilityIdentifier("reading.size")
                        Text("显示内容").font(.headline)
                        Picker("显示内容",selection:$options.mode) {
                            ForEach(ReadingOptions.Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).accessibilityIdentifier("reading.mode")
                    }
                    Text("字号预览 · \(options.size.rawValue) · \(options.mode.rawValue)")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("reading.preview")
                    Surface {
                        if options.mode != .translation {
                            Text("Let's review the plan.")
                                .font(.system(size: options.size.points*scale*(options.mode == .both ? 0.82 : 1)))
                        }
                        if options.mode != .original {
                            Text("我们来看看计划。").font(.system(size:options.size.points*scale,weight:.medium))
                        }
                    }
                    Text("可随时点按字幕查看双语原文与复核提示。").font(.footnote).foregroundStyle(.secondary)
                }.padding(20)
            }.background(Palette.canvas)
                .navigationTitle("阅读设置").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("reading.done")
                }}
        }
    }
}

struct MeetingScreen: View {
    let room: MeetingCoordinator
    let reading: ReadingOptions
    @Binding var panel: Panel?
    @State private var follow = true
    @State private var confirmEnd = false
    @State private var confirmClear = false
    @State private var detail: Caption?
    @State private var onlyReview = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.openURL) private var openURL
    private var phase: Phase { room.state.phase }
    private var reviewing: Bool { phase == .review }
    private var rows: [Caption] { onlyReview ? room.captions.rows.filter { !$0.flags.isEmpty } : room.captions.rows }
    private var title: String {
        switch phase {
        case .review: return "本场回看"
        case .pausing: return "正在暂停"
        case .paused: return "已暂停"
        case .finishing: return "整理最后一句"
        default: return "收音中"
        }
    }
    var body: some View {
        VStack(spacing:0) {
            top
            if phase == .paused { pauseCard }
            if reviewing {
                HStack {
                    Text("\(room.captions.rows.count) 条字幕").font(.subheadline.weight(.medium))
                    Spacer()
                    Toggle("只看待核",isOn:$onlyReview).font(.footnote).fixedSize()
                        .accessibilityIdentifier("review.filter")
                }.padding(.horizontal,20).padding(.vertical,9)
            }
            if let alert = room.notice, alert != room.state.cause?.message {
                HStack(alignment:.top,spacing:0) {
                    Notice(message:alert).accessibilityIdentifier("meeting.notice")
                    Button { room.clearNotice() } label: { Image(systemName:"xmark").frame(width:44,height:44) }
                        .accessibilityLabel("关闭提示")
                }.padding(.horizontal,16)
            }
            if phase == .live && (room.waiting > 1 || room.light || !room.optimized) {
                Text(room.waiting > 1 ? "有 \(room.waiting) 段待处理，优先完成定稿" :
                        room.light ? "节能中，已减少临时字幕刷新" : "本机使用兼容解码，译文可能稍慢")
                    .font(.footnote).foregroundStyle(.secondary).padding(.vertical,6)
            }
            transcript
        }.safeAreaInset(edge:.bottom,spacing:0) { controls }
            .sheet(item:$detail) { row in
                ZStack {
                    CaptionDetail(row:room.captions.rows.first(where:{ $0.id == row.id }) ?? row)
                        .safeAreaInset(edge:.top) { if room.isRecording { RecordingIndicator(room:room).padding(.top,8) } }
                    if scene != .active { PrivacyCover() }
                }
            }
            .alert("结束本次会议？",isPresented:$confirmEnd) {
                Button("结束并回看",role:.destructive) { room.finish() }.accessibilityIdentifier("meeting.confirmEnd")
                Button("继续",role:.cancel) {}
            } message: { Text(room.isRecording ? "正在录音。结束后停止录制，可选择保留字幕和原音，或不保存本次。" : "结束后停止收音，可选择保存或清空本场。") }
            .alert("不保存本次会议？",isPresented:$confirmClear) {
                Button("清空并返回",role:.destructive) { room.clear() }.accessibilityIdentifier("review.confirmClear")
                Button("取消",role:.cancel) {}
            } message: { Text("本场字幕、原音和草稿会一起删除，无法恢复。") }
    }

    private var top: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:10) {
                StatePill(text:title,color:phase == .paused ? Palette.warm : Palette.accent)
                    .accessibilityIdentifier("meeting.state")
                Text(TimeLabel.format(room.elapsed)).font(.body.monospacedDigit().weight(.medium))
                if !reviewing { RecordingIndicator(room:room) }
                Spacer(minLength:2)
                ToolButton(symbol:"textformat.size",label:"阅读设置") { panel = .reading }
                    .accessibilityIdentifier("meeting.reading")
            }
            if let plan = room.plan,phase == .live {
                if room.pair == .tagalogEnglish {
                    Text("菲英试用 · 混说易漏词，请核对否定、批号和数字")
                        .font(.caption).foregroundStyle(Palette.warm)
                }
                HStack(alignment:.center) {
                    Text(plan.summary).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    Spacer(minLength:4)
                    VStack(spacing:5) {
                        ForEach(plan.bindings,id:\.index) { binding in
                            let meter = room.meters.indices.contains(binding.index) ? room.meters[binding.index] : Meter.quiet
                            ProgressView(value:meter.fraction).frame(width:62)
                                .tint(meter.peak >= 0.985 ? Color.red : Palette.accent)
                                .accessibilityLabel(binding.lock?.title ?? "输入电平")
                        }
                    }
                }
            } else if reviewing {
                Text(room.retention.audio ? "已停止收音 · 保存后可在会议历史中回听" : "已停止收音 · 未录音 · 可选择保存字幕")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal,20).padding(.top,9).padding(.bottom,11)
            .background(.bar).overlay(alignment:.bottom) { Divider() }
    }
    private var pauseCard: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(room.state.cause?.message ?? "收音已暂停。")
                .font(.subheadline).fixedSize(horizontal:false,vertical:true)
            if room.state.permission != .granted {
                Button("打开麦克风设置") {
                    if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
                }.frame(minHeight:44)
            } else if room.state.interruption {
                Text("等待系统释放音频输入").font(.caption).foregroundStyle(.secondary)
            } else if room.canResume {
                if room.canChangeLock {
                    Picker("继续时的输入语言",selection:Binding<Language?>(
                        get:{ room.plan?.bindings.first?.lock },set:{ room.changeLock($0) })) {
                        if room.pair.automatic { Text("自动").tag(Language?.none) }
                        ForEach(room.pair.languages) { lang in Text(lang.title).tag(Language?.some(lang)) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("meeting.language")
                }
                Button("重新试麦或更换输入") { room.probe() }.frame(minHeight:44)
                    .accessibilityIdentifier("meeting.reprobe")
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,18).padding(.vertical,8)
            .background(Palette.warm.opacity(0.08))
    }
    @ViewBuilder private var transcript: some View {
        if rows.isEmpty {
            VStack(spacing:15) {
                Spacer()
                if phase == .live {
                    Image(systemName:"waveform").font(.system(size:38,weight:.medium)).foregroundStyle(Palette.accent)
                    Text("等待发言").font(.title3.bold())
                    Text("开始讲话后，双语字幕会出现在这里。").font(.callout).foregroundStyle(.secondary)
                } else {
                    Image(systemName:"captions.bubble").font(.largeTitle).foregroundStyle(.secondary)
                    Text(onlyReview ? "没有待核字幕" : "暂无字幕").font(.headline)
                }
                Spacer()
            }.multilineTextAlignment(.center).padding(.horizontal,20).frame(maxWidth:.infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:12) {
                        if room.captions.retired > 0 {
                            Text("此处仅显示最近 600 条。更早的定稿可在保存后查看。").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(rows) { row in
                            Button { detail = row } label: { TranscriptCard(row:row,options:reading) }
                                .buttonStyle(.plain).accessibilityIdentifier(row.final ? "caption.final" : "caption.draft")
                        }
                        Color.clear.frame(height:1).id("latest")
                    }.padding(16)
                }
                .simultaneousGesture(DragGesture(minimumDistance:12).onChanged { _ in if !reviewing { follow = false } })
                .onChange(of:room.revision,initial:true) { _,_ in
                    if follow && !reviewing {
                        withAnimation(reduceMotion ? nil : .easeOut(duration:0.15)) { proxy.scrollTo("latest",anchor:.bottom) }
                    }
                }
                .overlay(alignment:.bottom) {
                    if !follow && !reviewing {
                        Button {
                            follow = true
                            proxy.scrollTo("latest",anchor:.bottom)
                        } label: {
                            Label("回到最新",systemImage:"arrow.down").font(.subheadline.bold())
                                .padding(.horizontal,16).padding(.vertical,12)
                                .background(.regularMaterial,in:Capsule()).shadow(color:.black.opacity(0.08),radius:6)
                        }.padding(.bottom,12).accessibilityIdentifier("meeting.follow")
                    }
                }
            }
        }
    }
    private var controls: some View {
        BottomBar {
            if reviewing {
                if room.archiveBusy { ProgressView("正在处理本机文件…").frame(minHeight:48) }
                else {
                    HStack(spacing:14) {
                        Button { confirmClear = true } label: {
                            Text("不保存本次").font(.subheadline.bold()).foregroundStyle(.red)
                                .frame(minWidth:90,minHeight:52)
                        }.accessibilityIdentifier("review.clear")
                        Button { panel = .save } label: { Label("存入历史",systemImage:"tray.and.arrow.down") }
                            .buttonStyle(PrimaryStyle()).accessibilityIdentifier("review.save")
                            .disabled(room.library == nil || (room.captions.rows.isEmpty && !room.retention.audio))
                    }
                }
            } else if phase.busy {
                ProgressView(title).frame(minHeight:48)
            } else {
                HStack(spacing:12) {
                    Button {
                        if phase == .live { room.pause() }
                        else if room.canResume { room.resume() }
                        else { room.probe() }
                    } label: {
                        Label(phase == .live ? "暂停" : room.canResume ? "继续" : "重新试麦",
                              systemImage:phase == .live ? "pause.fill" : "play.fill")
                    }.buttonStyle(PrimaryStyle())
                        .disabled(phase == .paused && !room.state.canProbe)
                        .accessibilityIdentifier(phase == .live ? "meeting.pause" : "meeting.resume")
                    Button { confirmEnd = true } label: {
                        Label("结束",systemImage:"stop.fill").font(.headline).foregroundStyle(.red)
                            .frame(minWidth:82,minHeight:56).padding(.horizontal,12)
                            .background(Color.red.opacity(0.09),in:RoundedRectangle(cornerRadius:18))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("meeting.end")
                }
            }
        }
    }
}

struct TranscriptCard: View {
    let row: Caption
    let options: ReadingOptions
    var inHistory = false
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    private var original: AttributedString {
        var text = AttributedString(row.original)
        if !row.settled && row.stable.count < row.original.count {
            let start = text.characters.index(text.startIndex,offsetBy:row.stable.count)
            text[start...].underlineStyle = Text.LineStyle(pattern:.dot,color:Palette.accent)
        }
        return text
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:8) {
                Image(systemName:row.final ? "person.crop.circle.fill" : "waveform")
                    .foregroundStyle(speakerColor)
                Text(row.final ? row.speakerName : row.interrupted ? "未定稿" : "临时字幕").font(.subheadline.weight(.semibold))
                Spacer(minLength:2)
                Text(row.source.short+" → "+row.target.short).font(.caption.weight(.medium)).foregroundStyle(Palette.accent)
                Text(row.stamp).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if options.mode != .translation || row.translated == nil || !row.flags.isDisjoint(with:[.unit,.date,.language,.mixedScripts,.clock,.identifier,.negation]) || (row.flags.contains(.number) && row.flags.contains(.translation)) {
                Text(original).font(.system(size:options.size.points*scale*(options.mode == .both ? 0.82 : 1)))
                    .foregroundStyle(options.mode == .both ? Color.secondary : .primary)
                    .lineSpacing(4).fixedSize(horizontal:false,vertical:true)
            }
            if options.mode != .original {
                if let text = row.translated {
                    Text(text).font(.system(size:options.size.points*scale,weight:.medium))
                        .lineSpacing(5).fixedSize(horizontal:false,vertical:true)
                } else if row.waiting || !row.settled {
                    Text(row.waiting ? "正在翻译…" : "等待更多语境…").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Label("译文未完成",systemImage:"exclamationmark.circle").font(.footnote).foregroundStyle(Palette.warm)
                }
            }
            if !row.flags.isEmpty {
                let priority:[Review] = [.unit,.negation,.identifier,.clock,.date,.overlap,.language,.mixedScripts]
                let flags = (priority + Review.allCases.filter { !priority.contains($0) }).filter(row.flags.contains)
                HStack(spacing:6) {
                    Image(systemName:"exclamationmark.circle")
                    Text(flags.prefix(inHistory ? flags.count : 2).map(\.rawValue).joined(separator:" · ")+(!inHistory && flags.count > 2 ? " +\(flags.count-2)" : ""))
                    Spacer(minLength:0)
                    if !inHistory { Image(systemName:"chevron.right") }
                }.font(.caption.weight(.medium)).foregroundStyle(Palette.warm)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(17)
            .background(Palette.surface,in:RoundedRectangle(cornerRadius:20,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:20,style:.continuous)
                .stroke(row.final ? .primary.opacity(0.045) : Palette.accent.opacity(0.6),
                        style:StrokeStyle(lineWidth:1,dash:row.final ? [] : [5,4])))
            .accessibilityElement(children:.combine).accessibilityHint(inHistory ? "" : "查看完整双语与复核提示")
    }
    private var speakerColor: Color {
        guard let number = row.speaker else { return .secondary }
        return [Palette.accent,Color.indigo,Color.orange,Color.purple][(max(1,number)-1)%4]
    }
}

private struct CaptionDetail: View {
    let row: Caption
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:15) {
                    Text("\(row.stamp) · \(row.speakerName)").font(.headline)
                    Surface {
                        Text("原文 · \(row.source.title)").font(.caption.bold()).foregroundStyle(.secondary)
                        Text(row.original).font(.title3)
                        Divider()
                        Text("译文 · \(row.target.title)").font(.caption.bold()).foregroundStyle(Palette.accent)
                        Text(row.translated ?? "未完成").font(.title3)
                    }
                    if row.interrupted { Notice(message:"收音中断，这一段未能定稿。") }
                    else if !row.final { Notice(message:"点状下划线表示仍在更新的临时文字，提交原文前整句都可能变化。") }
                    if row.flags.contains(.unit) { Notice(message:"金额、币种或百分比可能不一致。请以发言者确认为准。") }
                    if !row.flags.isEmpty {
                        Notice(message:Review.allCases.filter(row.flags.contains).map(\.rawValue).joined(separator:" · "))
                    }
                    Text("编号只用于区分本场声音，短句或噪声可能造成误分。多人同声可能有遗漏，请直接向发言者核对。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(20)
            }.background(Palette.canvas).navigationTitle("字幕详情").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
