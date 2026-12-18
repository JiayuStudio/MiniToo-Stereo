# MiniToo 双箱测试数据字典

八张表按观察方法拆分。在仓库根目录运行 `python3 scripts/check-data.py` 可[复算关键结果](../scripts/check-data.py)。阅读背景和限制可回到[开发过程与实测](../docs/development.md)。

| 数据表 | 行数 | 一行代表什么 |
| --- | ---: | --- |
| [listening.csv](listening.csv) | 16 | 一种试听条件与听辨结果 |
| [mac-controls.csv](mac-controls.csv) | 56 | 一项数字信号或控制属性读数 |
| [mac-acoustic.csv](mac-acoustic.csv) | 23 | 一轮 Mac 实物声学测量，包括被拒绝的轮次 |
| [mac-calibration.csv](mac-calibration.csv) | 19 | 一次提交、测量、恢复或阶段汇总 |
| [synthetic.csv](synthetic.csv) | 19 | 一个 Mac 合成场景或一组 Neo 合成测试 |
| [neo-routes.csv](neo-routes.csv) | 1 | 一次 Neo 真机连接期间的路由检查汇总 |
| [neo-transfer.csv](neo-transfer.csv) | 1 | Neo 切换目标后保留原音轨的测试汇总，见[方法及字段](../docs/android-0.4.5.md) |
| [speaker-services.csv](speaker-services.csv) | 1 | 两只音箱的服务发现与只读应答汇总 |

## 共同约定

- UTF-8，英文逗号分隔，首行为字段名，句点表示小数点。`version` 是记录该试验的版本阶段，按文本读取。后续版保留的前一阶段听辨按实际试验阶段归类。
- 空字段表示没有记录、不适用或未得到有效结果。数值 0 表示测得或明确设为零。计算差值与均值前要筛选事件类型及有效状态。
- `l` 与 `r` 分别表示左与右。带方向的差值统一为右侧到达时刻减左侧到达时刻，正值表示右侧较晚。无符号残差只记录大小。
- `s`、`ms`、`Hz` 分别表示秒、毫秒、赫兹。PCM 一帧包含同一采样时刻各通道的样本，帧数换算毫秒用 `帧数 × 1000 / 采样率`。显示精度沿用各次记录，不表示仪器的不确定度。
- 数据为选取的历史对照，试验条件和观察窗口各不相同。表与表之间没有逐行配对关系，不宜合并计算成功率。表中不含可识别设备的信息或音频内容。

## [listening.csv](listening.csv)　听辨

`transport` 为 `usb` 有线或 `bt` 蓝牙。`scenario` 标记对照条件。`observation` 是听辨摘要。“未听到”保留为反馈，不推断端点是否输出零样本。

| 字段 | 口径 |
| --- | --- |
| `clip_s` | 参考片段总时长。早期单箱两段按约 6 秒记 |
| `active_per_side_s` | 每侧有效信号时长，约数 |
| `source_peak_dbfs` | 参考片段数字峰值，单位 dBFS，0 dBFS 为数字满量程。没有换算声压级 |
| `trim_l_db` | 专门对左声道施加的数字增益，单位 dB，负值为衰减。完整拨弦复用同一源文件，峰值列描述补偿前的素材 |

`lr_short` 和 `individual_prompt` 是早期左右短音与分别直出的提示音。`music` 和 `swap_static` 对比修正映射前后。`single_l/r` 是单箱，`pair_normal` 是双箱常规播放，`pair_both_channels` 给每只箱的两个通道都送信号，`pair_independent` 绕过聚合同时直出，`pair_direct` 为蓝牙聚合直出。

`lower_volume` 是系统调低音量。`lr_short_high/low` 是先左后右的两个音量档。`full_direct`、`full_linked` 和 `full_static` 分别为完整拨弦直出、音量联动和固定屏幕字母的补偿对照。

## [mac-controls.csv](mac-controls.csv)　数字输出与控制属性

长表使用 `version + scenario + metric` 定位一项读数。`value` 是数值，`unit` 是单位。`_l`、`_r` 后缀区分端点。相同场景的多行来自同一项测试，不能按行数计算试验次数。

| `scenario` | `metric` 与单位 |
| --- | --- |
| `bt_left_test`、`bt_right_test` | `active_l/r` 为逐侧播放时数字路径的有效样本个数，单位 `sample` |
| `usb_rebound` | 重新绑定 USB 成员后，`rate` 为采样率，`channels` 为输出通道数，`channel` 为通道单位。一次 `matched` 要求聚合配置回读符合预期 |
| `gain_100`、`gain_50`、`gain_25`、`muted` | 数字后缀是虚拟端点滑块百分比。`system_gain` 为推子增益 dB，`peak_l/r` 为线性峰值，单位 `FS`，1 代表数字满量程。静音时没有有限增益值 |
| `step_high`、`step_low`、`muted_step_1` 至 `muted_step_5` | `target` 为设定百分比，`readback_l/r` 为实物端点回读，`percent` 范围 0–100。后五步均保持静音。`source_pitch`、`stream_pitch_l/r` 是源和输出流的音高频率，单位 Hz |
| `direct_muted` | `matched_steps` 是静音时回读符合目标的操作数，单位 `step` |
| `direct` | 双箱直连控制。`matched` 要求同一次轮询中两端音量与静音位均一致 |
| `direct_level`、`direct_mute` | 电平、静音或解除静音操作的两端写入间隔。`min_gap`、`max_gap` 为最小和最大值，`mismatch_gap` 为出现不一致读数时对应的写入间隔，单位 ms |

`duration_approx` 为近似观察时长，`readbacks` 和 `matched` 分别为总轮询数和满足该场景条件的轮询数，单位 `poll`。所有控制读数与数字样本均未测量空气中的响度或到达时间。

## [mac-acoustic.csv](mac-acoustic.csv)　带方向的实物声学测量

`series` 和 `trial` 组成表内索引，序号在每组内从 1 开始。`sweep` 为补偿变化对照，`buffer` 为缓冲变化跟踪，`review` 为写时后的独立复核，`reopen` 为重开聚合，`followup` 为下一版复核。五组均使用蓝牙聚合。

| 字段 | 口径 |
| --- | --- |
| `rate_hz` | 输出聚合采样率，非麦克风采样率 |
| `extra_l_frames`、`extra_r_frames` | 本轮测量前左右聚合成员的输出附加延迟，单位帧 |
| `device_l_frames`、`device_r_frames` | 左右物理端点报告的输出延迟属性，单位帧，不能直接代表空气中的总时延 |
| `pairs` | 估计器报告的峰对数，出现三对仍可能因波动过大被拒绝 |
| `spread_ms` | 本轮各对相对时差的最大值减最小值，有峰对且有数值时保留 |
| `confidence` | 算法输出的无量纲评分，范围 0–1，不能解释为概率 |
| `delta_ms` | 通过估计的带方向到达时差，单位 ms |
| `status` | `ok` 有效 19 轮，`weak` 信号弱或缺峰 2 轮，`unstable` 不稳定 2 轮。无效轮次的时差、评分留空 |

复核示例可取 `series=sweep` 的第 5、6、7 轮。三次 `extra_l_frames` 都是 248，`delta_ms` 的极差为 `2.433 − (−0.901) = 3.334`。这个量描述三轮之间的变化，与每行的 `spread_ms` 不同。

## [mac-calibration.csv](mac-calibration.csv)　校准事件

`run` 是表内的试验分组，`step` 只表示组内所列事件的顺序，可能省略等待或无读数的步骤。

| `event` | 字段与含义 |
| --- | --- |
| `dispatch` | `host_offset_ms` 是主机相对目标整秒的偏差，正值为晚。`host_submit_gap_ms` 是主机两次提交的间隔。两者都没有测量机身收到命令的时间 |
| `measure` | `extra_l_ms` 是产生该读数的左侧相对补偿。`residual_abs_ms` 是对应测量的绝对时差，两者单位均为 ms。`elapsed_s` 是从观察起点算起的大致秒数 |
| `restore` | 恢复先前设置。只写恢复值，没有新测量就不填残差 |
| `best_reported` | 该阶段报告的最小绝对时差，属于汇总值，不作单次新观测计数 |

`retry` 为带重试的流程，`rollback` 为调整后恶化并恢复。`clock_a`、`clock_b` 与 `startup` 分开，避免把提交记录和没有明确对应关系的声学结果拼到同一轮。`warm_observer`、`warm_app` 为两个已有补偿且已连接的检查。`initial_retry`、`reconnect` 为改版后首次重试和释放设备再连接。

## [synthetic.csv](synthetic.csv)　已知输入的回归

`platform` 标记运行环境。`unit` 和 `count` 给出行的统计单位与数量。`mac` 的 `case` 为单场景，`neo` 的 `assertion` 为程序断言，`synthetic_recording` 为合成录音。不能把断言数和录音数相加得到实物测试次数。

- `scenario` 沿用离线测试名称。`Dry`、`Room`、`Invert` 分别为直达、带反射、极性翻转。其余场景覆盖缺侧、部分缺峰、噪声、音乐干扰、强反射、双重信号、漂移不稳和超范围。
- `output_hz` 和 `input_hz` 为模拟的发射与采集采样率。`drift_ppm` 为注入的时基偏移，单位为百万分之一。`injected_ms` 为生成器的带方向参数，即使某一侧缺失也保留该参数。
- `estimated_ms`、`spread_ms`、`confidence` 的符号和口径与声学表一致。仅对 `result=ok` 计算 `abs(estimated_ms − injected_ms)`。这是合成场景的估计误差。
- `weak`、`ambiguous`、`unstable`、`out_of_range` 分别为信号弱、峰值歧义、时差不稳和超出检测范围。九个异常用例预期被拒绝。`pass` 表示整组断言通过，组级记录不填单次参数。

## [neo-routes.csv](neo-routes.csv)　Neo 直接连接两只音箱

| 字段 | 口径 |
| --- | --- |
| `android_major`、`sessions`、`mac_links` | Android 主版本、测试会话数、测试时 Mac 与这两只箱的连接总数 |
| `paired`、`a2dp_connected`、`screen_acks` | 这对音箱中已配对、已连接 A2DP、确认收到屏幕图像的设备数 |
| `selected`、`selectable`、`transferable` | 这对音箱中媒体路由已选、可追加、可切换到的数量 |
| `addressable` | 应用能按地址匹配的 A2DP 音乐输出数 |
| `tracks`、`rate_hz`、`channels`、`bits` | 静音轨数量、每轨采样率、每轨通道数、每个 PCM 样本位数 |
| `requested_bytes_per_track`、`requested_pause_ms` | 每轮每轨非阻塞请求写入的字节数与随后请求等待的毫秒数。未测实际写入量与调度间隔 |
| `polls`、`same_output`、`independent_lr` | 运行时查询次数、两轨各自只有一个去向且同为一个 A2DP 输出的次数、两轨各自只指向预期左右设备的次数 |
| `playback_allowed`、`mic_used` | 是否允许进入双箱有声播放、是否使用麦克风，1 为是，0 为否 |

这次 40 次轮询来自同一会话。表中记录了静音音轨运行时的系统路由，没有双箱实际发声、听感或延迟结论。


<a id="speaker-services"></a>
## [speaker-services.csv](speaker-services.csv)　可见服务与应答

- `speakers` 为样本中的音箱数。`gattServicesEach` 是 Neo 在每只音箱上发现的 GATT 服务数。`ascs`、`bass`、`pacs`、`cas`、`csis` 分别统计发现对应服务的音箱数。
- `serialRecordsEach` 为 Mac 在每只音箱上读取的 `JL_SPP` 服务记录数。`ae00Sdp` 统计经典蓝牙服务记录中匹配 `0xAE00` 的音箱数。
- `modeReplyPort1` 和 `modeReplyPort10` 分别统计对应串口上收到 `0x13` 蓝牙模式有效答复的音箱数。每个端口分别连接，等待 450 ms，再发只读请求并观察 800 ms。0 只表示本次窗口内的结果。上述检查均在音乐播放实验之外进行。
- `versionRounds` 是只读版本查询轮数，`versionReplies` 是两轮合计通过校验的应答数。`reportedVersion` 记录四次均相同的产品版本，`hardwareFamily` 取版本号整除 1000 的结果。此项在 Android 0.4.5 发布后由 Mac 蓝牙控制通道补测。[查询方法](../docs/android-0.4.5.md#version-query)
