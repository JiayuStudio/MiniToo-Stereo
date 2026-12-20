# MiniToo 双箱立体声

[StepX Neo 研究所](https://github.com/JiayuStudio/stepx-neo-lab/blob/main/sections/stepx-neo.md) · **Mac 0.3.0 · Android 0.4.5 · 研究预览版，仍有已知 Bug** · [MIT](LICENSE)

在 Mac 的声音菜单选一次「MiniToo 双箱立体声 蓝牙」，就能用音乐 App 和浏览器播放。两只 STEPX MiniToo 分别接收左、右声道，机身小屏显示各自的字母。

![两只 MiniToo 摆在 MacBook 两侧，左箱显示 L，右箱显示 R](docs/photos/pair.jpg)

**[下载 Mac 版 DMG](https://github.com/JiayuStudio/MiniToo-Stereo/releases/download/v0.3.0/MiniToo-Stereo-0.3.0-macOS.dmg)**　·　**[下载 Android 实验版 APK](https://github.com/JiayuStudio/MiniToo-Stereo/releases/download/android-v0.4.5/MiniToo-0.4.5.apk)**　·　[Mac 校验值](https://github.com/JiayuStudio/MiniToo-Stereo/releases/download/v0.3.0/SHA256SUMS.txt)　·　[Android 说明与校验值](https://github.com/JiayuStudio/MiniToo-Stereo/releases/tag/android-v0.4.5)

| 平台 | 本版能做什么 | 测试前须知 |
| --- | --- | --- |
| Mac · Apple 芯片 · macOS 14 起 | 蓝牙选箱、系统立体声输出、音量联动、自动校时、L/R 和频谱 | 临时签名，未经 Apple 公证。系统音量模式与频谱需 14.2 或更新版本 |
| StepX Neo · Android 16 实测 | 配对、写入 L/R、切换系统音乐输出。提供本地文件单箱播放，听感待验 | **这台 Neo 暂时不能双箱播放。** 测试时两条音轨都去了同一个音乐输出 |
| 其他 Android · 10 起 | 可测试本机蓝牙路由。一路时合并声道，两路时先验证实际输出 | 尚无双路播放通过的机型记录。APK 使用项目测试签名 |

两端各自直连音箱，不需要另一台电脑或手机转发。**无需 root，无需给音箱刷固件。** 本版只开放蓝牙入口。

## 哪只是左箱

| L · 左声道 | R · 右声道 |
| :---: | :---: |
| ![左箱的机身小屏显示 L](docs/photos/left.jpg) | ![右箱的机身小屏显示 R](docs/photos/right.jpg) |

三张均为实机照片。配对时先看字母确定位置，放反了可以在 App 里交换。小屏通过蓝牙控制通道接收画面，音乐另走 A2DP。两屏都亮时，仍需检查音乐输出。

## Mac 日常播放

1. 打开 DMG，把 App 拖到「应用程序」。首次使用点「配对音箱」，允许蓝牙访问。用「亮屏识别」区分同名音箱，选好左、右后点「使用双箱」。
2. 在系统声音菜单或「音频 MIDI 设置」中选「MiniToo 双箱立体声 蓝牙」。保持 App 运行，在音乐 App 或浏览器里正常播放。
3. 开启「自动校时」后，切换输出、重连或唤醒可能听见短促扫频。Mac 内置麦克风测量两边声音的到达时间，App 给先到的一侧加延迟并复测。静音时会等待。测量音频仅在内存处理。
4. 直出时用「双箱总音量」，窗口在前台时也可按 ⌘↓、⌘↑、⌘0。需要在控制中心调节时，先自行安装 [BlackHole 2ch](https://github.com/ExistentialAudio/BlackHole)，再点「启用系统音量」并允许系统音频采集。**直出自动校时与系统音量是两种模式**，直出不需要虚拟声卡。
5. 想看音乐频谱就点「开启小屏频谱」，允许采集系统音频。停止后恢复 L、R。关闭窗口可以让自动校时留在后台，⌘Q 退出。

## Android 独立测试

允许「附近的设备」，在「手机蓝牙配对」中搜索或选择已配对音箱。Android 10 和 11 扫描蓝牙时还可能需要位置权限。在系统弹窗确认配对，给两只箱分别选左、右。切换主机之前，先让上一个播放器释放两只音箱。

在「本机播放」里查看当前音箱。Neo 上可点「切换系统输出到右箱 R」或左箱 L，选择会影响手机的系统媒体输出。播放本地文件时，App 把左右声道合并送往当前音箱。其他播放器由手机系统直接播放。

手机提供两路独立蓝牙音乐输出时，App 先用静音轨检查实际去向，再分配左右声道。麦克风仅用于可选的双路校时。Neo 此次测得独立输出 0/100。详见[安卓实验与实测数据](docs/android-0.4.5.md)。

## 还存在哪些问题

- **重连后可能重新出现时差。** 同一套 Mac 和音箱在 0.3.0 的初次重试后测得 0.89 ms。切回 Mac 后首轮最小值为 1.80 ms，再请求校时并复测得到 0.74 ms。数值只对应当时的麦克风位置，长时间漂移和其他座位仍待测。
- **音量数值相同，听感仍可能偏左。** 两箱摆位、蓝牙缓冲和机身响应都要单独排查。暂未给所有设备套用固定增益。
- **同名选箱和断连恢复仍需更多实机测试。** macOS 首次要求系统确认时，配对窗口可能短暂无响应。Android 设备可同时连接两只音箱，也可能只能切换播放。
- **USB 合放曾有杂声和断续。** 保留开发记录与回归用例，当前版本不提供 USB 模式。

## 研究资料

- [从 0.1.0 到 0.3.0 的开发过程与踩坑记录](docs/development.md)涵盖四通道聚合、单边音量、对表、声学校准和 Neo 路由。
- [实验数据与字段说明](data/README.md)保留八份 CSV，区分听辨、实机读数与合成测试。公开数据省去了设备地址、配对信息和环境录音。
- [构建、验证与复测](docs/build.md) · [Mac 源码](Sources) · [Android 源码](Android) · [固件与第三方说明](NOTICE.md)

遇到问题可在 [Issues](https://github.com/JiayuStudio/MiniToo-Stereo/issues) 留下系统版本、工作模式、重现步骤和实际结果。请遮住设备地址、账号及定位信息。

© 2026 JIAYU STUDIO · 项目原创建作采用 [MIT 许可](LICENSE)。独立研究项目，产品名称和商标归各自权利人所有。

## 后续版本许可 / License for future releases

自下一正式版本起，JIAYU STUDIO 拥有且有权授权的原创部分，默认采用 [MIT + NO CLAUDE License（MITNC-1.0）](https://github.com/the-shop/mitnc/blob/main/LICENSE)。实际适用范围以各版本随附的许可文件和权利声明为准。此前已发布版本的许可不变，第三方材料继续适用各自的许可。本公告本身不改变当前版本的许可。

Starting with the next formal release, original material that JIAYU STUDIO owns and is authorized to license will default to [MITNC-1.0](https://github.com/the-shop/mitnc/blob/main/LICENSE). The license and notices shipped with each release define its scope. Prior releases and third-party material retain their existing licenses. This notice does not relicense the current version.
