# 精拾 2.0.1 跨端工程

`lib/main.dart` 是入口。Android、macOS、iOS 共享 Flutter 界面、离线转写、时间轴、课程规则和本机资料库。Windows 桌面程序在上层目录。分发包内只带内置合成演示。

## 运行条件

从 GitHub 克隆源码后，在仓库根目录按[资源恢复说明](../README.md#从源码运行)执行 `python tools/restore_assets.py`。下载的 Apple 压缩包已包含这些资源。

本次使用 Flutter 3.50.4、Java 21、Android compile SDK 37、Build Tools 37.0.0。APK 仅含 arm64-v8a 和 x86_64。所需大文件在 `assets/asr`、`ios/Frameworks` 和 `macos/Frameworks`。使用 `ASSETS.sha256` 校验后再构建。语音识别来自 [SenseVoiceSmall](https://huggingface.co/FunAudioLLM/SenseVoiceSmall) 的量化版本，转换包与模型授权见 `assets/asr/NOTICE.txt`。Apple 平台额外使用 [Microsoft.ML.OnnxRuntime 1.23.2](https://www.nuget.org/packages/Microsoft.ML.OnnxRuntime/1.23.2)，通知文件在 `third_party/onnxruntime`。

### Android

Windows 上的 Gradle 构建目录采用英文路径。上层 `tools/build_android.ps1` 会复制必要文件到独立目录，核对校验和，生成新 APK，检查签名、应用标识、权限和对齐。脚本不安装、不覆盖发布目录。

```powershell
# 在项目根目录运行
.\tools\build_android.ps1 -DebugPackage
# 使用此机已有签名密钥构建正式包
.\tools\build_android.ps1
```

本机默认用个人目录下的 JingshiDev 工具链。可通过 `-SdkRoot` 指向另一套相同布局的工具链。密钥目录由 `JINGSHI_SIGNING_DIR` 或 `-SigningDirectory` 指定，内含私有的 `jingshi.p12` 和 `key.pass`。用同一签名与应用 ID 才能覆盖升级。请自行保管，勿提交、上传或混入安装包。没有正式密钥时，可独立安装带 .qa 后缀的调试版本。

在本地 Flutter 工程目录也可直接执行这些命令。

```sh
flutter pub get --enforce-lockfile
dart analyze lib test integration_test tool
flutter test test
flutter test integration_test/device_test.dart -d <设备编号>
flutter build apk --release --target-platform android-arm64,android-x64 -t lib/main.dart
```

`integration_test/device_test.dart` 使用临时资料库。仅在自己的测试设备上运行。性能测试入口 `tool/latency.dart` 限制在单独的 .bench 测试应用，不能用于发版。正式构建须移除 JINGSHI_BENCH。APK 不含 ADB 脚本或私有评测录音。

### Apple 芯片 Mac 与 iPhone

阅读 [先读我](先读我.txt)。运行环境检查，再按目标执行 `启动Mac.command` 或 `准备iPhone.command`。需在 Mac 上完成 Xcode 编译。iOS 还要在自己的开发团队下签名。Mac 端的系统声音入口只接收音频。iPhone 入口使用麦克风或用户导入的文件。

## 代码入口

- `lib/core/recognizer.dart` 在独立 isolate 中从本地 WAV 读取选段，优先启用带候选术语的解码器。
- `lib/core/streaming.dart` 管理音频窗口、自适应回看、未定稿分词对齐和快速导入。提醒与总结独立。
- `lib/core/rules.dart` 与 `study.dart` 分开处理需要行动的事件和安静标记的知识点。
- `lib/core/store.dart` 管理日志、意外中断、清理策略、SRT 和三种导出范围。
- `lib/core/revision.dart` 在手动精校时保留初稿及提醒证据。两版总结分开，音频只保存一份。
- `android/app/src/main`、`ios/Runner`、`macos/Runner` 负责权限、录音与媒体转换等原生能力。
