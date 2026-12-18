# 构建与复测

Android 0.4.5 的源码标签为 `android-v0.4.5`。本版使用构建号 20。下文的 v0.3.0 下载和复测记录对应原始预览版。新版参见[Android 0.4.5](android-0.4.5.md)。

[返回项目](../README.md) · [开发过程](development.md) · [实验数据](../data/README.md)

## 下载与完整性

把各版本的文件放在各自目录，校验清单均为 `SHA256SUMS.txt`。下载同版清单中的全部文件后，可执行下方命令。只下载一个包时，用 `shasum -a 256 文件名` 与清单中的同名项对照。

- Android 0.4.5 · build 20，APK 和源码压缩包。[下载与校验](https://github.com/JiayuStudio/MiniToo-Stereo/releases/tag/android-v0.4.5)
- macOS 0.3.0 · build 14，DMG 和历史 Android 0.3.0 APK。[下载与校验](https://github.com/JiayuStudio/MiniToo-Stereo/releases/tag/v0.3.0)

```sh
shasum -a 256 -c SHA256SUMS.txt
```

Mac 下载包为 arm64，使用本地临时签名，未经 Apple 公证。macOS 可能阻止首次打开。请自行核对来源与校验值，也可以从源码构建。Android 包使用项目测试证书。签名材料未公开。两端的应用标识为 `studio.jiayu.minitoo.stereopair`。

## 获取对应源码

```sh
git clone --depth 1 --branch android-v0.4.5 https://github.com/JiayuStudio/MiniToo-Stereo.git
cd MiniToo-Stereo
```

### macOS

只复测原始发布时，将上面的标签换为 `v0.3.0`。

需包含 macOS 14.2 或更新 SDK 的独立 Command Line Tools、Python 3 和系统打包工具。部署目标为 macOS 14.0。使用已有图标无需安装额外 Python 库。仅在重新绘制图标时需要 Pillow。

```sh
./Tests/check.sh
./scripts/fetch-zstd.sh
./build.sh
```

第一步用模拟设备和合成音频测试通道路由、音量、配对、时钟、测量和重连。第二步获取 [Zstandard 1.5.7](https://github.com/facebook/zstd/releases/tag/v1.5.7)，解压前校验 SHA-256。已准备源码时可省略下载，把 `ZSTD_SOURCE_DIR` 设为源码根目录绝对路径。下载脚本不会覆盖已有目录。

构建时还会解码并验证左右频谱帧、字母和分包。输出为 `build/MiniToo 双箱立体声 0.3.0.app` 和 `dist/MiniToo 双箱立体声 0.3.0.dmg`。脚本不安装 App，也不会切换系统输出。

```sh
codesign --verify --strict "build/MiniToo 双箱立体声 0.3.0.app"
hdiutil verify "dist/MiniToo 双箱立体声 0.3.0.dmg"
```

### Android

使用 JDK 17 或更新版本、Python 3、Android SDK Platform 36 与 Build Tools 36.0.0。设置 `ANDROID_HOME` 或 `ANDROID_SDK_ROOT`。编译使用 Java 17 语言级别。最低 API 29，目标 API 36。仅第一条离线测试无需 Android SDK。请在仓库根目录运行，脚本会检查两端共用的小屏数据。

```sh
bash Android/build.sh --test
bash Android/build.sh --debug
```

第二条命令按清单版本输出 APK。切换到 `android-v0.4.5` 标签后，输出为 `Android/dist/MiniTooStereo-0.4.5.apk`。每次使用新建的临时密钥，不能覆盖安装由其他密钥签名的同名 App。需要持续更新时，运行 `bash Android/build.sh --unsigned` 获取对齐后的未签名 APK，使用自己保管的固定密钥签名。

## 发布验证

| 项目 | 已检查 | 仍需更多验证 |
| --- | --- | --- |
| Mac | 独立目录编译、离线回归、DMG 校验、只读挂载、应用签名及文件逐项比对 | 公开包改为手动打开 GitHub 发布页。实物测量来自使用相同音频核心的本机 0.3.0，未在另一台 Mac 上全新安装或长期听审 |
| Android 0.4.5 | 通过 5 套离线测试。源码重建的 7 项程序与资源和签名 APK 逐项一致。Neo 安装包的 SHA-256 与发布包相同，三次单箱静音路由确认通过 | 双箱独立播放、校时与音乐听感待验 |
| Android 0.3.0 | 从公开源码重建未签名包，七个程序与资源成员解压后与实机测试包逐字节相同。已验证 APK 签名和对齐 | StepX Neo 仅有一个可指定的音乐输出，未做双箱出声及麦克风测量 |

编译时间、签名和磁盘映像元数据会变化，重新构建的整个安装文件未必得到同一个散列值。

## 实物测试建议

1. 先记下当前输出设备与音量。一次由一台主机连接两箱，保持相同音源、摆位和低音量。
2. 区分「已配对」「小屏已确认」「音乐输出已分开」。逐侧试听，记录哪只箱发声和屏幕上的字母。系统只开放一路时，到此停止。
3. Mac 直出可在「音频 MIDI 设置」查看两个成员、四个通道与首选立体声映射。记录初始时差、补偿侧和复测时差，重连后再测。移动麦克风或音箱会改变读数。
4. 调音量或静音时分别记录左右端点和实际听感。比较系统音量模式与直出时使用同一段完整音乐，保留中断、未听见或未改善的结果。
5. 结束后切回原输出。需要报告问题时只提交去掉蓝牙地址和个人路径的结果。
