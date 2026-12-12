# 听澜 1.0.0 Beta 2 验证说明

## 使用范围

[Beta 1 基线](https://github.com/Xenon-XG/LingoTide/tree/0d70fb694229f16cae12eaf6f4d1da283eebdce7)保留。源码中的 App 版本是 1.0.0，构建号为 2。硬件验证尚未完成。安装、麦克风阵列、USB 输入、蓝牙、电话中断、飞行模式、锁机后的数据保护、能耗、内存压力和热降频都需用实体 iPhone 独立验收。

| 组合 | 转写 | 本地翻译 | 已做的端到端检查 |
| --- | --- | --- | --- |
| 中 ⇄ 英 | SenseVoice，中英自动或锁定 | 双向 OPUS-MT | 合成多声线、噪声、回声、双路、抢话与长会 |
| 日 ⇄ 英 | SenseVoice，日英自动或锁定 | 日译英 OPUS-MT，英译日 FuguMT | 双向单句、轮流发言、噪声回声、双通道串音 |
| 菲律宾语 ⇄ 英 | Tagalog 用 FastConformer CTC，英语用 SenseVoice。单路显式锁定或双路绑定 | 双向 OPUS-MT | 双向单句、暂停换向逻辑、模拟双路。混说容易漏关键信息，试用 |
| 中 ⇄ 菲 | 分别能转写 | 仅做过经英语中转的离线实验 | 未开放。高风险短句丢时间和数量 |
| 其他语种 | 部分模型可转写 | 未做成可用的语音到双语字幕组合 | 不出现在选择器中 |

[SenseVoice](https://github.com/FunAudioLLM/SenseVoice)的转写语言表不包含 Tagalog。[Whisper 的 tl](https://github.com/openai/whisper/blob/main/whisper/tokenizer.py)可做语音识别，但单模型不提供双向文字翻译。采用 [NCSpeech](https://huggingface.co/NCSpeech/stt_tl_fastconformer_hybrid_large) 的菲律宾语专用语音模型（CC BY 4.0）和 Helsinki 的[菲译英](https://huggingface.co/Helsinki-NLP/opus-mt-tl-en)、[英译菲](https://huggingface.co/Helsinki-NLP/opus-mt-en-tl)、[日译英](https://huggingface.co/Helsinki-NLP/opus-mt-ja-en)模型（Apache 2.0）。[FuguMT](https://huggingface.co/staka/fugumt-en-ja) 标为 CC BY-SA 4.0。转换者、量化方法、实际文件版本、其他许可证见[归属清单](../Resources/Licenses/Sources.txt)及[模型摘要](../Resources/Models.json)。模型权重不随源码、IPA 和 CI 测试产物发布。

**装载与成本。** 默认中英 13 个文件 505,793,567 字节，与 Beta 1 一致。日英独立 531,790,546 字节，菲英独立 663,913,128 字节。已有任意一组就能复用 274,461,662 字节语音文件。三个包合计 31 个文件 1,152,573,917 字节。每场只装载所选语言对和必要声学模型。以设备的实际可用内存为准，不能由权重体积推算最低 RAM 或电池续航。

## 会议留存与回听

- 收音前两项选择都关闭。开始、结束、放弃、保存、失败后重试分别有状态。开启留存后在 Application Support 内创建独立 UUID 目录。清单原子写入，定稿追加到 JSONL。启用原音时才创建 WAV。文件和目录设 [Complete 文件保护](https://developer.apple.com/documentation/foundation/fileprotectiontype/complete)，[尽力排除备份](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup)。草稿、目录和文件在写入前后分别标记，修复 WAV、检查点和原子替换后重新设置。isExcludedFromBackup 不能保证系统备份绝不包含这些数据。没有上传、导出、声纹库存储或自动恢复收音。
- 保存选择和麦克风同意每场重置。未提前选择字幕时，定稿先留在有容量上限的内存，结束时按明确选择写入。未提前开启录音就无法补录。保存时可取消任意一轨，删除整场时移除关联文件。应用没有做物理介质抹除保证。
- 录音取自被选中的实际输入，经重采样后、语音检测及增益处理前，16 kHz PCM16，原始声道数取决于开场选定的一路或两路。若暂停后输入数改变，单路文件将双路等权混为一路，双路文件将单路复制到两侧。字幕和音频共用录入帧时钟，试麦和暂停不计入。回听使用 [AVAudioPlayer.currentTime](https://developer.apple.com/documentation/avfaudio/avaudioplayer/currenttime)，遇[路由变化](https://developer.apple.com/documentation/avfaudio/responding-to-audio-route-changes)或系统中断需人工继续。
- 提交前核对长度、WAV 头和文件摘要。读取完成态的文件也核对 SHA-256，字幕与音轨可以分别报错。被杀进程留下的草稿只恢复可解析行或结构有效的 PCM，可能缺失末尾，带醒目提醒。无音频、缺口、损坏及已停止录音范围外的字幕不提供跳转。
- 空间门槛为录音 8 MiB，字幕 1 MiB，补存时另算待写入字节。音频每约 2 秒设检查点，写队列积压超过 4 秒或偏移不连续会停录并警告，防止后续音频被错误拼接。音频最长 12 小时，字幕上限 100,000 条或 32 MiB，未勾选时内存暂存另有约 30 MiB 预算。字幕与音频都有能力边界，长会请检查剩余空间并及时分场。
- 独立进程验收用合成中文「大家早上好」和英语「Please send the new report by Friday.」，中间暂停 1.6 秒，模拟从 16 kHz 内建输入换到 48 kHz USB 的第二路。结束后保存并强制终止写进程。新进程重开后保存了 94,208 帧，定位 0 和 40,960 帧（2.56 秒）切片重跑模型，两句原文分别一致。另存的 605 条定稿重开后首尾都在，验证完执行级联删除。另有单元测试分别走会前启用和会后补存，同样保留 605 条，实时窗口只有 600 条。长字幕测试用生成的定稿事件，不等同于 605 次真实发言识别。

### 保留历史的升级方式

保留原安装，使用原来的签名应用标识（同一签名团队和 Bundle ID），在原应用上覆盖更新。不要为重新签名删除 App。卸载会一同删除本地历史、原音和模型。换团队或标识不能保证继承原容器。模拟器测试在同源码构建 2 上先保存有两句双语字幕的合成原音，重新编译仅修改版本号的诊断构建 3，再使用 simctl install 覆盖。核对前后清单、字幕和原音摘要、全部 31 个模型文件，再以无合成输入参数的正常入口查看和回听。该测试仅针对模拟器，不能验证 iPhone 上真实重签或跨团队更新。交付给用户的是构建 2。

## 可复现的主机测试

先在 macOS 或 Linux x86_64 准备 Swift 和主机版推理库。Linux 需要 OpenSSL 开发包。以下命令在仓库根目录运行。获取依赖和准备模型需要网络，之后可断网执行。

```bash
python3 Scripts/bootstrap.py host
python3 Scripts/models.py "$HOME/TinglanModels" --pair all
python3 Scripts/models.py "$HOME/TinglanModels" --pair all --verify
swift test --disable-swift-testing
swift build -c release
python3 Scripts/check-history.py "$HOME/TinglanModels"
python3 Scripts/check-pairs.py "$HOME/TinglanModels"
.build/release/MeetingReplay --timed Resources/Models.json "$HOME/TinglanModels" /tmp/room-result.json Verification/Fixtures/room.wav
.build/release/MeetingReplay --pair ja-en --timed Resources/Models.json "$HOME/TinglanModels" /tmp/ja-result.json Verification/Fixtures/japanese.wav
.build/release/MeetingReplay --pair tl-en --lock tl --timed Resources/Models.json "$HOME/TinglanModels" /tmp/tl-result.json Verification/Fixtures/tagalog.wav
```

在有 libseccomp.so.2 的 Linux x86_64 上，下面的包装器仅限制子进程，不改系统网络设置。它禁止本次本地检查依赖的 IP 套接字，不能替代实体设备飞行模式、抓包或全面网络审计。

```bash
python3 Scripts/offline-linux.py swift test --disable-swift-testing
python3 Scripts/offline-linux.py python3 Scripts/check-history.py "$HOME/TinglanModels"
python3 Scripts/offline-linux.py python3 Scripts/check-pairs.py "$HOME/TinglanModels"
```

主机为 Linux x86_64，AMD EPYC 9V74，Swift 6.2.4，ONNX Runtime 1.23.2 CPU。在本次运行里，测试子进程用 seccomp 禁止创建 IPv4、IPv6 socket，并在启动前验证两种请求均返回 EPERM。未声称关闭了 iPhone 网络。主机与模拟器不是手机性能测试。Xcode 复现、无签名包校验和安装要求见[项目说明](../README.md)。模拟器只送入合成音频，调试入口在 Release 中排除。

### 多语短句与噪声

1. 仓库自带的[合成片段](Fixtures/Credits/Mei.card)验证日英自动、菲英两个锁定方向，以及双路各有 3.5% 对侧泄漏的定向测试。按原文、译文关键词、方向、通道、无残留草稿和定稿数量断言。日英单路 2 条、双路 2 条，菲语单路 2 条、英语单路 1 条、菲英双路 3 条，全部通过。**菲语的合成近似读法只用于连通性检查。**
2. 附加本地测试使用 10 句日语合成会议短句，按下文 CER 规则 113 字符发生 1 次编辑（三和 3）。20 句 [MMS Tagalog](https://huggingface.co/facebook/mms-tts-tgl) 合成音频，119 个词发生 13 次编辑。另用 [Piper Filipino](https://huggingface.co/IhorShevchuk/piper-voice-tl-filipino) 合成 12 句，66 个词发生 12 次编辑。非商业实验声音及其输出未提交。英译日、英译菲各另测 7 句英语，均有译文，出现 plan 被听成 plane、total 被听成 toll 进而误译的情况。日英与菲英各用 5+5 轮交替发言，18 dB 噪声、105 毫秒回声及模拟双通道串音，分别按预期给出 10 个方向。串音与回声场景未经真实声学测量。
3. 转写的降噪和分段沿用原会议管线。中英另测 17 个合成场景，覆盖底噪、回声、多声线、抢话、混说、串音、错误绑定、镜像输入、8/48 kHz 和连续长句。两组额外 20 轮的关键词检查各命中 38/40。双人完全同声的用例只得到一个合并结果。重复 60 轮、累计 1,875.96 秒的加速回放得到 734 条，实时保留 600 条并移出 134 条。附加试验只给统计，完整素材不分发。

### 计时与内存

主机按原速喂入音频。中英计时以合成语句参考边界为准。日英和菲英使用分段器给出的起止位置，起点包含预卷，终点含尾部处理。计时不含首次加载。不同参考边界不能横向排名。

| 条件 | 首次双语草稿中位数 | 分段结束至译文定稿 | 进程峰值 RSS |
| --- | ---: | ---: | ---: |
| 中英，另组 16 轮噪声回声 | 0.973 秒 | 中位 0.669 秒，P95 0.813 秒 | 996 MiB |
| 日英，10 轮单路噪声回声 | 1.168 秒 | 中位 0.608 秒，最大 0.896 秒 | 1,036 MiB |
| 日英，10 轮双路 | 1.184 秒 | 中位 0.576 秒，最大 0.864 秒 | 1,049 MiB |
| 菲英，10 轮双路 | 1.072 秒 | 中位 0.544 秒，最大 0.672 秒 | 1,157 MiB |

进程 RSS 含运行库、模型、CLI 与推理缓冲。上述计时来自候选版本，后续改动了菲律宾语译前标点与复核提示。日英首次加载样例 4.75 秒，菲英 4.14 秒。未以此估算 iPhone 帧率、发热或电量。

### 公开语料与误差口径

使用 Google 发布的 [FLEURS](https://huggingface.co/datasets/google/fleurs/tree/70bb2e84b976b7e960aa89f1c648e09c59f894dd) 开发集（Conneau 等，[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)）。仅本地转换为 16 kHz 单声道 PCM16，逐个文件按固定源语言通过完整分段、识别和翻译流程。按文件拼接各定稿原文，空结果照计删除。菲律宾语 WER 按小写 ASCII 字母数字词并去直撇号，日语 CER 按 NFKC、小写、去标点和空格，保留字母数字。与模型卡的分词、正规化或测试集不可直接比较。开发集为朗读语料，部分重复文本由不同人朗读。

| 语言 | 全部文件 | 时长 | 编辑数 / 参考单位 | 转写错误率 | 每个定稿均有非空译文的文件 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 菲律宾语 fil_ph | 418 | 7,113.42 秒 | 1,038 / 10,671 词 | WER 9.73% | 418 |
| 日语 ja_jp | 266 | 3,389.52 秒 | 1,344 / 12,820 字符 | CER 10.48% | 266 |

**非空译文计数只检查流程连通，不能当作译文准确率。** 两组都未发生通道验证拦截或整段无定稿。加速回放推理时间合计分别为 806.555 和 486.408 秒，不含模型校验、加载、音频转码。两套模型首次加载分别为 3.892 和 4.823 秒，整次测试峰值 RSS 约为 1,077 和 942 MiB。

短句对照选取时长大于 3 秒且不超过 6.9 秒、5 至 14 个空格分隔词的全部菲语文件。13 段共 78.78 秒、169 个词。专用 CTC 单独解码 9 个词编辑，完整应用管线 11 个（6.51%）。同批 whisper.cpp CPU，三线程，Q5_1，语言锁 tl，单束，base 320 个编辑（含重复插入），small 71 个（42.01%）。small 自动语种也为 71 个，三束四线程版本 79 个。该小样本只是选型参照。实际采用的专用识别增加约 174.6 MB，保留原英语识别，避免在英菲混合时错误自动换向。

若要复测完整公开开发集，请先安装 ffmpeg。下载仅在这一步显式发生，脚本校验四份摘要并在临时目录中转换，完成后仅输出汇总。原始数据需要约 546 MB，另需推理库、模型、临时 PCM 和处理时间。

```bash
data="$(mktemp -d)"
base="https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data"
curl -fL "$base/fil_ph/dev.tsv" -o "$data/fil-dev.tsv"
curl -fL "$base/fil_ph/audio/dev.tar.gz" -o "$data/fil-dev.tar.gz"
curl -fL "$base/ja_jp/dev.tsv" -o "$data/ja-dev.tsv"
curl -fL "$base/ja_jp/audio/dev.tar.gz" -o "$data/ja-dev.tar.gz"
python3 Scripts/evaluate-public.py fil "$data" "$HOME/TinglanModels" --short
python3 Scripts/evaluate-public.py fil "$data" "$HOME/TinglanModels"
python3 Scripts/evaluate-public.py ja "$data" "$HOME/TinglanModels"
```

### 多语翻译对照与额外内存检查

采用同一个公开开发集的英语、日语和菲律宾语版本。三者共用 135 个句子 ID，每种语言的每句取文件名排序第一的录音，四个方向都保留 135 句。输入参考原句时调用应用翻译器。输入语音时锁定源语言，执行真实分段、转写和翻译，将同一文件中的定稿译文按顺序拼接。两种情况都与语料自带的对应目标语言参考句比较。

| 方向 | 直接翻译原句 chrF2 | 语音到译文 chrF2 | 每条定稿有译文的音频 |
| --- | ---: | ---: | ---: |
| 日语译英语 | 50.378 | 42.756 | 135 / 135 |
| 英语译日语 | 34.024 | 27.985 | 135 / 135 |
| 菲律宾语译英语 | 60.590 | 50.613 | 135 / 135 |
| 英语译菲律宾语 | 62.331 | 56.452 | 135 / 135 |

[SacreBLEU](https://github.com/mjpost/sacrebleu) 2.5.1，chrF2 使用一个参考译文，小写，忽略空格，1 至 6 字符片段，β 为 2。分数越高表示字符片段越接近参考，**不代表翻译正确率**。分数不能直接跨目标语言排名，也不能据此验证数字、术语和否定。输入音频还引入了听写、断句及标点的差异。朗读数据与现场会议差距很大。

在上一步的同一 shell 里保留下载好的 `data` 和 `base`，使用 Linux x86_64、SwiftPM debug 测试模块、release 命令行工具和 ffmpeg，另外下载同版本英语开发集。推理只在本地进行。独立评分工具不编入 iPhone App。

```bash
curl -fL "$base/en_us/dev.tsv" -o "$data/en-dev.tsv"
curl -fL "$base/en_us/audio/dev.tar.gz" -o "$data/en-dev.tar.gz"
python3 -m venv "$data/score"
"$data/score/bin/python" -m pip install 'sacrebleu==2.5.1'
swift test --disable-swift-testing
swift build -c release
swiftc -O -I .build/debug/Modules -I Native/include Scripts/compare-text.swift \
  .build/debug/TinglanCore.build/*.swift.o .build/debug/CTinglan.build/*.o \
  -L Vendor/Host/lib -Xlinker -rpath -Xlinker "$PWD/Vendor/Host/lib" \
  -lonnxruntime -lstdc++ -lcrypto -o "$data/compare-text"
python3 Scripts/offline-linux.py "$data/score/bin/python" Scripts/compare-public.py \
  . "$data" "$HOME/TinglanModels" --text-tool "$data/compare-text"
```

另有四项主机测试使用应用的会议控制器及对每场录音的独立选择。单路的菲英先录菲律宾语，模拟系统中断，明确锁定英语后再恢复，日英为自动判断。另两项按语种绑定反向排列的模拟输入通道，加入 3.5% 串音。四项均核对了定稿、目标语言、回听位置和删除。双路另比较已保存左右声道的相对能量。实体双麦仍待验收。

- 切换模型的专门测试里，开始加载菲英后取消，350 毫秒后另开日英。修正前两套原生初始化重叠，修正后只有一套。同一主机两次的 RSS 峰值分别约 1,474 和 1,496 MiB，不能由此推断降低了峰值。取消立即停止试麦，下一场会等待之前的加载退出。
- 单个进程连续测试菲英、日英共八场，结束一秒后八次均确认推理栈、语音识别器和翻译器的弱引用已清除。整个 Linux 进程峰值 3,039 MiB，第八场结束约 2,135 MiB。在最后执行仅供诊断的 glibc 内存回收后约 289 MiB。仅将测试进程 glibc 分配区限制为 1 个再跑八场，峰值约 1,270 MiB。该系统行为与 iOS 不同，App 不包含这些诊断调用。真机连续换语种和内存压力需要重点复核。
- 分别从空目录、已有中英的目录，通过与 App 共用的 Swift 模型管理器按需下载，实际完成 31 和 18 个文件请求并按固定大小及 SHA-256 核对。另在禁用 IP 套接字后导入三组，模拟同样大小的坏文件，单独修复后逐组删除，通过共用文件保留和最终清理检查。主机的 Foundation 网络实现与 iOS 有差异。

### 需要回听核对的错误

- 同一句合成指令混用菲律宾语和英语。把准确文字直接交给菲译英，A12 和 6:30 得以保留，两个否定词有对应输出，但“禁止放行”的动作被误译，150 被破坏，15 得以保留。用两种合成声线拼接发音后，锁菲语时 A12 不完整，禁止放行的否定丢失，6:30 有时被分成碎片，150 保留但 15 变成 50。锁英语也会丢批号、否定和时间关系。拼接实验不代表自然连续的 Taglish。应用提示只能发现部分风险。
- 纯菲语中也有“报告”变成“账户”、六点半变成六点等错误。补星期大小写和问号只处理翻译输入，保留原始字幕。中菲以英语中转的 12 条中文与 16 条菲语文本试验出现 6:30 变成 6: 和数量失真。两套完整推理栈一起装载的保守试验峰值约 1,758 MiB，包含重复语音模型。没有开放这种组合。
- 其他候选中，M2M100 418M 的 Python CPU 试验英译菲每条中位约 2.31 秒，进程峰值约 1.67 GiB。另一个英日模型在数字例句中把 150 译成 100。因此只提供表中三组选择。以上均为实验结果，不代表各模型在所有领域或设备上的表现。
