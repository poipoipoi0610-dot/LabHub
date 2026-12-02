# LabHub

在一处查看 Mac、Windows 和 Linux 设备的显存、CPU、内存和磁盘空间。Mac 上可以打开独立控制台，或从菜单栏快速查看。先用一台电脑即可看到真实数据。

[English quick start](docs/QUICKSTART.en.md)

## 第一次使用

### 选对下载

Mac 用户可直接下载完整工具包，无需登录 GitHub。[下载 Mac 应用与快速启动工具](https://github.com/poipoipoi0610-dot/LabHub/releases/latest/download/LabHub-macOS.zip)

| 系统 | 在发布页的 Assets 里选择 | 解压后使用 |
| --- | --- | --- |
| macOS 13+，Apple Silicon 或 Intel | `LabHub-macOS.zip` | `LabHubBar.app`、`Start LabHub.command` 和 `labhub` |
| Windows | Intel / AMD 选 `windows_amd64.zip` 结尾的文件，ARM 选 `windows_arm64.zip` | `labhub.exe` |
| Linux | Intel / AMD 选 `linux_amd64.tar.gz` 结尾的文件，ARM 选 `linux_arm64.tar.gz` | `labhub` |

例如，Windows x64 在 v0.3.3 中对应 `labhub_0.3.3_windows_amd64.zip`。只需要 Mac 命令行的用户也可选择对应架构的 `darwin` 包。[查看全部平台下载](https://github.com/poipoipoi0610-dot/LabHub/releases/latest)

### 在 Mac 上看到第一台设备

1. 将完整工具包解压到自己的文件夹，把 `LabHubBar.app` 拖到「应用程序」并打开。「快速入门」会介绍如何连接。以后可从「帮助 → 快速入门」再打开。
2. **想看这台 Mac**，回到解压目录，双击 **`Start LabHub.command`**。它会启动本机的汇总端（Hub）和采集程序。保持打开的终端窗口，复制它显示的查看令牌。
3. 在 LabHub 设置里，填入地址 `http://127.0.0.1:7331` 和刚才的查看令牌，点「保存并连接」。「多设备总览」出现这台 Mac 并显示「在线」，就已经接通。采集每 15 秒更新。

按 Control-C 可停止这次启动的服务。下次双击同一脚本继续使用，配置保存在 `~/Library/Application Support/LabHub/Quickstart/`。如果提示端口 7331 已占用，先确认是否已有 Hub。手动启动的演示可以在它的终端按 Control-C 停止。

**macOS 提示无法验证开发者？** 此 Mac 发行包尚未公证。确认下载来自本项目 Releases 后，可以按 Apple 的说明在「系统设置 → 隐私与安全性」中查看本次打开请求。[Apple 关于首次打开应用的说明](https://support.apple.com/zh-cn/102445)

**已经有 Hub？** 直接打开 App，在设置中填管理员提供的地址和**查看令牌**。只有 Hub 和 App 在同一台电脑上时才填 `127.0.0.1`。管理员可在 Hub 的配置目录用 `./labhub token --config hub.json` 查看令牌。

**只想先看界面？** 在含 `labhub` 的目录里打开终端，运行以下命令，保持终端开启。用 Mac App 连接 `http://127.0.0.1:3000`，将令牌留空；也可以用浏览器打开这个地址。界面标有「演示」，按 Control-C 即可结束。

```sh
./labhub hub --demo --listen 127.0.0.1:3000
```

### 在 Windows 或 Linux 上看到第一台设备

在解压后含可执行文件的目录打开终端。Windows 用户请在 PowerShell 中将以下命令里的 `./labhub` 换成 `.\labhub.exe`。

1. 在第一个终端依次运行以下命令，最后一条会持续运行。首次配对成功后，以后只需再启动 Hub 和 agent。

   ```sh
   ./labhub init --config hub.json
   ./labhub pair --config hub.json --id my-pc --name "My PC" --url http://127.0.0.1:7331 --out my-pc.agent.json
   ./labhub hub --config hub.json
   ```

2. 在同一目录打开第二个终端，记下第一条命令显示的**查看令牌**，再启动上报。

   ```sh
   ./labhub token --config hub.json
   ./labhub agent --config my-pc.agent.json
   ```

3. 在这台电脑的浏览器打开 `http://127.0.0.1:7331`，用查看令牌登录。看到 **My PC** 在线后，可继续接入其他设备。关闭终端前可按 Control-C 停止对应进程。[设置后台运行](scripts/README.md)

## 接入其他设备

### 通过 Tailscale 接入

1. 在 Hub 和需要监控的设备上使用官方 Tailscale 客户端登录同一个网络。Hub 从本机客户端读取可见设备的名称、系统、Tailscale IP 和在线状态。
2. 第一次使用时，在 Hub 电脑的解压目录运行以下命令。已有 Hub 配置可直接用于新版。

```sh
./labhub init --config hub.json
./labhub hub --config hub.json
```

3. 在每台需要监控的设备上，从解压目录运行 `./labhub collector`。默认每 15 秒采集一次，监听本机 Tailscale 地址上的 TCP 7332。Hub 电脑也可以作为被监控设备。要在 Mac 登录时自动运行，可执行 `bash scripts/install-service.sh collector "$PWD/labhub"`。
4. 在 Hub 所在的 Mac 上打开 LabHub，在「设置」中连接 `http://127.0.0.1:7331`。首次连接时，用 `./labhub token --config hub.json` 取得查看令牌。进入侧边栏的「Tailscale 设备」，勾选需要监控的机器并保存。Hub 会记住选择。已经通过 agent 上报的设备可沿用已有记录，避免重复显示。其他平台也可以使用[本机网页控制台](http://127.0.0.1:7331)。

Tailnet 访问策略需要允许 Hub 访问被监控设备的 TCP 7332。允许访问该端口的节点也可以直接读取指标。采集端无需 LabHub 设备令牌。设备出现在发现列表后，需勾选并成功取得指标才会在总览显示为在线。采集器不可达时，检查采集器进程和端口访问权限。详情中保留的上次测量值带有历史标记。

默认配置适合在 Hub 本机使用控制台与菜单栏。若要从其他设备查看，可将 Hub 的 `listen` 配置设为其 Tailscale IP 和端口 7331，并允许查看设备访问该端口。监控选择在 Hub 本机的控制台编辑。迁移 Hub 时，请一并备份 `state_path`、记录监控选择与采样的 `<state_path>.tailscale.json`，以及设置过设备名称后生成的 `<state_path>.names.json`。

使用 Tailscale Serve 的 TCP 转发时，将 Hub 配置中的 `listen` 设为 `127.0.0.1:7331`，并将 `viewer_listen` 设为 `127.0.0.1:17331`。将 Serve 的 tailnet 端口 7331 转发到 `127.0.0.1:17331`。这个独立端口接受设备查看和原有 agent 上报，在主端口上的本机连接可以编辑监控选择和设备显示名称。

### 通过配对配置主动上报

此方式适用于原有部署，或需要设备主动连接 Hub 的局域网。用 `tailscale ip -4` 查看汇总电脑的地址，下方 `100.x.y.z` 需替换。已有配置请从 `pair` 开始。

```sh
./labhub init --config hub.json
./labhub pair --config hub.json --id macbook --name "MacBook Pro" --url http://100.x.y.z:7331 --out macbook.agent.json
./labhub pair --config hub.json --id desktop --name "Windows 工作站" --url http://100.x.y.z:7331 --out desktop.agent.json
./labhub pair --config hub.json --id ubuntu --name "Ubuntu 服务器" --url http://100.x.y.z:7331 --out ubuntu.agent.json
./labhub hub --config hub.json --listen 100.x.y.z:7331
```

绑定 Tailscale IP 可限制监听范围。普通局域网可换成对应私网 IP；需要监听全部网卡时才使用 `0.0.0.0:7331`，并自行限定防火墙入站来源。Hub 默认只监听 `127.0.0.1`。Tailscale ACL 还需允许这些设备访问 TCP 7331。

把**对应设备的** `.agent.json` 和对应系统的 `labhub` 程序传到该设备：

```sh
./labhub agent --config macbook.agent.json
```

Hub 本身不会自动采集本机；需要监控汇总电脑时，也为它注册并启动一个 agent。Hub 会自动读取新增配对，无需重启。不要把含所有令牌的 `hub.json` 分发给其他设备。

### 在 Mac 上查看设备

打开「应用程序」中的 LabHub，或在菜单栏点击「完整控制台」。在「设置」的连接区域填写 Hub 地址和查看令牌。已连接的 Mac 会从钥匙串恢复凭证。设备总览、详情和菜单栏可查看设备自上次开机以来的运行时长，数值随采样更新。主窗口还可查看历史趋势和告警。也可以在 Xcode 中打开原生工程。[Mac 应用说明](macos/README.md)

其他平台可在浏览器打开汇总端地址，用 `labhub token --config hub.json` 输出的查看令牌登录。

### 设置后台运行

服务按用户身份运行。Hub、Tailscale 采集器和主动上报 agent 各自独立。安装后使用脚本提示的**已安装配置路径**进行后续配对和编辑。[服务安装说明](scripts/README.md)

如果其他设备需要直接访问 Hub，请在安装服务前将 `hub.json` 中的 `listen` 改为要使用的私网地址和端口。本机查看可沿用默认值。命令行 `--listen` 只影响这次手动启动。

## 已实现

- 显存：NVIDIA；Linux AMD 可用驱动接口；Apple Silicon 显示统一内存容量，并明确标注 GPU 独占用量不可用。
- 内存：使用量、总量和使用率。
- 硬盘：可写存储卷的使用量、容量、剩余空间，容量告警。
- IP：活动网卡 IPv4 / IPv6，包括 Tailscale 地址。
- CPU、在线/离线状态、最近上报、可用温度传感器、约两小时的分钟粒度趋势。
- 浏览器看板：搜索、系统筛选、设备详情、告警页、连接说明。
- Mac 原生控制台和菜单栏面板；Windows 登录任务、Linux 用户服务、macOS LaunchAgent 后台运行脚本。
- Tailscale 自动发现、监控选择持久化、设备离线和采集异常提示。主动上报模式使用独立设备令牌。Mac 菜单栏的查看令牌存入钥匙串。

不包含训练任务管理、远程执行、文件读取、日志收集、推送通知或公网托管。

## 轻量化策略

- Tailscale 采集器每 15 秒更新一次缓存，多次读取复用同一样本。主动上报模式可将 `interval_seconds` 设为 5–300。
- CPU 采样窗口为 200 ms，期间等待系统计数，不进行计算压力测试。
- 不扫描目录大小、不抓进程列表、不读取训练日志；只读取系统统计接口。
- GPU 使用可选驱动接口；NVIDIA 查询超时 2 秒。
- 看板每 5 秒刷新；Mac 每 15 秒刷新；设备不保留上报队列。
- Hub 每台设备最多保留 120 个分钟样本，只保存最新快照与有限历史。
- 前端无框架、无外部字体、无 CDN；菜单栏使用原生 AppKit。

若调大采集间隔，也需把 `hub.json` 的 `stale_after_seconds` 调整为至少间隔的 3 倍；默认 60 秒未上报视为离线。休眠设备离线属正常情况。离线时显示最近实测值和时间，不显示为当前数据。

### 诊断日志的磁盘上限

需要长期保留最近的诊断信息时，运行 `./labhub collector --log-dir ./logs`。`hub` 和 `agent` 也支持这个参数。请指定专用日志目录。每个角色最多保留当前日志和上一份日志，每份 1 MiB。例如采集器使用 `labhub-collector.log` 和 `labhub-collector.log.1`。重启时会沿用现有日志，已超限的同名文件只保留最近 1 MiB。

使用 `./labhub collector 2>>collector.log` 直接追加到普通文件时，LabHub 按文件已有大小计入 1 MiB 上限。达到上限后暂停向该文件追加，重启程序也会检查已有大小。若用 `tee`、容器或系统日志服务接收输出，文件由相应工具管理。

## 指标与平台边界

| 指标 | macOS | Windows | Linux |
| --- | --- | --- | --- |
| 内存 / CPU / 磁盘 / IP | 支持 | 支持 | 支持 |
| NVIDIA 显存已用 / 总量 | 驱动提供 nvidia-smi 时 | 支持，需驱动工具 | 支持，需驱动工具 |
| Apple Silicon | 统一内存容量；GPU 独占用量不可用 | — | — |
| AMD 显存 | 暂不支持 | 暂不支持 | 驱动提供 sysfs 计数时 |
| Intel / 其他 GPU | 暂不支持 | 暂不支持 | 暂不支持 |
| 温度 | 系统提供时 | 系统提供时 | 系统提供时 |

没有可读指标会显示“不可用”，不会假报 0。统一内存是 CPU/GPU 共享池，不能与内存容量相加。集显分配量和专用显存不是同一概念。磁盘展示逻辑可写卷；共享 APFS、Btrfs/ZFS 存储池或重复挂载的逻辑容量不能当作物理硬盘总容量。

## 告警与安全

磁盘使用率 ≥90%（或容量 ≥32 GiB 且剩余 <10 GiB）提示，≥97% 严重；内存 ≥92%、已知独立显存 ≥95% 提示。当前告警在看板/菜单栏显示，不主动发送通知。离线后资源数据只作为历史参考。

HTTP 只适合 Tailscale 等加密网络或可信局域网；公网必须使用自己的 HTTPS 反向代理，不要直接暴露 Hub。应用本身不会自动安装/登录 Tailscale，也不会创建公网端口转发。上报客户端拒绝 HTTP 重定向，避免令牌被转发。

配置包含凭证，应存放在个人目录；POSIX 下自动使用 0600 权限，Windows 服务安装脚本设置当前用户 ACL。撤销设备时从 Hub 配置 `peers` 删除对应条目；更换 `viewer_token` 会使已有浏览器会话失效。Hub 状态含 IP/设备信息，同样需要保护。

## 开发与演示

**从源码或测试构建安装**。仓库的 **Code → Download ZIP** 提供源码。完整 Mac 工具包可按 Mac 构建步骤生成。Windows 和 Linux 可安装 Go 1.24+，在源码目录运行 `go build -o labhub.exe ./cmd/labhub` 或 `go build -o labhub ./cmd/labhub`。测试构建可以登录 GitHub，从 Actions 构建页底部的 Artifacts 下载；Mac 选 `LabHub-macOS-unnotarized`，其他系统选 `labhub-cross-platform-unsigned`。[Mac 构建步骤](macos/README.md#从源码构建) · [GitHub Actions](https://github.com/poipoipoi0610-dot/LabHub/actions/workflows/build.yml)

```sh
go test ./...
go test -race ./...
go vet ./...
./labhub sample                       # 只采集本机，输出一次 JSON
./labhub agent --config device.agent.json --once
./labhub hub --demo --listen 127.0.0.1:3000
./scripts/build-release.sh
```

本地构建的发布包位于 `dist/`。Mac 应用可在 macOS 上用 Xcode 或命令行工具构建。Mac 本地发行包使用 ad-hoc 签名，未经 Apple 公证。

详细验证结果见 [验证记录](docs/VALIDATION.md)。
