import SwiftUI

struct ProbeScreen: View {
    let room: MeetingCoordinator
    @State private var showBinding = false
    @State private var chinese = 0
    @State private var english = 1
    private var route: ActiveRoute? { room.route }
    private var lanes: [InputLane] { route?.lanes ?? [] }
    private var singleLane: Int {
        if case .single(let index,_) = room.choice { return index }
        return lanes.first?.id ?? 0
    }
    private var language: Language? {
        if case .single(_,let lang) = room.choice { return lang }
        return nil
    }
    private var passed: Bool { room.proof?.allows(chinese,english) == true }
    private var canStart: Bool {
        guard room.state.canStart,room.validPlan != nil else { return false }
        if showBinding {
            return passed && room.choice == .separate(chinese:chinese,english:english)
        }
        return true
    }
    private func reset() {
        showBinding = false
        chinese = lanes.first?.id ?? 0
        english = lanes.dropFirst().first?.id ?? 1
        room.choice = .single(lane:chinese,lock:room.pair.defaultLock)
    }
    private func propose() {
        if showBinding && passed { room.choice = .separate(chinese:chinese,english:english) }
        else { room.choice = .single(lane:lanes.first?.id ?? 0,lock:room.pair.defaultLock) }
    }
    var body: some View {
        VStack(spacing:0) {
            HStack {
                ToolButton(symbol:"chevron.left",label:"返回并停止试麦") { room.cancelSetup() }
                    .accessibilityIdentifier("probe.back")
                Text("试麦与输入").font(.title3.bold())
                Spacer()
                StatePill(text:"试麦中")
            }.padding(.horizontal,20).padding(.vertical,8)
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    inputPanel
                    if let notice = room.notice { Notice(message: notice) }
                    if let route {
                        Surface {
                            Text("实时音量").font(.headline)
                            ForEach(lanes) { lane in
                                MeterView(name:lane.name,meter:room.meters.indices.contains(lane.id) ? room.meters[lane.id] : .quiet)
                                    .accessibilityIdentifier("probe.level.\(lane.id)")
                            }
                            Text("\(Int(route.sampleRate)) Hz · \(route.clientChannels) 声道 · 试麦不转写")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                                .accessibilityIdentifier("probe.rate")
                            Text(route.explanation).font(.subheadline).foregroundStyle(.secondary)
                            if route.sampleRate < 16000 {
                                Notice(message:"当前输入为窄带音频。建议在安静处靠近耳麦，或切换到内建麦克风。")
                            }
                        }
                        Surface {
                            Text("语言分配").font(.headline)
                            if route.isParallel {
                                Picker("分配方式",selection:$showBinding) {
                                    Text("共用一路").tag(false)
                                    Text("分开输入").tag(true)
                                }.pickerStyle(.segmented).accessibilityIdentifier("probe.mode")
                            }
                            if showBinding && route.isParallel { pairedPanel }
                            else { singlePanel }
                        }
                    }
                }.padding(.horizontal,20).padding(.top,10).padding(.bottom,20)
            }
        }.safeAreaInset(edge:.bottom,spacing:0) {
            BottomBar {
                if showBinding, canStart, let plan = room.validPlan {
                    Text(plan.summary).font(.footnote.weight(.medium))
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("probe.assignment")
                } else if !canStart {
                    Text(showBinding ? "需要两边分别通过试麦" : "正在确认输入信号")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !room.pair.automatic && !showBinding {
                    Text((language ?? room.pair.first).title+"输入 · 暂停可换向 · 混说请核对")
                        .font(.footnote).foregroundStyle(Palette.warm)
                }
                if room.retention.audio {
                    Label("开始后录制原音",systemImage:"record.circle").font(.footnote.bold()).foregroundStyle(.red)
                }
                Button { room.begin() } label: {
                    Label(room.state.hasMeeting ? "继续会议" : "开始会议",systemImage:"play.fill")
                }.buttonStyle(PrimaryStyle()).disabled(!canStart).accessibilityIdentifier("probe.start")
            }
        }
        .onChange(of:route,initial:true) { _,_ in reset() }
        .onChange(of:showBinding) { _,_ in propose() }
        .onChange(of:passed) { _,_ in if showBinding { propose() } }
        .onChange(of:chinese) { _,_ in propose() }
        .onChange(of:english) { _,_ in propose() }
    }

    private var inputPanel: some View {
        Surface {
            HStack {
                Text("输入设备").font(.headline)
                Spacer()
                Menu {
                    Button("跟随系统") { room.probe() }
                    ForEach(room.ports) { port in
                        Button(port.name) { room.probe(InputRequest(preferredPort:port.id)) }
                    }
                } label: {
                    HStack {
                        Text(room.request.dual ? "双设备" : room.request.preferredPort == nil ? "跟随系统" : "切换输入")
                        Image(systemName:"chevron.up.chevron.down").font(.caption.bold())
                    }.frame(minHeight:44)
                }.accessibilityIdentifier("probe.device")
            }
            if room.canTryDual {
                Button {
                    room.probe(InputRequest(dual:!room.request.dual))
                } label: {
                    Label(room.request.dual ? "切回单设备" : "检测内建麦克风与耳麦",systemImage:"headphones")
                        .frame(minHeight:44,alignment:.leading)
                }.accessibilityIdentifier("probe.dual")
                Text("双设备需要支持输入和输出的有线或蓝牙耳麦。检测时会重新配置音频路由。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("可在当前设备中切换输入，或连接多声道 USB 声卡。内建麦克风与耳麦并用需 iOS 26.2 或更新系统。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var singlePanel: some View {
        if lanes.count > 1 {
            Picker("共用输入",selection: Binding(get:{ singleLane },set:{ room.choice = .single(lane:$0,lock:language) })) {
                ForEach(lanes) { Text($0.name).tag($0.id) }
            }.pickerStyle(.menu).accessibilityIdentifier("probe.channel")
        }
        Picker("识别语言",selection: Binding<Language?>(get:{ language },set:{ room.choice = .single(lane:singleLane,lock:$0) })) {
            if room.pair.automatic { Text(room.pair.shortTitle+"自动").tag(Language?.none) }
            ForEach(room.pair.languages) { lang in Text(lang.title).tag(Language?.some(lang)) }
        }.pickerStyle(.segmented).accessibilityIdentifier("probe.language")
        Text(language.map { "锁定\($0.title)识别，翻译成\(room.pair.other($0).title)。" } ?? "按语段自动判断，\(room.pair.title)。")
            .font(.footnote).foregroundStyle(.secondary)
    }
    @ViewBuilder private var pairedPanel: some View {
        Text("依次靠近两个输入讲话，每次约两秒，另一边保持安静。")
            .font(.subheadline).foregroundStyle(.secondary)
        laneMenu(room.pair.first,selection:$chinese,against:english)
        laneMenu(room.pair.second,selection:$english,against:chinese)
        if chinese == english { Notice(message:"请分配两个不同的输入。") }
        else if passed { Label("两边均已独立收到声音",systemImage:"checkmark.seal.fill").foregroundStyle(Palette.accent) }
        else { Text("如果两条音量条总是同步，可能已经混音。请改用共用一路。").font(.footnote).foregroundStyle(.secondary) }
    }
    private func laneMenu(_ language: Language, selection: Binding<Int>,against second:Int) -> some View {
        let heard = room.proof?.heard(selection.wrappedValue,against:second) == true
        return HStack {
            Image(systemName: heard ? "checkmark.circle.fill" : "circle").foregroundStyle(heard ? Palette.accent : .secondary)
                .accessibilityLabel(heard ? "已通过" : "请单独讲话")
            Text(language.title).font(.body.weight(.medium))
            Spacer(minLength:2)
            Picker(language.title,selection:selection) {
                ForEach(lanes) { lane in Text(lane.name).tag(lane.id) }
            }.labelsHidden().frame(minHeight:44).accessibilityIdentifier("probe.bind.\(language.tag)")
        }
    }
}

struct MeterView: View {
    let name: String
    let meter: Meter
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            Text(name).font(.subheadline.weight(.medium))
            GeometryReader { proxy in
                ZStack(alignment:.leading) {
                    Capsule().fill(.secondary.opacity(0.12))
                    Capsule().fill(meter.peak >= 0.985 ? Color.red : Palette.accent)
                        .frame(width:proxy.size.width*meter.fraction)
                }
            }.frame(height:10)
            HStack {
                Text(meter.guidance)
                Spacer()
                Text("\(Int(meter.db)) dBFS").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children:.combine)
    }
}
