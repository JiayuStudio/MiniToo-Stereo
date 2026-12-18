# Android 0.4.5 · Neo 蓝牙实测

**研究预览版，仍有已知 Bug。** StepX Neo 当前系统支持在两只 MiniToo 之间切换，双箱同步播放仍在研究。MIT 许可。使用原机蓝牙，手机独立工作，免 root。音箱使用原厂固件。

## 使用

1. 在配对页选定两只音箱，按机身位置分配 L 和 R，必要时点「写入小屏」。
2. 进入「本机播放」。有一路输出时，可切换手机系统媒体目的地。App 根据系统路由标识与已选音箱的地址匹配，遇到同名设备仍可区分。直接切换需要 Android 15 及以上且厂商提供可识别的路由。Android 14 起支持打开系统输出选择器。其他情况可用蓝牙设置。
3. 点「检查输出」可用静音轨复核。选择文件后请停留在播放页。只有一路时，App 对每个采样点取左右声道均值，送到所选单箱。其他音乐 App 与浏览器直接走手机系统输出。

## 本次测了什么

旧版路由查询用了空的功能列表。改为请求 `FEATURE_LIVE_AUDIO` 后，Neo 返回两只音箱和手机扬声器。系统会话显示可切换目标 2 个，可追加目标 0 个。新版通过前台页面调用 `transferTo()`，结合系统选中的路由和 `AudioManager` 输出核对切换结果。安装 0.4.5 后，从应用入口实测左箱 → 右箱 → 左箱，三次页面状态和静音音轨均匹配。测试覆盖路由与单箱混音算法，实际音乐听感及双箱声学同步待验。

独立音轨实验采用 Android 16，API 36。手机直接连接两只音箱。在原箱启动第一条 44.1 kHz 双声道静音轨，确认去向后保留它，切到另一只，再把第二条静音轨指定到新箱。预热 25 轮后，用 `AudioTrack.getRoutedDevices()` 连续读 100 次。两条音轨每次都指向新箱，独立路由 0 次。实验后切回首箱。这是同一次连接内的连续读数。原版 40 次静音轨读数单独保留。[本次数据](../data/neo-transfer.csv) · [原版数据](../data/neo-routes.csv)

| 字段 | 含义 |
| --- | --- |
| android_api | Android API 级别 |
| routes / selected | 可见路由数 / 系统选中数 |
| selectable / transferable | 可追加到当前会话的路由数 / 可切换的路由数 |
| a2dpAfter / selectableAfter | 切换后音乐输出数 / 可追加路由数 |
| samples / bothToNew / independent | 观察次数 / 两轨同到新箱次数 / 两轨各到原定目标次数 |

## 其他路径

- Android 16 公开的 `BluetoothSocketSettings.Builder` 在本机拒绝经典 L2CAP 类型和 AVDTP 使用的 PSM 25。`createInsecureL2capChannel` 走 BLE CoC，旧实验的失败只覆盖这类通道。[Android 蓝牙源码](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/android16-release/framework/java/android/bluetooth/BluetoothSocketSettings.java)
- 手机报告可发送 LE Audio 广播。两箱本次 GATT 发现各返回 2 项服务，均缺少 BASS、PACS、ASCS、CSIS 与 CAS。现有证据不足以确认两箱能接收广播并分声道。[Divoom 产品说明](https://divoom.com/products/minitoo)
- 两箱串口状态均为蓝牙模式，TF 卡状态均为 0。小屏回执确认图片传输。两箱版本均为 343011，主从转发能力待确认。系统媒体采集实验结束于路由切换阶段。当前 APK 将第三方播放器交给系统直接输出。
- 双箱方案需要手机持续提供两路可独立寻址的音乐输出，或由音箱接收一路立体声并在箱间分配左右声道。后续验收包含分声道信号、声学延时、持续播放漂移与重连校时。

## 音箱能否接收一路立体声，再自行分左右？

如果音箱能组成 TWS，Neo 只需把原始立体声交给主箱。由两只音箱协商左右角色、共同的播放时点和重连后的校时。这样手机系统音量和音乐 App 也能沿用同一条蓝牙连接。当前两箱的组队方式仍待确认。若后续手机将组队结果识别为单个输出，App 也要保留本地文件的左右声道，避免单声道混音丢失空间信息。

- 实物分两轮检查。Neo 直接查询两只音箱的低功耗蓝牙服务。回到 Mac 后，使用现有蓝牙连接查看经典蓝牙服务，并独立检查两个串口的模式应答。两端各自直连。[服务统计与方法](../data/README.md#speaker-services)
- 两箱均有两条名为 `JL_SPP` 的记录。端口 1 得到蓝牙模式回执。端口 10 在这轮观察窗口内没有相同回执。设备描述中的版本字段与厂商固件包编号需分别核实。实测还遇到设备主动发送的 `0xF7` 帧，查询程序只采信对应请求且校验正确的应答。
- 杰理 SDK 提供 TWS 状态查询，需要设备实现对应协议。本次经典蓝牙服务记录里，两箱均未匹配 `0xAE00`。标准串口是否实现 RCSP 仍待确认。[杰理 Android 蓝牙 SDK](https://github.com/Jieli-Tech/Android-JL_Bluetooth)
- Divoom 的 AstroToo 产品有对箱控制，接口属于机内处理器之间的串口。MiniToo 社区协议资料将相同编号归在收音机功能下。两种协议应按型号和通道查证。[AstroToo 源码](https://github.com/DivoomDevelop/AstroTooDevice/blob/78ea3e57268263f08765769996c9b53e15928691/src/app/include/divoom_btcore_uart_cmd.h) · [MiniToo 协议研究](https://github.com/Ded1nk/divoom-minitoo-unlocked/blob/6f094f3612d629780fd2063b9d2034fe2ca6548c/PROTOCOL.md)
- 社区曾在其他 MiniToo 上报告 BR28 芯片和 343 系列固件。该研究的整机恢复能力仍待验证。本批音箱已通过只读查询确认版本，具体芯片和恢复方案仍待核实。[社区硬件研究](https://github.com/bradleydwyer/divoom-minitoo-research/blob/21b4b9e35e7b58372d2197c3484c9a17a61844cd/README.md) · [固件说明](../NOTICE.md)

<a id="version-query"></a>
## 追加实测 · 343 系列固件

两只实物各查询两轮，4 次均返回 `343011`。第一轮在多项版本查询中识别到与 `0x37` 对应的应答。第二轮重新打开连接，先确认蓝牙模式，再单独发送 `37 00`，两只箱都复现了该版本。`37` 空载荷和 `37 01` 在此前的测试窗口内均未取得有效版本。控制端为 Mac，使用已有蓝牙连接，Neo 独立播放实验另行进行。[服务数据](../data/speaker-services.csv)

1. 选择 MiniToo 的标准 SPP 服务。实测 RFCOMM 端口为 1。模式为蓝牙时，向空闲的控制流发送 `01 04 00 37 00 3B 00 02`。
2. 按长度读取完整帧，验证尾字节与 16 位加法校验和，跳过主动上报的 `0xF7`。本次应答正文以 `04 37 55 01` 开头，随后 4 字节为小端无符号版本号。每次只读取一项，超时关闭本次串口。
3. 根据厂商客户端使用的分组方法，`343011` 整除 1000 得到 `343`。厂商两个公开目录的 `GetUpdateFileV3` 查询均返回成功，结果缺少 `FileId` 和候选版本。`Device/GetUpdateFileList` 返回 `343000`。仍需核实适配的固件来源、恢复方式和音箱间转发支持。[目录查询背景](https://github.com/psiberfunk/minitoo-toolbox-macos/blob/5b5246b27b00597e376a31fe92748b434b538e09/docs/local/dev-notes.md)

[Android 可用的串口读取示例](../Android/research/MiniTooVersion.java) 使用标准 Java 输入输出流。调用方持有已连接的音箱串口，在后台线程调用，并设置独立超时关闭串口以解除阻塞。示例独立于已发布 APK。用 JDK 17 可以运行离线回放，覆盖主动上报、分段读取、校验错误和截断应答。

```sh
java Android/research/MiniTooVersion.java
```

## 构建与复测

使用 JDK 17 或以上与 Android SDK 36，在仓库根目录执行以下命令。临时签名的 APK 请在独立测试设备上安装。签名更新按[构建说明](build.md)操作。

```sh
git clone --depth 1 --branch android-v0.4.5 https://github.com/JiayuStudio/MiniToo-Stereo.git
cd MiniToo-Stereo
bash Android/build.sh --debug
python3 scripts/check-data.py
```
