# Windows WASAPI 音频桥

需要 PowerShell 7、VB-CABLE、NAudio.Core 2.2.1 和 NAudio.Wasapi 2.2.1。将两个 NAudio 程序集放进 `%LOCALAPPDATA%\XVFNetworkMic\lib`。在目标 PC 上运行 `pwsh -NoProfile -File .\Start-XvfMic.ps1` 后，听写应用选用 `CABLE Output (VB-Audio Virtual Cable)`。现有部署绑定地址、XIAO 来源及设备 ID 在 `Bridge.cs` 中。如果移到另一台 PC，需同步修改地址、固件目标和 Windows 防火墙规则。

```powershell
pwsh -NoProfile -File .\tests\check-playout.ps1
```

回归检查覆盖乱序、孤立丢帧、追赶积压和静音恢复，无需占用 UDP 端口。使用 `tests/check-link.py` 做现场链路复盘需本地安装 NumPy，并提供自有抓包与 WAV 文件。使用 `check-transcripts.py` 比较听写时，自己在本地保存一份参考 JSON。格式为 `[{"record_id":"<本机记录 UUID>","target":"<经确认的参考文本>","terms":["<需要核对的词>"]}]`。上传的发布快照包含验收统计；原始抓包、WAV 和听写历史在本地保管。
