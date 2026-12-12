# LingoTide · 听澜

iPhone 离线会议双语字幕，简体中文界面。当前分支是 **1.0.0 Beta 2（构建 2）**。默认中英，另可选择日英或菲英。可为每场会议独立选择保存字幕和录音。转写、分段、语种判断、翻译和匿名声线分组都在手机上完成。没有云端回退、遥测、会议上传或语音播报。

## 第一次用

1. **iOS 17.0 及以上**。预发布提供未签名的设备 arm64 IPA。安装前需用自己的 Apple 开发签名和匹配的描述文件重新签名。也可以在 Mac 上用 Xcode 构建。**升级请用同一签名应用标识（原团队和 Bundle ID）直接覆盖更新。不要为重签先卸载，卸载会删除本地会议、录音和模型。** 若签名工具要求更换标识或卸载，先保留旧安装。未在实体设备验证重签覆盖。
2. 在首页点顶部语言卡，选择会议语言，再点「准备离线模型」。只有主动确认模型下载才会对外请求文件。GitHub、Hugging Face 和相关分发服务可以看到下载请求。也可从「文件」导入已准备好的本机文件夹。校验失败会阻止开会，可只补缺失、损坏的文件。会前请先用飞行模式试一次。
3. 先取得与会者同意。打开「本次保存」选择要保留的内容。**保存字幕、录制原音均默认关闭，每场重选**。开启录音会要求重新确认同意。允许麦克风权限并试麦，看到「收音中」再说话。试麦与暂停期间不录音。
4. 会议中可暂停、换字号、切换原译文和查看复核提示。虚线为可能变化的草稿。中断、切换设备或离开前台会暂停，需要手动恢复。输入改变后要重新试麦。
5. 结束后选「存入历史」，可命名、勾选保留内容并「保存到本机」。选「不保存本次」并确认将移除本场草稿。即使会前没选保存字幕，会后也可从内存保存定稿。原音无法补录。
6. 首页「会议历史」可跨启动查看、搜索双语、筛选待核、调整字号。录过音的会议可播放、暂停、拖动或前后跳十秒。点可回听的字幕从对应原音位置播放。耳机断开或退到后台会暂停。右上角垃圾桶可删除整场，包括关联音频。历史不依赖模型或麦克风权限。

## 可选语言与模型

| 会议语言 | 单路收音 | 首次独立准备 | 已有中英时再增加 |
| --- | --- | ---: | ---: |
| 中英 zh-en | 自动判断或锁定 | 505.8 MB | 0 |
| 日英 ja-en | 自动判断或锁定 | 531.8 MB | 257.3 MB |
| 菲律宾语（Tagalog）与英语 tl-en，试用 | 指定发言语言，暂停后可换向 | 663.9 MB | 389.5 MB |

各包双向翻译，共用 5 份语音文件。全部准备约 1.153 GB，按十进制计。切换语言本身不会下载文件，同时只装载当前语言对。删除当前离线包时，其他语言使用的共用文件和历史会保留。详见[文件、来源与固定摘要](Resources/Models.json)、[依赖与许可](Resources/Licenses/Sources.txt)及[实测与边界](Verification/Beta2.md)。

- 菲英的单路输入需要指定语言。**Taglish 混说易漏掉否定、批号、时间及数量**。提示只能复核模型识别出的文本。生产指令、用量、价格、日期、姓名和承诺请回听并向发言者确认。未开放中文与日语、菲律宾语互译。
- 内建阵列不能拆成独立麦克风。只有 USB 多声道或系统支持的[双路模式](https://developer.apple.com/documentation/avfaudio/avaudiosession/mode-swift.struct/dualroute)提供独立输入、路由映射验证成功且两边各自试音通过，才开放两种语言分开绑定。内建麦与耳麦同时输入需 iOS 26.2 和适配硬件。发言编号只表示本场相近的声音，无法确认身份。抢话时可能漏人漏词。
- 录音为所选输入的 16 kHz、16 位 PCM，单路约 115 MB/小时，双路约 230 MB/小时，上限 12 小时。录音状态在收音时可见。授权内容写入受 iOS 文件保护的本机草稿。应用不上传或做云同步，草稿与历史均设置排除备份标记。iOS 尽力遵守此标记，无法保证系统备份一定不包含该数据。意外退出可能留有不完整的草稿。空间不足、文件丢失或损坏时，请留意部分保留提示。未录到的内容不能回听。
- 实时窗口保留最近 600 条。历史单独收集定稿，上限 10 万条或约 32 MiB，先达到哪项以哪项为准。若仅在内存中暂存，异常退出或系统回收会丢失未保存文字。

## 在 Mac 上构建

准备 Xcode 26.2 或更新版本、iPhone Simulator、Python 3 和 curl。在仓库根目录执行以下命令。

```bash
python3 Scripts/bootstrap.py ios
shasum -a 256 -c RUNTIME.sha256
open Tinglan.xcodeproj
```

脚本提取并校验 ONNX Runtime 1.23.2 设备与模拟器静态库。选 **Tinglan** Scheme。在 `Local.xcconfig` 配置可用的唯一 Bundle ID，在 Xcode 的 Signing & Capabilities 选择自己的开发团队。要独立打包未签名测试 IPA，可执行 `python3 Packaging/iphone.py build /tmp/LingoTide-output`，输出目录需为空。

## 电脑上准备离线模型

```bash
python3 Scripts/models.py "$HOME/TinglanModels"
python3 Scripts/models.py "$HOME/TinglanModels" --verify
# 可选，按需执行。若只想用一种语言对，可直接执行相应行
python3 Scripts/models.py "$HOME/TinglanModels" --pair ja-en
python3 Scripts/models.py "$HOME/TinglanModels" --pair tl-en
```

将文件夹复制到「文件 → 我的 iPhone」，先切换至对应语言，在「离线模型」中「从文件夹导入」。导入会保留原文件，请为复制、校验和会议原音留足空间。

## 复现测试

准备 iOS 运行库后，以下两种方式选一种。第一种包括无签名设备构建、模拟器编译、全新安装、普通启动、XCTest 及界面测试。第二种额外用真实模型检查六个翻译方向和会议历史。

```bash
bash Scripts/xcode-check.sh

python3 Scripts/models.py "$HOME/TinglanModels" --pair all
bash Scripts/xcode-check.sh "$HOME/TinglanModels"
```

脚本仅移除自己创建的模拟器，结果保留在 `Verification/Xcode-*`。[GitHub Actions](https://github.com/Xenon-XG/LingoTide/actions/workflows/ios-validation.yml) 留存版本、筛选后的诊断、测试汇总、正常启动和合成输入截图三天。真实设备的麦克风、蓝牙、双路、飞行模式、功耗、签名安装仍需独立验证。其他离线测试命令见[验证记录](Verification/Beta2.md)。

## 合成测试音频与第三方归属

[room.wav](Verification/Fixtures/room.wav) 是三种合成声线演绎的虚构中英对话。用 Piper 声音合成后重采样到 16 kHz，裁切、调节增益并加入延迟回声与 16 dB 信噪比的底噪。没有收集真实会议、设备录音或随仓库分发合成模型权重。

- [超文](https://huggingface.co/rhasspy/piper-voices/tree/main/zh/zh_CN/chaowen/medium)的模型卡标注训练数据为 CC0。[LJ Speech](https://keithito.com/LJ-Speech-Dataset/) 的训练数据为公有领域。
- [LibriTTS-R](https://www.openslr.org/141/) 的 39 号合成声线来自 [Piper libritts_r](https://huggingface.co/rhasspy/piper-voices/tree/main/en/en_US/libritts_r/medium)。数据集采用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)，详见[三张模型卡](Verification/Fixtures/Credits)。
- [第三方许可及归属](Resources/Licenses)适用于对应的依赖、数据与模型。仓库不附带推理库二进制文件或模型权重。

- [日英与菲语测试片段](Verification/Fixtures/Credits/Mei.card)使用 MMDAgent Project Team 的 HTS Voice Mei（[CC BY 3.0](https://creativecommons.org/licenses/by/3.0/)），含合成、调整语速、重采样与拼接。菲语片段是近似读音，只用来验证应用链路。开发集音频、其他实验用合成语音和测试模型均不随仓库或应用分发。
