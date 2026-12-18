# 固件、来源与许可

[返回项目](README.md)

## 音箱固件

Mac 0.3.0 和 Android 0.4.5 使用 MiniToo 原有的蓝牙音乐输出和小屏控制通道。Mac 在主机上分声道和校时，Android 在本机检查输出路由。连接、亮屏、发送时间和频谱都不要求改写音箱固件。

**本版没有刷机步骤，也不提供固件包。** 本次测试没有确认两箱之间存在可用的音频中继接口，也没有验证与这批实物匹配的可编程固件和恢复包。没有证据表明刷写通用固件能解决 Neo 只给一路音乐输出的问题。请勿把 DMG、APK 或小屏画面数据当作音箱固件。

## 原创内容与外部依赖

- 本项目的原创代码、说明、照片与公开实验数据采用 [MIT 许可](LICENSE)。硬件商标与第三方软件权利归各自权利人。本项目由 JIAYU STUDIO 独立开发。
- macOS 版使用 [Zstandard 1.5.7](https://github.com/facebook/zstd/tree/v1.5.7) 压缩画面，按 [BSD 3-Clause](LICENSES/Zstandard-BSD-3-Clause.txt) 分发。App 内的 Resources 目录附有完整的许可与版权声明。解码仅用于构建时的离线测试。
- [BlackHole 2ch](https://github.com/ExistentialAudio/BlackHole) 是系统音量模式需要用户另行安装的虚拟音频设备。安装包没有捆绑该驱动。
- 小屏画面传输和机身时钟格式参考 [MiniToo Toolbox 的协议记录](https://github.com/psiberfunk/minitoo-toolbox-macos/blob/5b5246b27b00597e376a31fe92748b434b538e09/PROTOCOL.md)、其上游 [divoom-minitoo-osx](https://github.com/alvinunreal/divoom-minitoo-osx) 及 [MiniToo 社区研究](https://github.com/bugzmanov/divoom-minitoo/blob/27c6fb4c1fa8807e5d8053fc3920427768390832/FINDINGS.md)。时钟测试采用公开协议示例。两端独立实现传输，使用本项目的 L/R 图案。
- Android 路由研究可对照 [AudioRouting](https://developer.android.com/reference/android/media/AudioRouting) 和 [Android 多设备音频路由](https://source.android.com/docs/core/audio/combined-audio-routing)。本项目以测试设备返回的实际路由为依据。
