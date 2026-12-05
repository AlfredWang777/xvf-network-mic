# XVF3800 UDP v1

当前板上三路版本的正式构建入口为 `./scripts/build.sh --release`。测试记录、镜像校验和回刷命令见[三路固件发布记录](RELEASE-20261130.md)。

Phase 1 把 Phase 0 已验证的 XVF3800 I²S 输出变成正式局域网持续音频流。这个目录
不修改 VoiceMem0 或闪电说。

冻结的数据路径：

```text
XVF3800 I²S 16 kHz / 2ch / signed PCM32
→ ESP buffer index 0
→ 对称舍入、饱和、右移 17 位
→ 16 kHz mono PCM16LE
→ 20 ms / 320 samples / 640-byte payload
→ 40-byte XVF1 header
→ UDP 单播
```

固件还定义了一条不影响音频的硬件遥测旁路：

```text
XVF3800 官方通用只读 I²C 命令
→ ESP core 0 / priority 1 metadata task
→ XVM1 / UDP 12346 / 128 bytes / 10 Hz
```

`XVF1 / UDP 12345 / 680 bytes` 保持完全不变。遥测包含固件版本、四束 DoA、
四束 Speech Energy、I²C 状态和身份/采样区间；任何 I²C 或遥测发送失败都只记入
metadata flags/counters，不能停止音频。当前设备正在运行 probe-only 版本；正式
VALIDATED + retry-fix 候选已离线构建，尚未刷写。

## 目录

- `arduino/XVF3800UDPV1/`：XIAO ESP32-S3 正式持续流固件。
- `mac_tools/udp_v1.py`：严格协议解析与确定性重建。
- `mac_tools/receive_udp_v1.py`：真实 UDP 接收、WAV 和结构化指标。
- `tests/`：协议字节布局、slot 选择、PCM 转换、乱序/缺包和 UDP→WAV 集成测试。
- `scripts/`：构建、烧录和测试。
- `PHASE1_RESULTS.md`：真实设备验收结果。

## 凭据

`arduino/XVF3800UDPV1/secrets.h` 被 Git 忽略。新环境从
`secrets.example.h` 复制后只在本地填写：

```cpp
#define XVF_WIFI_SSID "2.4 GHz Wi-Fi"
#define XVF_WIFI_PASSWORD "密码"
#define XVF_UDP_TARGET_IP "Mac 的局域网 IPv4"
#define XVF_UDP_TARGET_PORT 12345
```

当前机器的本地 `secrets.h` 只映射既有 Phase 0 凭据，不复制或打印值。

## 测试、构建和烧录

```bash
firmware/xvf3800_udp_v1/scripts/test.sh
firmware/xvf3800_udp_v1/scripts/build.sh
firmware/xvf3800_udp_v1/scripts/flash.sh
```

若连接多个串口：

```bash
PORT=/dev/cu.usbmodemXXXXX \
  firmware/xvf3800_udp_v1/scripts/flash.sh
```

烧录只写 XIAO ESP32-S3，不触碰 XVF/XMOS。

## Mac 诊断接收

短测：

```bash
python3 firmware/xvf3800_udp_v1/mac_tools/receive_udp_v1.py \
  --duration 30 \
  --output-wav firmware/xvf3800_udp_v1/captures/short.wav
```

30 分钟验收：

```bash
python3 firmware/xvf3800_udp_v1/mac_tools/receive_udp_v1.py \
  --duration 1800 \
  --output-wav firmware/xvf3800_udp_v1/captures/soak-30m.wav \
  --first-packet-timeout 30 \
  --inter-packet-timeout 10
```

接收器严格校验 680-byte UDP payload、40-byte header、格式字段和 sample index
对齐。WAV 中按 sample index 对确实缺失的音频补 PCM16 静音；JSON 同时记录：

- sequence 丢包率；
- sample gap；
- 乱序和重复；
- discontinuity / I²S overflow / queue drop / stream start flags；
- 包间隔 jitter；
- device ID、boot ID 和源端口。

应用层包长只有 680 bytes，加 IPv4/UDP 后仍远低于常见 1500-byte MTU，不应产生
IP 分片。

## Phase 1 验收结论

真实设备 30 分钟稳定流收到 89,995/90,000 包，丢包率 0.00556%；I²S read
failure、overflow、queue drop 和 Wi-Fi reconnect 均为 0。重启测试也验证了新
`boot_id`、`STREAM_START`、缺口识别和补静音。Phase 1 判断为 **Go**，完整证据和
已知启动期 300 ms 缺口见 [`PHASE1_RESULTS.md`](PHASE1_RESULTS.md)。

## 固件实时约束

- I²S reader 固定在 core 1、优先级 4。
- UDP sender 固定在 core 0、优先级 2。
- 中间队列 25 帧，即 500 ms。
- 队列满时丢最旧帧；发送端根据 sample index 缺口设置
  `DISCONTINUITY | QUEUE_DROP`。
- UDP 发送失败不应用层重传；sequence 被消耗，下一成功包带 discontinuity。
- Wi-Fi 断开时采集继续，旧音频被丢弃；重连后同一 boot ID 继续并设置
  `STREAM_START`。
- 串口每 5 秒只输出聚合指标，不逐包打印。
- XVF 返回 `SERVICER_COMMAND_RETRY=64` 时，最多在 `0/10/20 ms` 重新发送三次
  完整 GET；只有三次仍为 64 才计为失败。
- 写失败、短读和未知 status 立即终止；详细原因只进入串口指标，不扩展 XVM1。

## 硬件语音状态的保护门

当前 XVF 是官方常规 I²S `1.0.4`。Seeed 的 dedicated DoA/VAD 示例要求特殊
`48k_test5` 固件，因此本固件不使用 `DOA_VALUE`，也不刷 XVF/XMOS。

默认：

```cpp
XVF_PROCESSED_DOA_PRESENCE_PROBE=0
XVF_PROCESSED_DOA_PRESENCE_VALIDATED=0
```

在这个默认值下，ESP 仍可发送真实读回的 DoA 与 Speech Energy，但不会输出
`speech_state`，也不会读取 `AUDIO_MGR_SELECTED_AZIMUTHS`，更不会把 Speech
Energy 冒充 dedicated VAD。

### processed-DoA probe-only 构建

要在当前 1.0.4 上验证 processed DoA 的 finite/NaN 语义，使用独立诊断构建：

```bash
firmware/xvf3800_udp_v1/scripts/build_probe.sh
```

该脚本只生成
`.build/XVF3800UDPV1Probe/`，不会烧录设备，也不改变正常 `build.sh` /
`flash.sh`。Probe 与 `XVF_PROCESSED_DOA_PRESENCE_VALIDATED` 编译期互斥，并且：

- 每 100 ms 只读一次 `AUDIO_MGR_SELECTED_AZIMUTHS`；
- 每 5 秒只向串口输出一行 finite/NaN 聚合统计，不逐样本打印；
- 不设置 XVM1 capability、validity、speech state、flags 或 XMOS status；
- probe I²C 事务和失败使用独立串口统计，不计入 XVM1 的 I²C counters；
- 不改变 XVF1/XVM1 的格式、端口、字节内容定义或主音频流。

日志格式：

```text
XVF_PROBE_SELECTED_AZIMUTHS boot=b73b6a7e uptime_ms=123456 window_ms=5000 polls=50 ok=50 fail=0 processed_finite=37 processed_nan=13 processed_other=0 auto_finite=50 auto_nan=0 auto_other=0 status_seen=50 last_status=0x00
```

验收时依次记录至少 30 秒静音、30 秒 60 cm 正常讲话，以及三轮
“讲话 10 秒 / 安静 10 秒”。每个窗口应满足：

- `polls = ok + fail`；
- `processed_finite + processed_nan + processed_other = ok`；
- `auto_finite + auto_nan + auto_other = ok`；
- `fail = 0`，`last_status = 0x00`；
- 同时确认主音频仍为 50 pps，I²S read failure、overflow 和 queue drop 均为 0。

真机静音、正常讲话和平放/垂直/交替校准已经证明当前 I²S 1.0.4 环境中
processed DoA 具有稳定、可重复的 NaN/finite 语义。详细统计见
[`docs/XVF3800_HARDWARE_TELEMETRY_RESULTS.md`](../../docs/XVF3800_HARDWARE_TELEMETRY_RESULTS.md)。
该结论只允许启用 `processedDoAPresence` 展示，不代表 Seeed dedicated VAD 已接入，
也不能用来停止主音频流。

### 已校准的 processed-DoA 构建

完成真机校准并记录 Go 结论后，使用独立的生产候选构建：

```bash
firmware/xvf3800_udp_v1/scripts/build_validated.sh
```

它生成 `.build/XVF3800UDPV1Validated/`，只打开
`XVF_PROCESSED_DOA_PRESENCE_VALIDATED=1`，不会自动烧录。该构建把
processed-DoA 的 finite/NaN 结果作为 `speech_state` 元数据发送，但仍然不得用它
暂停、门控或裁剪 `XVF1` 主音频流。刷写前必须重新核验目标 XIAO 串口并取得用户
许可；不得使用会重新构建默认固件的 `flash.sh`。
