# 精拾 2.0.1

精拾为课程、讲座和会议提供本地录音、中英实时字幕、重要信息提醒和课后整理。先选音源、课程、语言和关注项，再开始。识别结果随录音更新，点名、扫码和签到优先提醒，课堂知识点安静标记。总结由用户手动触发。

## 直接使用

**[下载精拾 v2.0.1](https://github.com/misaka15135/Jingshi/releases/tag/v2.0.1)**　·　[使用指南](发布/使用说明.md)　·　[分平台验收与实测](docs/里程碑验收.md)　·　[下载校验值](https://github.com/misaka15135/Jingshi/releases/download/v2.0.1/SHA256SUMS.txt)

| 平台 | 入口 | 本轮交付 |
| --- | --- | --- |
| Windows x64 | [完整免安装包](https://github.com/misaka15135/Jingshi/releases/download/v2.0.1/Jingshi-Windows-x64-2.0.1.zip) | 电脑声音、麦克风、导入文件、托盘、精校和导出。换电脑请完整解压。 |
| Android 64 位 | [签名 APK](https://github.com/misaka15135/Jingshi/releases/download/v2.0.1/Jingshi-Android-2.0.1.apk) · [安装和自测](发布/Android/安装说明.txt) | 麦克风、支持捕捉的系统声音、导入和通知。Android 15 模拟器实测，真机待测。 |
| M 系列 Mac | [Apple 构建包](https://github.com/misaka15135/Jingshi/releases/download/v2.0.1/Jingshi-Apple-M4-2.0.1.zip) · [操作说明](发布/Apple/先读我.txt) | 先运行「检查环境.command」，再运行「启动Mac.command」。 |
| iPhone | 与 Mac 共用构建包 | 在 Mac 上运行「准备iPhone.command」，再用自己的 Xcode 签名。支持麦克风及导入。 |

Apple 两端只完成了工程与资源的静态检查，需要在 Mac 上编译和真机验证。Windows 包未使用商业发布者证书，Android 采用本地发布密钥签名。校验值可用于核对传输是否完整。

![精拾 Windows 新建会话](发布/指南/win201-home.png)

## 第一次试用

1. 在首页选「试用 32 秒」。系统播放合成双语课程，不打开麦克风。回顾上周签到只做标记，接下来应识别当前签到、补报的签到码 7319、点名、考点、交报告期限。结束后点「演示报告」查看本机表现。
2. 线上课选电脑或系统声音，线下课用麦克风。只在获准时录音，先用音量条和实时原文确认收到了声音。手机需要允许通知才能在切走后收到系统提示。受保护的应用可能不允许采集。
3. 输入课程名或会议主题，选主要语言，填写姓名。勾选关注项，可另填关键词。中文课程里夹有技术词时，优先试「中文」并关联本节 PPTX。配置术语只帮助识别，主动提醒取决于关注项。
4. 按提醒中的「立即查看上下文」回到触发处，确认后手动关闭。可暂停或手动标记。临时字幕可能在后续音频到达时修订。点击「回到实时」可继续跟随。
5. 结束后点击时间回听。设备负载高、连续中英文或数字较多时，建议手动「离线精校」。初稿和精校稿可切换，共用录音，原始提醒保留。两版小结分别保存。需要时再点生成总结。
6. 从历史检索课程名或转写原文。可导出文字、只附重点原声或再附整场录音。原文、摘要、课程名和字幕可能含身份信息。删除记录前请先备份，独立导出文件需要自行管理。

## 保存与模型

- Windows 默认保存在 `%LOCALAPPDATA%\Jingshi\会话`。可从历史页打开文件夹，在设置中选按天清理。手动删除应在会话结束后进行，然后刷新历史。其他端存放在应用本机资料库中，可用系统分享导出 ZIP。
- 本轮所有包都带 [SenseVoiceSmall](https://huggingface.co/FunAudioLLM/SenseVoiceSmall) 本地量化模型、词表和特征参数，数据来源及许可见 [模型说明](clients/assets/asr/NOTICE.txt)。默认本地流程无需 API。若 Windows 以前配置了云服务，设置会被保留，离线使用前检查一次。
- Windows 的本地实时识别可优先使用 SenseVoice。已有本地 Whisper 时，快速整理和指定英语等场景可继续使用 Whisper。未另装 Whisper 的发布包可用内置模型完成这些任务。`evaluate.py --builtin` 可隔离本机已有模型进行复测。
- 术语增强在本地模型给出的逐帧候选分数上工作，需要声音支持。姓名在开启点名时可参与本地解码，原文仍可能有同音错误。数字不按课件内容替换。实时字幕更看重提醒时限，离线精校可以利用更长的上下文。
- Windows 的本地或云端大语言模型均为选配。默认支持依据原文摘录生成总结，未随包捆绑生成式大模型。Android 和 Apple 工程采用本地处理。启用 Windows 云端语音服务会发送音频，启用云端文本服务会发送相应转写、关注设置和上下文。

## 从源码运行

Git 仓库只保存源码、词表、合成演示与资源校验清单。**从 GitHub 克隆后，先在项目根目录执行以下命令**，用 Python 3.11 或更高版本从 v2.0.1 的 Apple ZIP 恢复各平台共用的模型及 Apple 推理库。该包也包含 Windows 所需的同一份模型。脚本会验证压缩包及每项资源的 SHA-256，保留已有文件。

```sh
# 已登录 GitHub CLI 且有此仓库的访问权限
python tools/restore_assets.py
# 或者手动下载 Apple 构建包，再传入文件路径
python tools/restore_assets.py Jingshi-Apple-M4-2.0.1.zip
```

安装上方 Windows 版或 Android 版时无需执行此步骤。

Windows 开发目录可双击 `启动精拾.vbs` 或在此目录执行以下命令。另一台电脑可使用 Python 3.11 或更高版本，通过 `setup.ps1` 配置依赖。跨端工程见 [clients 使用说明](clients/README.md)。

```powershell
.\.venv\Scripts\python.exe app.py
.\.venv\Scripts\python.exe -m unittest discover
```

离线包自测不查询个人会话或录音设备。测试在独立临时目录处理合成样例，约需一分钟。使用 `精拾.exe --self-test <报告文件路径>` 可生成自测报告，请指定新的文件名。

[需求基线](精拾-需求文档.md)　·　[规格基线](精拾-规格文档.md)　·　[里程碑设计](docs/里程碑设计.md)　·　[本版实测](docs/里程碑验收.md)

## Windows 可选模型服务

- 本地语音使用 sherpa-onnx 或 faster-whisper。选用云端时，配置兼容 `/audio/transcriptions` 的地址与模型，当前接口使用 `verbose_json`，例如 OpenAI 的 `whisper-1`。失败时回到本地模型。[语音转写接口](https://developers.openai.com/api/reference/resources/audio/subresources/transcriptions/methods/create/)
- 本地判别规则随程序运行。可用 GGUF 模型与 `llama-server.exe` 补充判别或生成总结，本机自动发现旧项目的 Qwen2.5 权重和运行时。勾选本地文本增强后，模型与实时规则并行工作。
- 云端文本服务连接兼容 `/chat/completions` 的接口。配置模型名并设置对应的密钥环境变量，在开启该变量的终端启动应用。判别响应支持 JSON 对象模式。[文本接口](https://platform.openai.com/docs/api-reference/chat/create)
- 电脑声音模式使用默认 WASAPI 回环设备。会话中切换音频输出设备时，结束当前会话并重新开始。[PyAudioWPatch](https://github.com/s0d3s/PyAudioWPatch)

## 历次实验与可复现样例

下列材料保留早期实验配置。当前版本以[里程碑验收](docs/里程碑验收.md)为准。

真实课堂录音、课件及含课堂原文的调试记录保留在本机。仓库中提供合成样例与[逐段测量数据](docs/里程碑测量数据.json)。

双语合成样例覆盖回顾签到、开始签到、重复催促、补报签到码、跨句点名、考试重点与提交期限。可以在界面直接导入 `验收样例\双语课堂.mp4`，也可以从项目目录运行自动验收。

```powershell
.\.venv\Scripts\python.exe evaluate.py .\验收样例\双语课堂.mp4 .\验收样例\双语课堂.json --builtin --out .\验收样例\快速总结结果.json --strict
.\.venv\Scripts\python.exe evaluate.py .\验收样例\双语课堂.mp4 .\验收样例\双语课堂.json --mode simulate --builtin --out .\验收样例\模拟参会结果.json --strict
```

脚本直接运行桌面应用的处理流程，使用独立的临时目录和本地模型。快速总结检查转写、事件时间和片段边界。模拟参会额外读取播放器时钟，在 Qt 首次绘制对应提醒时记录时刻。报告内的时延以标注的线索时刻为起点。加上 `--visible` 可在桌面看实际窗口和弹窗。加上 `--strict` 时，发生漏报、误报、提醒未达时限或无法测时时返回失败。中英文转写误差按汉字、英文单词和连续数字的编辑距离计算。

要换真实视频，可复制标注 JSON 后填写 `utterances[].text` 和 `events[]`。事件需要 `label`、`behavior` 和 `cue`，行为值为 `alert`（首次提醒）、`update`（补充变化后重新提醒）或 `mark`（只标记），`cue` 用秒表示足够判断的线索位置。可选填 `start` 和 `end` 核对片段边界。运行 `make_demo.py <新目录>` 可用本机 Windows 中英文朗读语音重新生成样例。

合成样例用于回归测试。真实课程视频用来验收嘈杂声、连续发言、实际口音、中英混讲、课程术语和机器性能。

## 课堂知识点

开始前勾选「标记课堂知识点（不弹窗）」。也可以点「关联 PPTX 课件」选取本地文件，选中后自动勾选。需要取消时取消勾选即可。快速总结、模拟参会和电脑声音共用这项设置。

系统依据相邻转写识别概念解释、对比、例题与类比、推导步骤、原理与结论、老师强调和分项讲解。点击卡片上的「上下文」核对原文，录制结束后可回听。知识点只标记，签到等紧急提醒仍独立处理。导出的各段文件夹中另有「知识点.txt」。总结仍需手动生成。

课件检索在本机完成，只读幻灯片中的文字和表格，无法识别纯图片内的公式。「相关课件」是内容相近的候选页，可能与播放画面不同。课件匹配不会替换转写。

## 中英文混合课堂转写

在「新建会话」选择主要语言，选择课程或直接输入主题。语音识别、计算机视觉、系统分析与设计、习近平新时代中国特色社会主义思想概论有内置词表。可手动补充术语，也可选择「关联 PPTX 课件」。鼠标悬停在术语提示上可查看完整候选列表。清空课程、补充术语并移除课件即可恢复标准实时解码。取消「标记课堂知识点」仅关闭卡片，已关联的课件仍可用于识别。

本地课堂模型可用于中文、自动语言和英语。具体入口会依本机 Whisper 设置选择。文件名、幻灯片标题、正文中的术语和小型双语词表会提供候选。在模型本身给出的逐帧分数上重选中文词和英文子词，数字不参与替换。勾选签到、扫码时也会考虑相应的行动短语。不会把课件传给云端，不会等待第二次转写。本地 Whisper 使用精简提示词，云端转写不附加自动生成的词表。

旧环境可在项目目录执行 .\setup.ps1 补齐依赖。术语解码初始化失败将回退到标准课堂识别。会话 session.json 的 contextual_asr 表示本次是否启用。

## 复核交付文件

在包含发布目录的本地工程运行下列命令，可只读核对三份发布文件的 SHA-256、Windows 程序与压缩包的一致性、Apple 启动文件权限和 Android 包中两种架构的推理库。脚本也检查内置模型、指南链接和三次行动提醒的片段范围。需要 Python 3.11 或以上版本。该脚本不启动精拾，不读取个人会话。

```powershell
.\.venv\Scripts\python.exe .\tools\verify_release.py
```

- [发布文件核对](tools/verify_release.py) · [打包脚本](tools/package_release.py) · [Android 构建脚本](tools/build_android.ps1)
- [逐段结果](docs/里程碑测量数据.json) · [Windows 自检](docs/Windows离线自检.json) · [Android 客户端截图](发布/指南/Android演示报告.png)
- [原始需求](精拾-需求文档.md)和[规格文档](精拾-规格文档.md)末尾有 2.0.1 增补。私有签名、第三方课程录音和课程课件不应随工程公开分发。
