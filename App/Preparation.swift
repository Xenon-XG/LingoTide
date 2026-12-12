import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct Home: View {
    let room: MeetingCoordinator
    let pack: PackController
    let usable: Bool
    @Binding var panel: Panel?
    @Environment(\.openURL) private var openURL
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack(spacing:11) {
                    BrandMark().frame(width:39,height:39)
                    Text("听澜").font(.title2.bold())
                    Spacer()
                    Button { room.acknowledgeSaved(); panel = .history } label: {
                        Label("会议历史",systemImage:"clock.arrow.circlepath").font(.subheadline.weight(.semibold))
                            .frame(minHeight:44)
                    }.accessibilityIdentifier("home.history")
                    ToolButton(symbol:"info.circle",label:"使用与隐私") { panel = .about }
                        .accessibilityIdentifier("home.about")
                }
                if let saved = room.lastSaved {
                    Button { room.acknowledgeSaved(); panel = .history } label: {
                        HStack {
                            Label("已保存「\(saved.displayTitle)」",systemImage:"checkmark.circle.fill")
                                .lineLimit(2).multilineTextAlignment(.leading)
                            Spacer()
                            Text("查看")
                        }.font(.subheadline.bold()).padding(12).frame(maxWidth:.infinity)
                            .background(Palette.accent.opacity(0.09),in:RoundedRectangle(cornerRadius:15))
                    }.accessibilityIdentifier("home.saved")
                }
                Button { panel = .languages } label: { Hero(pair:room.pair) }
                    .buttonStyle(.plain).accessibilityLabel("切换会议语言").accessibilityValue(room.pair.title)
                    .accessibilityIdentifier("home.languages")
                HStack {
                    Text("会前检查").font(.title3.bold())
                    Spacer()
                    if room.retention.audio {
                        Label("已选录音",systemImage:"record.circle").font(.subheadline.bold()).foregroundStyle(.red)
                    }
                }
                Surface {
                    Button { panel = .pack } label: {
                        HStack {
                            RowTitle(icon: "arrow.down.circle",title:"离线模型",
                                     detail: usable ? "\(pack.store?.catalog.assets.count ?? 0) 个文件已校验" : "\(pack.status) · \(megabytes(pack.total))")
                            Spacer(minLength:2)
                            if usable { Image(systemName:"checkmark.circle.fill").foregroundStyle(Palette.accent) }
                            Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("home.models")
                    Divider()
                    HStack {
                        RowTitle(icon:"mic",title:"麦克风",
                                 detail: room.state.permission == .granted ? "可试麦并选择输入" : "仅在试麦与会议时收音")
                        Spacer(minLength:3)
                        if room.state.permission == .granted {
                            Image(systemName:"checkmark.circle.fill").foregroundStyle(Palette.accent)
                                .accessibilityLabel("已授权")
                        } else {
                            Button(room.state.permission == .denied ? "去设置" : "允许") { permissionAction() }
                                .font(.subheadline.weight(.semibold)).frame(minHeight:44)
                                .accessibilityIdentifier("home.permission")
                        }
                    }
                    Divider()
                    Button { panel = .retention } label: {
                        HStack {
                            RowTitle(icon:room.retention.audio ? "waveform" : "externaldrive",
                                     title:"本次保存",detail:room.retention.label)
                            Spacer(minLength:2)
                            Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("home.retention")
                        .accessibilityValue(room.retention.label)
                        .disabled(room.library == nil)
                    Divider()
                    Button { room.setConsent(!room.state.consent) } label: {
                        HStack(spacing: 12) {
                            Text(room.retention.audio ? "已获所有与会者同意收音并录音" : room.retention.text ? "已获同意收音并保存字幕" : "已告知与会者并获得同意").font(.subheadline.weight(.medium))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal:false,vertical:true)
                            Spacer(minLength: 0)
                            Image(systemName:room.state.consent ? "checkmark.square.fill" : "square")
                                .font(.title2).foregroundStyle(Palette.accent)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth:.infinity,minHeight:48,alignment:.leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.consent")
                    .accessibilityLabel(room.retention.audio ? "已获所有与会者同意收音并录音" : room.retention.text ? "已获同意收音并保存字幕" : "已告知与会者并获得同意")
                    .accessibilityValue(room.state.consent ? "已确认" : "未确认")
                    .accessibilityHint(room.state.consent ? "取消确认" : "确认后方可试麦")
                }
                if let message = room.notice { Notice(message:message) }
                if room.state.thermalCritical { Notice(message:LocalFailure.thermal.localizedDescription) }
                Label(room.retention.enabled ? "离开前台暂停。已选内容将写入受保护的本机草稿，结束时可删除。" : "默认不录音。字幕仅在内存中暂存，结束时可选择保存。",systemImage:"lock.shield")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    .padding(.horizontal,4)
            }.padding(.horizontal,20).padding(.top,8).padding(.bottom,24)
        }
        .clipped()
        .safeAreaInset(edge:.bottom,spacing:0) {
            BottomBar {
                if !usable {
                    Button { panel = .pack } label: { Label("准备离线模型",systemImage:"arrow.down.circle") }
                        .buttonStyle(PrimaryStyle()).accessibilityIdentifier("home.prepare")
                } else if room.state.permission != .granted {
                    Button { permissionAction() } label: {
                        Label(room.state.permission == .denied ? "打开麦克风设置" : "允许使用麦克风",systemImage:"mic")
                    }.buttonStyle(PrimaryStyle()).accessibilityIdentifier("home.authorize")
                } else {
                    if !room.state.consent { Text("请先确认已获得同意").font(.footnote).foregroundStyle(.secondary) }
                    Button { room.probe() } label: { Label("试麦与输入",systemImage:"waveform") }
                        .buttonStyle(PrimaryStyle()).disabled(!room.state.canProbe).accessibilityIdentifier("home.probe")
                }
            }
        }
    }
    private func permissionAction() {
        if room.state.permission == .denied {
            if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
        } else { Task { await room.permit() } }
    }
}

private struct Hero: View {
    let pair:MeetingPair
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Label("切换会议语言",systemImage:"chevron.down").font(.subheadline.bold())
                Spacer()
                Label("本机处理",systemImage:"iphone").font(.caption.bold()).foregroundStyle(Palette.foam)
            }
            WaveTrace().frame(height:36).padding(.horizontal,-20)
            ViewThatFits(in:.horizontal) {
                HStack { Text(pair.left); Spacer(); Image(systemName:"arrow.left.arrow.right"); Spacer(); Text("English") }
                    .font(.title2.bold())
                VStack(alignment:.leading) { Text(pair.left); Label("English",systemImage:"arrow.up.arrow.down") }
                    .font(.title3.bold())
            }
        }.frame(maxWidth:.infinity,alignment:.leading).foregroundStyle(.white).padding(18)
            .background(LinearGradient(colors:[Palette.sea,Palette.ink],startPoint:.topLeading,endPoint:.bottomTrailing),
                        in: RoundedRectangle(cornerRadius:26,style:.continuous))
            .clipShape(RoundedRectangle(cornerRadius:26,style:.continuous))
            .accessibilityElement(children:.combine)
    }
}

struct PackScreen: View {
    let pack: PackController
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var confirmErase = false
    @State private var confirmDownload = false
    private var percent: Double {
        pack.progress?.fraction ?? min(1, Double(pack.installed)/Double(max(1,pack.total)))
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Surface {
                        HStack {
                            Text(pack.pair.shortTitle+"双向").font(.title3.bold())
                            Spacer()
                            StatePill(text:pack.status,color:pack.ready ? Palette.accent : Palette.warm)
                        }
                        Text(pack.pair.guide).font(.subheadline).foregroundStyle(.secondary)
                        ProgressView(value:percent).tint(Palette.accent)
                        Text("\(megabytes(pack.progress?.received ?? pack.installed)) / \(megabytes(pack.total))")
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        if let detail = pack.progress { Text(detail.label).font(.callout) }
                        if let message = pack.message { Notice(message:message) }
                        if pack.canCancel {
                            Button("停止准备") { pack.stop() }.disabled(pack.cancelled).frame(minHeight:44)
                                .accessibilityIdentifier("pack.stop")
                        } else if pack.action != nil { ProgressView().frame(maxWidth:.infinity) }
                        else if pack.store != nil {
                            if !pack.ready {
                                Button { confirmDownload = true } label: {
                                    Label(pack.installed > 0 ? "补齐或修复" : "下载离线模型",systemImage:"arrow.down.circle")
                                }.buttonStyle(PrimaryStyle()).accessibilityIdentifier("pack.download")
                                Button { importing = true } label: { Label("从文件夹导入",systemImage:"folder") }
                                    .frame(maxWidth:.infinity,minHeight:44).accessibilityIdentifier("pack.import")
                            }
                            Button("重新校验") { pack.execute(.check) }.frame(maxWidth:.infinity,minHeight:44)
                                .accessibilityIdentifier("pack.check")
                        }
                    }
                    Text("仅点按下载时，听澜会连接 Hugging Face、GitHub 及其文件分发服务。下载方会看到网络地址与模型请求。可使用本机文件夹导入。各语言共用一套通用语音文件。建议预留 1 GB。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let store = pack.store {
                        Surface {
                            Text("文件清单  ·  v\(store.catalog.version)").font(.headline)
                            ForEach(pack.roles,id:\.self) { role in
                                let group = store.catalog.assets.filter { $0.role == role }
                                let damaged = group.contains { pack.report.damaged.contains($0.file) }
                                let complete = group.allSatisfy { pack.report.present.contains($0.file) }
                                DisclosureGroup {
                                    ForEach(group) { file in
                                        VStack(alignment:.leading,spacing:6) {
                                            Text(file.file).font(.footnote.bold())
                                            Text(file.sha256).font(.caption2.monospaced()).textSelection(.enabled)
                                                .foregroundStyle(.secondary)
                                        }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,5)
                                    }
                                } label: {
                                    HStack {
                                        Image(systemName: damaged ? "exclamationmark.circle" : complete ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(damaged ? Palette.warm : Palette.accent)
                                            .accessibilityLabel(damaged ? "损坏" : complete ? "已校验" : "缺少文件")
                                        Text(group.first?.label ?? role).font(.subheadline)
                                        Spacer(minLength:3)
                                        Text(megabytes(group.reduce(0){$0+$1.size})).font(.caption).foregroundStyle(.secondary)
                                    }.frame(minHeight:32)
                                }
                            }
                            Text("每个文件核对大小与 SHA-256。校验通过后，请在会前用飞行模式试用一次。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink { CreditsScreen() } label: { Label("模型来源与许可",systemImage:"doc.text") }
                        .frame(minHeight:44)
                    if pack.installed > 0 || !pack.report.damaged.isEmpty {
                        Button("删除本语言包",role:.destructive) { confirmErase = true }
                            .frame(maxWidth:.infinity,minHeight:48).disabled(pack.action != nil)
                            .accessibilityIdentifier("pack.erase")
                    }
                }.padding(20)
            }.background(Palette.canvas).navigationTitle("离线模型").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("pack.done")
                } }
                .fileImporter(isPresented:$importing,allowedContentTypes:[.folder]) { result in
                    if case .success(let url) = result { pack.execute(.folder(url)) }
                    else { pack.failedImport() }
                }
                .alert("删除"+pack.pair.shortTitle+"离线包？",isPresented:$confirmErase) {
                    Button("删除本语言包",role:.destructive) { pack.execute(.erase) }
                    Button("取消",role:.cancel) {}
                } message: { Text("其他语言仍在使用的语音文件会保留，会议历史不受影响。本语言下次开会前需要重新准备。") }
                .alert("从公开模型站点下载？",isPresented:$confirmDownload) {
                    Button("确认下载") { pack.execute(.fetch) }
                        .accessibilityIdentifier("pack.confirmDownload")
                    Button("取消",role:.cancel) {}
                        .accessibilityIdentifier("pack.cancelDownload")
                } message: {
                    Text("将下载约 \(megabytes(pack.total-pack.installed))，可能使用蜂窝数据。请先查看模型来源与许可。")
                }
        }
    }
}

struct AboutScreen: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Surface {
                        RowTitle(icon:"person.3",title:"让大家知道",detail:"征得与会者同意后再试麦。尽量把设备放在桌面中央，避开空调出风口、摩擦和扬声器。")
                        RowTitle(icon:"waveform",title:"选择输入",detail:"中英、日英可以自动判断或锁定。菲英须指定语言，单路可暂停换向。分开输入前须分别试麦。")
                        RowTitle(icon:"captions.bubble",title:"看清字幕状态",detail:"临时字幕会随上下文修订。点按字幕可看原文、译文和复核提示。请核对金额、姓名和日期。")
                        RowTitle(icon:"person.2",title:"匿名编号",detail:"只在本场按声音相似度分组，可能合并或拆错。标注待核的编号仅供参考。多人同声时可能只收到较响的一人。")
                        RowTitle(icon:"lock.shield",title:"保留在手机上",detail:"保存与录音默认关闭，可分别选择。录音须获同意，不含试麦和暂停。已选内容会写入本机草稿，意外中止可能留下部分。会后可回看、回听或连同原音删除。应用不上传或云同步。已标记历史和草稿不备份，iOS 决定最终备份行为。升级请保留原安装。")
                    }
                    NavigationLink { CreditsScreen() } label: {
                        Label("模型来源与许可",systemImage:"doc.text").frame(minHeight:44)
                    }
                }.padding(20)
            }.background(Palette.canvas).navigationTitle("使用与隐私").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
struct CreditsScreen: View {
    var body: some View {
        List {
            Section("引擎与来源") {
                Text("Microsoft ONNX Runtime 1.23.2 · MIT\n本地 CPU 推理，关闭运行时遥测。")
                Text("SenseVoiceSmall · 阿里巴巴集团 / iic / FunAudioLLM\nk2-fsa / csukuangfj 的 INT8 转换。保留模型原名并按 FunASR 模型开源协议 1.1 使用。")
                Text("Silero VAD · Silero Team · MIT\nCAM++ 中英模型 · iic / 3D-Speaker · Apache 2.0\n采用 k2-fsa 的 ONNX 转换。")
                Text("pyannote/segmentation-3.0 · CNRS · MIT\n采用 onnx-community 的公开 ONNX 转换。")
                Text("OPUS-MT · Helsinki-NLP，Jörg Tiedemann 与 Santhosh Thottingal。Xenova 量化转换。中译英 CC BY 4.0，英译中 Apache 2.0。听澜在内存中优化输出投影。")
                Text("日译英 · Helsinki-NLP OPUS-MT / Xenova · Apache 2.0\n英译日 · staka FuguMT / Kadonox · CC BY-SA 4.0")
                Text("菲律宾语 FastConformer · NCSpeech / OpenVoiceOS / AladdinChen · CC BY 4.0\n菲英互译 · Helsinki-NLP OPUS-MT / HackitzLabs · Apache 2.0")
            }
            Section("许可文本与出处") {
                ForEach(["Sources","FunASR","Apache-2.0","CC-BY-4.0","CC-BY-SA-4.0","Silero","pyannote","ONNXRuntime","ORT-Notices"],id:\.self) { name in
                    NavigationLink(name) { LicenseText(name: name) }
                }
            }
        }.font(.subheadline).navigationTitle("模型来源与许可")
    }
}
private struct LicenseText: View {
    let name: String
    @State private var parts = [String]()
    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading) {
                ForEach(parts.indices,id:\.self) { index in Text(verbatim:parts[index]).font(.footnote).textSelection(.enabled) }
            }.padding()
        }.navigationTitle(name).task {
            guard let url = Bundle.main.url(forResource:name,withExtension:"txt",subdirectory:"Licenses"),
                  let text = try? String(contentsOf:url,encoding:.utf8) else { parts = ["文件不可用"]; return }
            parts = text.components(separatedBy:"\n\n")
        }
    }
}
