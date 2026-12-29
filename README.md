# 精拾 Jingshi

**听课时看实时字幕，轮到你回答时收到提醒，课后点一句话就能回听原声。**

精拾是一款面向课堂、讲座和会议的离线语音助手。你可以自己选哪些话值得打断手头的事，哪些只需留到课后看。它能识别中英混讲，按课程名和 PPTX 课件提示专业术语，也能从已有录播中整理重点。

[下载 v2.0.1](https://github.com/misaka15135/Jingshi/releases/tag/v2.0.1) · [32 秒试用](#32-秒试用) · [开始上课](#开始上课) · [常见问题](#常见问题) · [从源码运行](#从源码运行) · [反馈问题](https://github.com/misaka15135/Jingshi/issues/new)

## 下载与安装

**Windows 和 Android 已带离线模型。** 下载对应的 ZIP 或 APK 即可，无需账号、API 密钥或 Python 环境。Release 页底部的 `Source code` 供开发者使用。

| 设备 | 下载 v2.0.1 | 如何启动 |
| --- | --- | --- |
| Windows x64 | **[免安装 ZIP · 310 MiB](https://github.com/misaka15135/Jingshi/releases/download/v2.0.1/Jingshi-Windows-x64-2.0.1.zip)** | 完整解压，保留同目录的 `_internal` 文件夹，双击 `精拾.exe`。[使用说明](发布/Windows/精拾/使用说明.txt) |
| Android 7 及以上，64 位 | **[签名 APK · 333 MiB](https://github.com/misaka15135/Jingshi/releases/download/v2.0.1/Jingshi-Android-2.0.1.apk)** | 建议预留 1.5 GB 空间。在文件管理器打开 APK，按系统提示安装。[安装与自测](发布/Android/安装说明.txt) |
| Apple 芯片 Mac / iPhone | **[Xcode 构建包 · 190 MiB](https://github.com/misaka15135/Jingshi/releases/download/v2.0.1/Jingshi-Apple-M4-2.0.1.zip)** | 在 Mac 上初始化 Xcode，解压后运行「检查环境.command」，再选「启动Mac.command」或「准备iPhone.command」。[构建与签名](发布/Apple/先读我.txt) |

Windows 版未使用商业发布者证书。Android 版支持 arm64-v8a、x86_64，已在 Android 15 模拟器验证，ARM 真机待测。**Apple 端目前只提供工程，尚未完成编译和真机验证**，iPhone 需要自行签名。

<details>
<summary>如何检查文件是否下载完整？</summary>

下载 [SHA256SUMS.txt](https://github.com/misaka15135/Jingshi/releases/download/v2.0.1/SHA256SUMS.txt)，在下载目录运行对应命令。Windows 可把文件名换成 APK 的文件名。

```powershell
Get-FileHash .\Jingshi-Windows-x64-2.0.1.zip -Algorithm SHA256
```

在 Mac 终端运行以下命令。

```sh
shasum -a 256 Jingshi-Apple-M4-2.0.1.zip
```

核对同名文件的 64 位十六进制值，忽略大小写。如果不一致，请重新下载。无需关闭系统安全保护。

</details>

## 32 秒试用

打开精拾，点击 **「试用 32 秒」**。按提示播放一段合成的中英双语课堂，无需开启麦克风。也可以先[试听演示音频](发布/指南/双语课堂.wav)。

| 演示里老师说的话 | 你会看到什么 |
| --- | --- |
| “上周很多人忘了签到。” | 只做标记，这句回顾不会打断你。 |
| “同学们现在打开学习通签到。” | 出现签到提醒，显示识别原文。点击「立即查看上下文」能看到前几句。 |
| “签到码是七三一九。” | 提醒补上 **7319**。确认后手动关闭，转写会继续。 |

接下来还有点名、英文考试提示和报告截止时间。结束后点 **「演示报告」**，检查本机是否识别到这 5 次提醒。精拾只做提示，签到和回答问题都由你自己完成。

| ① 选择关注项 | ② 实时提醒 | ③ 点原文回听 |
| :---: | :---: | :---: |
| <img src="发布/指南/setup-390.png" width="240" alt="选择课程、语言、姓名和关注事项"> | <img src="发布/指南/alert-390.png" width="240" alt="签到提醒显示 7319 和查看上下文入口"> | <img src="发布/指南/review-390.png" width="240" alt="在时间轴中定位签到原文和对应录音"> |

## 开始上课

**先选音源。** 请在获得许可后录制。开始后观察音量条和实时原文，确认能收到老师的声音。

| 场景 | 选哪个模式 | 使用提示 |
| --- | --- | --- |
| 电脑或手机上听网课 | 电脑声音 / 系统声音 | Windows 录默认播放设备，也会录到其他应用的声音，不混入麦克风。Android 10 起可采集允许录制的应用声音。iPhone 版不支持其他应用的内部声音。 |
| 教室、讲座或线下会议 | 麦克风 | 授予录音权限，尽量靠近发言人。在手机上切到后台前，请允许通知。 |
| 已有录音或视频，想快速找到重点 | 导入文件 → 快速总结 | 快速转写并标出重点。需要文字总结时再点击生成。 |
| 想用一段录播检验提醒 | 导入文件 → 模拟参会 | 按播放进度触发提醒，适合测试自己的课程。 |

**再设置课程。** 例如听「语音识别」课时，中文讲解夹杂英文术语，可以选中文为主，关联本节 PPTX，再补充 `CTC`、`HuBERT` 等词。术语帮助模型听清原话。想在提到某个词时收到提醒，请把它填在「补充关注」里。

![Windows 新建会话界面，展示默认音源、课程术语和关注项](发布/指南/win201-home.png)

1. **上课前**勾选签到、扫码、点名回答等关注项。要识别老师叫你，填上姓名或昵称。勾选「标记课堂知识点」可以静默记录概念、例题和结论。
2. **上课中**点击「开始聆听」，可切换应用。提醒出现时先看标签和原文，点「立即查看上下文」回到触发位置，看完点「回到实时」。也可以手动标记想回听的地方。
3. **下课后**在历史里打开本次会话，点时间回听。遇到连续数字或中英混讲，可先点「离线精校」，再对比初稿。按需生成整场总结或片段小结，导出时可选只要文字、附重点原声或附整场录音。

## 常见问题

**能完全离线使用吗？**

录音、实时转写、提醒、精校和摘录式总结都能在本机完成。总结需要手动触发。Windows 还可选配本地大模型或云服务。云端语音会发送音频，云端文本会发送转写和相关上下文。已有用户请在「模型与存储设置」检查上次保存的选项。

**有声音却没有字幕，或切到后台收不到提醒？**

Windows 切换耳机或扬声器后，请结束本次会话，确认默认播放设备后重新开始。Android 上受保护的播放器可能不允许采集。若字幕正常但没有通知，请检查通知权限、专注模式、录音服务和省电设置。

**录音存在哪里？**

Windows 默认保存在 `%LOCALAPPDATA%\Jingshi\会话`，可从历史页打开文件夹。手机端保存在应用资料库。录音每小时约占 115 MB，可在设置中选择清理周期。独立导出的文件需另外管理，卸载前请备份。即使只导出文字，也请先核对姓名和课堂内容。

**提醒会漏掉吗？**

会。背景噪声、同音姓名、连续数字和设备负载都会影响结果。8 段既有录课复测中，Windows 与 Android 模拟器都检出了 3 次行动提醒，其余 5 段没有额外行动提醒。样本有限，重要时间和数字请回听确认。[实测方法与局限](docs/里程碑验收.md) · [逐段数据](docs/里程碑测量数据.json)

遇到问题可以[提交 Issue](https://github.com/misaka15135/Jingshi/issues/new)，附上设备型号、系统版本、精拾版本、复现步骤和内置演示报告即可。请勿上传私人课堂录音、姓名、密码或 API 密钥。

## 从源码运行

Windows 开发环境需要 Git 和 Python 3.11 或更高版本。在 PowerShell 中执行以下命令。跨端构建请看 [Flutter 工程说明](clients/README.md)。

```powershell
git clone https://github.com/misaka15135/Jingshi.git
cd Jingshi
.\setup.ps1
```

语音模型和 Apple 原生库随 Release 提供。下载上方 **Apple 构建包**，将 ZIP 原样放在仓库根目录。Windows 也使用其中的同一份模型。如果已登录 GitHub CLI，可直接运行 `python tools/restore_assets.py` 自动下载并恢复资源，随后启动 `app.py`。

```powershell
.\.venv\Scripts\python.exe tools/restore_assets.py Jingshi-Apple-M4-2.0.1.zip
.\.venv\Scripts\python.exe app.py
```

恢复脚本会验证压缩包和各项资源的 SHA-256。更多细节见[开发与复测](docs/开发与复测.md)、[架构设计](docs/里程碑设计.md)、[需求文档](精拾-需求文档.md)和[规格文档](精拾-规格文档.md)。

离线识别使用 FunAudioLLM / 阿里巴巴的 [SenseVoiceSmall](https://huggingface.co/FunAudioLLM/SenseVoiceSmall)，量化模型由 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models) 提供。详见[模型来源与许可](clients/assets/asr/NOTICE.txt)和 [ONNX Runtime 第三方声明](clients/third_party/onnxruntime/ThirdPartyNotices.txt)。
