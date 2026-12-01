# LabHub · macOS 原生应用

LabHub 使用 SwiftUI 和 AppKit 构建，支持 macOS 13 及以上版本、Apple Silicon 和 Intel。启动应用会打开设备控制台，左键点击菜单栏图标可查看单台设备摘要，右键可打开设备菜单。主窗口使用系统侧边栏、SF Symbols、系统字体和动态颜色，默认跟随 macOS 外观和强调色。

Dock 中的三色波浪图标随系统外观切换，浅色使用白底，深色使用黑底。

菜单栏浮层使用 macOS 的弹出面板材质，遵循系统的透明度和辅助功能设置。

## 打开已构建的应用

将 `LabHub-0.3.2-macOS.zip` 解压，把 `LabHubBar.app` 拖入「应用程序」后双击。也可以把应用图标保留在 Dock。升级时沿用原安装位置和钥匙串条目。首次使用，在主窗口打开「设置」，填写 Hub 地址和查看令牌。令牌可在汇总电脑上用 `labhub token --config /path/to/hub.json` 查看。

如果还没有 Hub，可先在含有 `labhub` 程序的完整工具包目录运行下面的命令。设置中填入 `http://127.0.0.1:7331` 并将令牌留空，即可切换查看四台演示设备。按 Control-C 结束演示。

```sh
./labhub hub --demo --listen 127.0.0.1:7331
```

要查看自己的机器，安装带 Tailscale 设备发现功能的 Hub 后，在被监控 Mac 的工具包目录运行 `./labhub collector`，然后在 Hub 本机控制台的「Tailscale 设备」页勾选并保存。设备会出现在菜单栏中。菜单栏会区分设备离线、采集器不可达和指标不可用。演示和真实 Hub 使用同一端口时，先结束演示进程。发行包内的 `labhub` 可在 Apple Silicon 和 Intel 上运行。[项目快速开始](../README.md)

用 Xcode 26 及以上版本构建会同时打包 Finder 的原生外观资源，其显示遵循系统的图标样式设置。仅用 Command Line Tools 构建时，Finder 在应用退出后可能显示白底图标。

## 从源码构建

在 Xcode 打开 [LabHub.xcodeproj](LabHub.xcodeproj)，选择 **LabHub** scheme 和 **My Mac**，按 ⌘R 即可构建运行。

用命令行构建时，先安装 Apple 的 Xcode Command Line Tools：

```sh
xcode-select --install
```

在项目根目录运行：

```sh
bash macos/build.sh
```

输出为 `dist/LabHubBar.app`，同时包含 arm64、x86_64 两个架构。脚本使用当前 Command Line Tools 或 Xcode 选定的 SDK。将它复制到 `/Applications` 后打开。首次打开后，在「设置」的连接区域填写：

- **汇总端地址**：例如 `http://100.80.10.20:7331`、`http://labhub-host:7331` 或你的 HTTPS 地址。
- **查看令牌**：Hub 配置 `hub.json` 中的 `viewer_token`，不是每台设备的 agent token。只有演示模式允许留空。

构建脚本只生成应用，不会安装或自动启动。默认是本地 ad-hoc 签名，没有 Apple 公证；本地构建后可通过 Finder 正常打开。如 macOS 拦截，使用系统设置的“隐私与安全性 → 仍要打开”，不要关闭 Gatekeeper。公开分发需要自己的 Developer ID 签名与公证。可通过 `LABHUB_SIGN_IDENTITY` 指定本机签名身份。输出目录已有应用时脚本会退出。可将目录作为第一个参数传入以保留多个构建。

如需同时打包菜单栏应用、双架构 CLI、后台安装脚本和使用说明，在源码目录安装 Go 1.24+ 后运行 `bash macos/package.sh`。产物为 `dist/LabHub-macOS.zip`。

## 日常使用

- 菜单栏显示“在线台数 / 总台数”；有告警时更换图标。演示环境明确显示“演示”。
- 设备总览、设备详情和菜单栏均显示自上次开机以来的运行时长。在线时随设备上报的采样更新，离线时保留最近一次采样值。
- 菜单栏每 15 秒请求一次当前快照。新版 Hub 会跳过历史曲线，完整控制台仍可查看趋势。
- 左键浮层提供设备切换器与 **显存、内存、硬盘、IP 地址** 四张卡片。显存区显示第一块 GPU，多卡时标明数量；全量指标在控制台查看。Apple Silicon 统一内存标记为共享内存，不伪造独立显存数值。
- 硬盘卡显示可用空间最少的卷，按十进制 GB 或 TB 显示容量。新版 Mac 采集器对本地 APFS 卷优先使用 macOS 为重要数据报告的可用空间，其中可以包含系统按需回收的空间。悬停可查看完整挂载路径。
- 在 Hub 本机的设备详情中点击「重命名」即可设置显示名称，设备离线时也能修改。新名称同步到连接此 Hub 的控制台和菜单栏。选择「恢复原名」可重新使用配对或 Tailscale 提供的名称。
- 右键菜单查看所有设备。每台设备直接显示最少剩余空间；子菜单列出各磁盘可用容量、CPU、内存和告警。
- 请求失败或超过 40 秒没有成功刷新时显示异常，不把旧数据标记为实时在线。离线设备的数据会标记“上次上报”。
- 点击「完整控制台」或 Dock 图标会打开同一个原生窗口。选择设备可查看处理器、内存、GPU、存储卷、IP 和 Hub 保留的历史趋势。主窗口打开时会请求历史数据，关闭窗口后菜单栏继续以轻量模式刷新。
- 按 ⌘, 打开「设置」。在「外观」中选择「跟随系统」「浅色」或「深色」。更改立即应用到主窗口、菜单栏面板和设置窗口，重启后保留。
- 更换 Hub 地址或令牌时，点「保存并连接」验证新连接。令牌与 Hub 地址绑定，保存在登录钥匙串。
- 登录启动：在“系统设置 → 通用 → 登录项”中加入 `/Applications/LabHubBar.app`。采集器的开机启动独立配置，参见根目录说明。

## 通信限制

支持 HTTP 与 HTTPS，证书使用系统验证，不接受自签名证书绕过。HTTP 地址只接受 localhost、RFC1918/链路本地 IP、Tailscale `100.64.0.0/10`、IPv6 私网地址、`.ts.net`、`.local` 和单段 MagicDNS 主机名；公网地址必须用 HTTPS。实际连接是否经过 Tailscale，取决于你提供的地址和本机网络配置，应用不会自动安装或配置 Tailscale。

动态私网 IP 无法逐一写入 ATS 域名白名单，因此 Info.plist 的 URLSession ATS 开关允许 HTTP，而程序的地址校验负责上述私网限制。所有 HTTP 重定向均拒绝，避免将查看令牌转发到新地址。普通局域网 HTTP 本身不加密；Tailscale 网络层提供加密，或者为 Hub 配置 HTTPS 反向代理。

## 真机验证

已在 Apple Silicon Mac mini（macOS 27.2.1）上运行原生应用，验证了真实采集上报、设备切换、右键菜单、断线恢复、错误令牌反馈和重启后从钥匙串自动连接。构建产物包含 arm64 和 x86_64；Intel 真机与 macOS 13–25 回退材质仍待实机验证。详见[验证记录](../docs/VALIDATION.md)。
