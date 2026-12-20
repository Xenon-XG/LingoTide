# LingoTide · 听澜

在 iPhone 上为中英会议生成双语字幕。可自动判断语言，也可锁定中文或英语。长句先显示可修订的草稿，点开定稿可以看原文、译文与需要复核的原因。SwiftUI 界面使用简体中文，工程和共享 Scheme 保留 `Tinglan` 名称。

## 在 Mac 上构建

准备 Xcode 26.2 或更新版本、iOS SDK、iPhone Simulator、Python 3 和 curl。部署目标从 iOS 17.0 开始。在仓库根目录执行以下命令。

```bash
python3 Scripts/bootstrap.py ios
shasum -a 256 -c RUNTIME.sha256
open Tinglan.xcodeproj
```

脚本从官方包中提取 ONNX Runtime 1.23.2 的设备和模拟器版本，依次核对安装包、XCFramework 和两个静态库的 SHA-256。选择 **Tinglan** Scheme。真机调试需在 `Local.xcconfig` 中配置可用的唯一 Bundle ID，并在 Xcode 中选择自己的开发团队。源码压缩包不能直接安装在 iPhone 上。

## 准备模型

模型包 1.0.0 共 13 个文件，合计 505,793,567 字节。请先阅读[模型来源与授权](Resources/Licenses/Sources.txt)及[各文件地址、大小和校验值](Resources/Models.json)。应用内可按需下载、补齐损坏项或删除本机副本。下载时 GitHub、Hugging Face 及其分发服务可以看到网络请求。也可以在电脑上准备文件夹。

```bash
python3 Scripts/models.py "$HOME/TinglanModels"
python3 Scripts/models.py "$HOME/TinglanModels" --verify
```

将该目录传到「文件 → 我的 iPhone」，选择「从文件夹导入」。导入保留源文件，建议至少预留 1 GB 供应用复制与校验。模型缺失或损坏时不能开始会议。转写、语言判断、翻译和声线分组都在本机运行，无云端回退和遥测。

## 开会与复核

1. 先征得参会者同意，再授权麦克风并打开「试麦与输入」。使用系统当前输入，或从可用端口中选择。试麦显示实际采样率、通道与电平。
2. 内建麦克风阵列不拆成多支独立麦克风。只有 USB 多声道或系统支持的[双路模式](https://developer.apple.com/documentation/avfaudio/avaudiosession/mode-swift.struct/dualroute)提供独立通道，路由映射正确且两边分别通过试音后，才可为两种语言绑定不同通道。内建麦与耳麦同时输入需 iOS 26.2 及适配硬件。只有一路时可自动判断或手动锁定语言。
3. 开始后等「收音中」再说话。可暂停、换字号、只看译文或查看待核项。中断、切换路由或离开前台会暂停，恢复前重新检查输入。
4. 结束后可以回看并清空。仅在内存中保留最近 600 条字幕，无持久历史、录音文件、语音播报或导出。发言编号只表示本场相近的声音，无法确认个人身份。抢话时可能漏掉一人，姓名、数字、时间和承诺须人工复核。

## 复现测试

先准备 iOS 运行库。第一条命令先做无签名设备构建，再在全新模拟器上安装应用、不带测试参数启动并截图，随后执行单元测试和六个界面流程。第二条在此基础上额外检查合成音频经过真实本地模型后显示的两个翻译方向。任选其一。

```bash
bash Scripts/xcode-check.sh
bash Scripts/xcode-check.sh "$HOME/TinglanModels"
```

脚本自动移除自己创建的模拟器，结果留在 `Verification/Xcode-*`。需要单独在 macOS 或 Linux x86_64 上跑核心逻辑时，可用 Swift 工具链执行 `python3 Scripts/bootstrap.py host` 和 `swift test --disable-swift-testing`。Linux 需安装 OpenSSL 开发包。

[GitHub Actions](https://github.com/Xenon-XG/LingoTide/actions/workflows/ios-validation.yml) 使用临时环境，将版本、经过筛选的诊断、测试汇总、首次启动和合成输入截图作为构建产物保留三天。模拟器中的权限、蓝牙、插拔和双路使用受控输入。实际收音、物理双麦、真机飞行模式、能耗、签名和安装均需另行验证。

## 合成测试音频与第三方归属

[room.wav](Verification/Fixtures/room.wav) 是三种合成声线演绎的虚构中英对话。用 Piper 声音合成后重采样到 16 kHz，裁切、调节增益并加入延迟回声与 16 dB 信噪比的底噪。没有收集真实会议、设备录音或随仓库分发合成模型权重。

- [超文](https://huggingface.co/rhasspy/piper-voices/tree/main/zh/zh_CN/chaowen/medium)的模型卡标注训练数据为 CC0。[LJ Speech](https://keithito.com/LJ-Speech-Dataset/) 的训练数据为公有领域。
- [LibriTTS-R](https://www.openslr.org/141/) 的 39 号合成声线来自 [Piper libritts_r](https://huggingface.co/rhasspy/piper-voices/tree/main/en/en_US/libritts_r/medium)。数据集采用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)，详见[三张模型卡](Verification/Fixtures/Credits)。
- [第三方许可及归属](Resources/Licenses)适用于对应的依赖、数据与模型。仓库不附带推理库二进制文件或模型权重。

## 许可证 / License

本仓库由 Xenon-XG 持有版权的原创应用源代码、测试代码、构建脚本及原创文档采用 [MITNC-1.0](LICENSE)（MIT + No Claude）。第三方代码、依赖、运行库、模型、模型权重、数据集、合成音频、字体及其相关资源仍适用各自原有的许可与归属声明；本许可证不重新授权任何第三方材料。请参阅 [Resources/Licenses](Resources/Licenses) 和 [Verification/Fixtures/Credits](Verification/Fixtures/Credits)。

本次许可自采用之日起适用，不撤销或限制此前已经依法授予的许可。
