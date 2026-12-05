# XVF Network Mic

XIAO ESP32-S3 固件把 ReSpeaker XVF3800 的 16 kHz 单声道 PCM16 音频按 20 ms 分帧，以 UDP 单播送往 Mac mini、HomeLab 和 Windows。Mac 使用原生音频桥接入虚拟麦，Windows 使用 WASAPI 与 VB-CABLE。HomeLab 是第三方接收端配置之一，服务端源码在原项目管理。

## XIAO 固件

[2026-11-30 发布记录](firmware/xvf3800_udp_v1/RELEASE-20261130.md) 附正式构建参数、应用 SHA-256、回刷命令和实机验收。源码从原项目的发布提交 `d8af582028572560dc9e671808e71892fa7bd1d0` 导出。逐字节复现已经在 Mac mini 的原工作目录中通过，依赖该目录的私有部署头、已审依赖树和构建路径。新克隆可从 `secrets.example.h` 建立自己的本地配置。普通构建按各自配置生成镜像。

```sh
cd firmware/xvf3800_udp_v1
./scripts/test.sh
```

Mac mini 上的私有归档保留实刷及回刷镜像、真实 Wi-Fi 配置、已审 Audio Tools 依赖和原始验收材料。Git 中的 `secrets.example.h` 只有占位配置。

## Mac 音频桥

需要支持 Swift 6 的 Xcode 或 Command Line Tools。桥接到系统中已安装的虚拟音频设备时，可运行原来的菜单栏应用构建脚本。脚本将本地打包结果写入 `dist/`。

```sh
swift test
swift test --package-path Packages/XVFProtocols
./scripts/build_xvf_network_mic_app.sh release
```

菜单栏桥与核心代码来自同一原项目的 Mac 工作树快照，包括虚拟麦克风监视器和 AEC 参考发送模块。发布副本的 Swift 包只包含网络麦组件、协议和相关测试。

## Windows 音频桥

详见 [Windows 安装与测试](windows/README.md)。

## 版本

- Mac 网络麦基线 `609fe1d`
- Mac 与 HomeLab 双路 `c43d609`，支持 Wi-Fi 遥测的固件 `249130b`
- Windows 三路直收，以及从 WinMM 到 WASAPI 的 Windows 桥迁移
- 三路按目标限时补发，原项目发布提交 `d8af5820`，本仓库稳定标签 `v2026.11.30`

第三方运行条件见 [依赖说明](THIRD_PARTY_NOTICES.md)。
