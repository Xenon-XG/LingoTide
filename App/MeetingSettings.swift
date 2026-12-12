import SwiftUI

// A single explicit choice per meeting. Selecting a language never starts a
// download, and enabling either track invalidates any earlier consent.
struct LanguagesPanel: View {
    let room: MeetingCoordinator
    let pack: PackController
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    ForEach(MeetingPair.allCases.filter { pack.supports($0) }) { pair in
                        let selected = pair == room.pair
                        Button {
                            if !selected {
                                pack.change(pair)
                                if pack.pair == pair {
                                    room.selectPair(pair)
                                    if !pack.ready { room.clearNotice() }
                                }
                            }
                            dismiss()
                        } label: {
                            Surface {
                                HStack(alignment:.firstTextBaseline) {
                                    Text(pair.title).font(.title3.bold())
                                    Spacer()
                                    Image(systemName:selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? Palette.accent : Color.secondary)
                                }
                                Text(pair.guide).font(.subheadline).foregroundStyle(.secondary)
                                Text("独立文件 \(megabytes(pack.uniqueBytes(pair))) · 共用语音文件 \(megabytes(pack.sharedBytes))")
                                    .font(.footnote.monospacedDigit()).foregroundStyle(Palette.accent)
                            }
                            .overlay(RoundedRectangle(cornerRadius:22).stroke(selected ? Palette.accent : Color.clear,lineWidth:2))
                        }.buttonStyle(.plain).disabled(!selected && pack.action != nil)
                            .accessibilityIdentifier("languages.\(pair.rawValue)")
                            .accessibilityValue(selected ? "已选择" : "未选择")
                    }
                    if pack.action != nil {
                        ProgressView("正在处理当前离线包…").font(.caption)
                    }
                    Label("选择后回到首页校验。只在你点按下载后联网，已通过校验的共用文件不会重复下载。",systemImage:"arrow.down.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(20)
            }.background(Palette.canvas).navigationTitle("会议语言").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

extension MeetingPair {
    var guide: String {
        switch self {
        case .chineseEnglish: return "中英双向，支持同一输入自动判断或锁定语言。"
        case .japaneseEnglish: return "日英双向，可自动判断或锁定。人名、日期与数字建议对照原文。"
        case .tagalogEnglish: return "Tagalog 双向试用。请指定发言语言，暂停可换向。混说英语时漏词风险高，务必复核否定、批号和数量。"
        }
    }
}

struct RecordingIndicator: View {
    let room: MeetingCoordinator
    var body: some View {
        Label(room.retentionStatus,systemImage:room.isRecording ? "record.circle.fill" :
                room.retention.audio ? "pause.circle.fill" : "waveform.slash")
            .font(.caption.bold())
            .foregroundStyle(room.isRecording ? Color.red : room.lostAudio ? Palette.warm : Color.secondary)
            .fixedSize(horizontal:false,vertical:true)
            .accessibilityIdentifier(room.isRecording ? "meeting.recording" : "meeting.recordState")
    }
}

private struct TrackChoice: View {
    let title:String
    let icon:String
    let detail:String
    @Binding var enabled:Bool
    let key:String
    var body: some View {
        Button {
            enabled.toggle()
        } label: {
            HStack(alignment:.center,spacing:12) {
                RowTitle(icon:icon,title:title,detail:detail)
                Spacer(minLength:0)
                Image(systemName:enabled ? "checkmark.square.fill" : "square")
                    .font(.title2).foregroundStyle(Palette.accent)
            }.contentShape(Rectangle()).frame(minHeight:50)
        }.buttonStyle(.plain)
            .accessibilityIdentifier(key)
            .accessibilityLabel(title)
            .accessibilityValue(enabled ? "已开启" : "已关闭")
            .accessibilityHint(detail)
    }
}

struct RetentionPanel: View {
    let room: MeetingCoordinator
    @State private var choice: Retention
    @Environment(\.dismiss) private var dismiss
    init(room:MeetingCoordinator) {
        self.room = room
        _choice = State(initialValue:room.retention)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Surface {
                        TrackChoice(title:"保存双语字幕",icon:"captions.bubble",
                                    detail:"保留定稿、匿名发言编号与复核提示。",enabled:$choice.text,key:"retention.text")
                        Divider()
                        TrackChoice(title:"录制会议原音",icon:"waveform",
                                    detail:"只录正式会议选中的输入。暂停和试麦期间不录音。",enabled:$choice.audio,key:"retention.audio")
                    }
                    if choice.audio {
                        Notice(message:"请先征得所有与会者的录音同意。每小时约占 115 MB，双路约 230 MB。原音仅供本机回听，最长 12 小时。")
                    }
                    Surface {
                        Label("仅这一次",systemImage:"lock.shield").font(.headline)
                        Text("勾选的内容会在开会后写入本机受保护的草稿，意外退出后可能恢复。结束时可以取消任意一项，或选择不保存本次。")
                        Text("两项都关闭时，字幕只在内存暂存，可在结束时选择保存。原音无法事后补录。")
                        Text("应用不上传或云同步。已请求 iOS 从备份排除会议及草稿，实际由系统决定。升级请沿用同一签名应用标识覆盖安装，卸载会丢失历史和模型。")
                    }.font(.subheadline).foregroundStyle(.secondary)
                }.padding(20)
            }.background(Palette.canvas).navigationTitle("本次保存").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
                .safeAreaInset(edge:.bottom,spacing:0) {
                    BottomBar {
                        Button {
                            room.setRetention(choice)
                            dismiss()
                        } label: {
                            Text(choice.audio ? "确认本次录音选择" : "使用本次选择")
                        }.buttonStyle(PrimaryStyle()).accessibilityIdentifier("retention.apply")
                    }
                }
        }
    }
}

struct SavePanel: View {
    let room: MeetingCoordinator
    @State private var title = ""
    @State private var keep:Retention
    @Environment(\.dismiss) private var dismiss
    init(room:MeetingCoordinator) {
        self.room = room
        let plan = room.retention
        _keep = State(initialValue:Retention(text:(!plan.enabled || plan.text) && !room.captions.rows.isEmpty,audio:plan.audio))
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Surface {
                        Text("会议名称").font(.headline)
                        TextField(room.pair.shortTitle+"会议",text:$title)
                            .textFieldStyle(.roundedBorder).submitLabel(.done).autocorrectionDisabled()
                            .accessibilityIdentifier("save.name")
                            .onChange(of:title) { _,value in if value.count > 60 { title = String(value.prefix(60)) } }
                        Text("\(room.pair.title) · \(TimeLabel.format(room.elapsed))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Surface {
                        if !room.captions.rows.isEmpty {
                            TrackChoice(title:"保存字幕",icon:"captions.bubble",detail:"原文、译文和时间位置",enabled:$keep.text,key:"save.text")
                        } else { Text("没有可保存的字幕").foregroundStyle(.secondary) }
                        Divider()
                        if room.retention.audio {
                            TrackChoice(title:"保存原音",icon:"waveform",detail:"可在会议历史中回听",enabled:$keep.audio,key:"save.audio")
                        } else {
                            Label("本场未录音",systemImage:"waveform.slash").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if room.lostAudio || room.lostText {
                        Notice(message:"本次部分内容未能写入，只能保存已完成的部分。")
                    }
                    Text("请确保已获同意。内容只保留在这台 iPhone，未选中的草稿会在保存时删除。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let error = room.saveMessage { Notice(message:error).accessibilityIdentifier("save.error") }
                }.padding(20).disabled(room.archiveBusy)
            }.scrollDismissesKeyboard(.interactively).background(Palette.canvas)
                .navigationTitle("存入会议历史").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) {
                    Button("取消") { dismiss() }.disabled(room.archiveBusy)
                } }
                .safeAreaInset(edge:.bottom,spacing:0) {
                    BottomBar {
                        if room.archiveBusy {
                            ProgressView("正在校验并保存…").frame(minHeight:52)
                        } else {
                            Button {
                                Task { if await room.save(title:title,keep:keep) { dismiss() } }
                            } label: { Label("保存到本机",systemImage:"checkmark") }
                                .buttonStyle(PrimaryStyle()).disabled(!keep.enabled).accessibilityIdentifier("save.commit")
                        }
                    }
                }
        }.interactiveDismissDisabled(room.archiveBusy)
    }
}
