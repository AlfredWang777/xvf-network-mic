# XVF3800 Phase 1 真实设备结果

状态：**Go（可进入 Phase 2）**

更新时间：2026-07-30

## 冻结实现

| 项目 | 值 |
|---|---|
| I²S 输入 | 16 kHz / 2ch / signed PCM32 |
| 生产 slot | ESP buffer index 0 |
| PCM 转换 | 对称舍入、饱和、右移 17 位 |
| UDP 音频 | 16 kHz / mono / PCM16LE |
| 帧 | 20 ms / 320 samples / 640-byte payload |
| header | 40 bytes，network byte order |
| 总 UDP payload | 680 bytes |
| 队列 | 25 帧 / 500 ms / 满时丢最旧 |
| device ID | ESP eFuse MAC，规范顺序 `00005e005301` |

I²S reader 固定在 core 1 / priority 4，UDP sender 固定在 core 0 / priority 2。
网络发送失败不重传，失败会消耗 sequence，并由下一成功包标记 discontinuity。

## 离线验收

| 项目 | 结果 |
|---|---|
| Python 协议与重建测试 | 8/8 通过 |
| C++ header/slot/shift/LE 测试 | 通过 |
| synthetic UDP→WAV | 通过；覆盖乱序、重复和缺包补静音 |
| ESP32 构建 | 通过；Flash 935,582 B（27%），RAM 48,264 B（14%） |

覆盖内容包括 40-byte header 精确布局、680-byte datagram 严格校验、slot 选择、
PCM32→PCM16 转换、20 ms 组帧、乱序恢复、sample-index 缺口补静音、boot 隔离和
真实 socket → WAV 集成。

## 真实设备短测与重启

硬件：

- XVF3800 I²S 固件版本：`1.0.4`
- ESP device ID：`00005e005301`
- ESP 地址：`192.0.2.40`
- Mac 地址：`192.0.2.11`

30 秒初始传输短测收到 1,500/1,500 包，无丢包、乱序、重复和 sample gap。该次短测
发生在 device ID 字节顺序修正之前，因此只作为传输证据，不作为最终 ID 证据。

最终固件重启测试：

| 项目 | 结果 |
|---|---|
| 新 boot ID | `3585d7fb` |
| stream-start | 1 |
| discontinuity | 1 |
| 启动期发送失败 | 15 包 / 4,800 samples / 0.3 s |
| I²S overflow / queue drop | 0 / 0 |
| 旧 boot 流处理 | `--wait-for-stream-start` 忽略旧流后切换到新 boot |

启动期的 15 个 `endPacket` 失败集中发生在 I²S 开始后的最初 300 ms。接收器通过
sequence 和 sample index 正确检测缺口并补静音；此后同一 boot 持续 30 分钟以上，
发送失败计数未再增长。

## 30 分钟稳定流验收

证据：

- [`captures/soak-30m.json`](captures/soak-30m.json)
- `captures/soak-30m.wav`（诊断产物，被 `.gitignore` 排除）

| 项目 | 结果 |
|---|---|
| 采集时长 | 1,800.000 s |
| 唯一 packets / expected | 89,995 / 90,000 |
| sequence gaps | 5 |
| sequence loss rate | 0.00556%，低于 0.1% 目标 |
| out-of-order / duplicate | 0 / 0 |
| sample gap | 1,600 samples / 0.1 s，WAV 中补静音 |
| invalid / unexpected sender | 0 / 0 |
| I²S read failures | 0 |
| I²S overflow / queue drops | 0 / 0 |
| Wi-Fi reconnects | 0 |
| boot ID 是否变化 | 否，保持 `3585d7fb` |
| 队列峰值 | 2 / 25 帧 |
| ESP UDP 指标 | 95,283 成功 / 15 失败；15 次均来自启动期 |

串口在 uptime 约 1,910 秒时记录：

```text
i2s_reads=95298 read_failures=0 raw_samples=30495360
queue=0 queue_peak=2 queue_drops=0 network_discards=0
udp_sent=95283 udp_failures=15 reconnects=0
boot_id=3585d7fb sequence=95297 sample_index=30495040
```

30 分钟接收期间出现的 5 个缺包没有对应 ESP `udp_failures` 增长，因此发生在 ESP
成功提交 datagram 之后的 Wi-Fi/主机接收路径，不是 I²S 或队列阻塞。

## WAV 与时序检查

`afinfo` 确认诊断 WAV 为 mono、16,000 Hz、signed Int16、1,800 秒。共
28,800,000 frames，统计如下：

- min/max：-16,384 / 16,384；
- RMS：574.582；
- PCM16 饱和到 ±32,767 的样本：0；
- 达到或超过绝对值 16,000 的样本：796（0.00276%）。

这复核了正式持续流仍使用 buffer index 0 + shift 17，没有符号、音量或削波异常。

接收包间隔呈现约 0/40 ms 的成批到达，均值 20.0009 ms；Python 诊断进程观测到的
最大间隔为 1,270.5 ms，但 socket 缓冲保住了绝大多数包。这不是 ESP 采集阻塞，
但说明 Phase 2 必须实现原生抖动缓冲并观测 Core Audio 环形缓冲水位，不能把 Python
接收器直接当成实时虚拟麦克风。

## IP 分片核验说明

v1 UDP payload 固定为 680 bytes；加 IPv4 20 bytes 和 UDP 8 bytes 后为 708 bytes，
远低于本局域网常见的 1,500-byte MTU，因此协议尺寸不需要 IP 分片。

尝试用 `tcpdump` 获取 BPF 抓包证据时，macOS 返回 `/dev/bpf0: Permission denied`。
当前环境不能提权，所以没有保存实际抓包文件。这是证据形式限制，不是协议或运行故障；
Phase 2 若需要审计级抓包，可由用户授权终端抓包后补录。

## Phase 1 Go/No-Go

判断：**Go，可进入 Phase 2（Mac Bridge 与 BlackHole）**。

通过依据：

- 正式 ESP 固件、Mac 解析器/WAV receiver 和自动化测试均已完成；
- 30 分钟丢包率 0.00556%，低于 0.1% 门槛；
- I²S read failure、overflow、queue drop、重连均为零；
- 重启后用新 boot ID、stream-start 和 discontinuity 正确建立新流；
- 680-byte datagram 在 MTU 内，不需要 IP 分片。

进入 Phase 2 时保留两个已知事项：处理启动最初约 300 ms 的发送缺口，以及用原生
Bridge 的 jitter buffer/环形缓冲指标重新评估主机调度抖动。
