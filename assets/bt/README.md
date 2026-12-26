aria2c.exe 来源与许可
====================

- 来源：GitHub 完整开源仓库 https://github.com/aria2/aria2
- 版本：release-1.37.0 / Windows 64bit build1
  资产：aria2-1.37.0-win-64bit-build1.zip（解压后取 aria2c.exe，5,649,408 字节）
- 许可：GNU GPL v2（见同目录 COPYING）；仅作为独立外部进程由 JHenTai 调用（aria2 JSON-RPC），
  不静态/动态链接进 JHenTai 代码。

JHenTai 用法
------------
- 首次使用时从 Flutter asset 释放到 `%APPDATA%\top.jtmonster\jhentai\bt\aria2c.exe`。
- 启动参数：--enable-rpc --rpc-listen-port=<随机空闲端口> --rpc-secret=<随机密钥>
  --rpc-listen-all=false --no-conf=true --continue=true --summary-interval=0
  --console-log-level=warn --stop-with-process=<JHenTai PID>
- 每个种子任务传入 options: {"dir": <暂存目录>, "seed-time": "0"}（下载完成后停止做种）。