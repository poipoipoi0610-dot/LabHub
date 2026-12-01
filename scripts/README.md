# 后台运行与发行包

采集器默认每 15 秒工作一次，无需让终端一直开着。汇总服务和采集器均可在三种系统上运行。以下操作只在你执行脚本的设备上生效；安装器不会寻找或登录其他设备。

Tailscale 采集器使用当前设备的官方客户端，无需配置文件。Hub 和主动上报 agent 使用各自的配置。安装脚本会把可执行文件和所需配置复制到当前用户的私有目录。

Hub 默认只监听本机。如需远端看板或主动上报，安装 Hub 前请把 `hub.json` 的 `listen` 字段改为汇总设备的 Tailscale 地址（例如 `100.x.y.z:7331`）。`--listen` 只影响当次手动启动。已有手动运行的服务应先在原终端按 Ctrl-C 停止，避免与后台服务争用端口。

## macOS 与 Linux

以当前用户运行，不要使用 `sudo`：

```bash
bash scripts/install-service.sh agent "/absolute/path/labhub" "/absolute/path/mac.agent.json"
# 安装汇总服务时，把 agent 换成 hub，并提供 hub.json。
bash scripts/install-service.sh hub "/absolute/path/labhub" "/absolute/path/hub.json"
```

在已登录 Tailscale 的 Mac 上，从发行包目录安装只读采集器：

```bash
bash scripts/install-service.sh collector "$PWD/labhub"
```

登录后 `io.labhub.collector` 自动启动。Tailnet 访问策略需允许 Hub 连接此 Mac 的 TCP 7332。可用 `launchctl print "gui/$(id -u)/io.labhub.collector"` 查看服务状态。

- macOS：登录后由 `~/Library/LaunchAgents/io.labhub.agent.plist` 或 `io.labhub.hub.plist` 启动，支持 Apple Silicon 与 Intel。安装文件位于 `~/Library/Application Support/LabHub/<role>/`。菜单栏应用 LabHubBar 是独立入口，见 `macos/README.md`。
- Linux：使用 `systemd --user`，安装文件位于 `${XDG_DATA_HOME:-~/.local/share}/labhub/<role>/`。查看日志：`journalctl --user -u labhub-agent.service -f`。若希望注销后继续运行，可自行执行 `loginctl enable-linger 用户名`；系统可能要求管理员授权。无 systemd 的 NAS、容器或发行版可使用自己的服务管理器运行同一命令。
- 安装器会保护配置文件权限，并拒绝覆盖非 LabHub 管理的同名服务。路径支持空格；包含换行符的路径会被拒绝。

卸载后台服务（保留私有配置与数据）：

```bash
bash scripts/install-service.sh --uninstall agent
bash scripts/install-service.sh --uninstall collector
bash scripts/install-service.sh --uninstall hub
```

## Windows

在普通 PowerShell 5.1 或更高版本中执行：

```powershell
.\scripts\install-service.ps1 -Role agent -Binary "C:\LabHub\labhub.exe" -Config "C:\LabHub\windows.agent.json"
# 汇总服务使用 -Role hub 和对应 hub.json。
.\scripts\install-service.ps1 -Role agent -Uninstall
```

安装器创建当前用户登录时运行的 `LabHub-agent` / `LabHub-hub` 计划任务，无需存储登录密码。安装位置为 `%LOCALAPPDATA%\LabHub\<role>\`，配置目录仅允许当前用户与 SYSTEM 访问。此模式需要用户已登录，不是开机前运行的 Windows 系统服务。可在“任务计划程序”中查看任务结果；排查采集错误时先停止任务，再在终端运行同一命令。企业策略可能禁止用户注册计划任务，此时请交给管理员，或在终端直接运行。

脚本尚未签名。若执行策略阻止运行，请先审阅脚本，使用组织允许的方式执行；不需要更改全系统执行策略。

## 更新配置与程序

后台服务读取的是安装目录里的 `config.json`，不是原始文件。新增设备配对、修改汇总监听地址或更新密钥时，请更新安装目录中的配置；需要重启的变更可重新执行安装器。不要把完整配置或密钥贴进问题报告。卸载不会删除这些文件；确定不再使用后可自行删除安装目录。

安装器不会迁移已有历史状态。Hub 的相对 `state_path` 从已安装配置所在目录解析，首次使用会建立新的状态文件；绝对路径则保持不变。需要保留历史时，先停止旧 Hub，再复制原状态文件到新路径并检查配置。

通过 Tailscale Serve 或 TCP 代理转发时，在 Hub 配置中设置 `"viewer_listen": "127.0.0.1:17331"`，将代理的目标指向这个端口。本机应用继续连接主监听地址 `127.0.0.1:7331`，可以管理设备选择。独立端口允许已登录的控制台查看设备和已配对的 agent 上报，所有监控选择都为只读。命令行启动 Hub 时也可指定 `--viewer-listen 127.0.0.1:17331`。

## 构建可分发版本

在项目根目录安装 Go 和 Python 3 后执行：

```bash
bash scripts/build-release.sh
```

脚本使用 `CGO_ENABLED=0` 构建 macOS、Windows、Linux 的 amd64 / arm64 六个包，并生成 SHA-256 校验清单。发行包内含可执行文件、项目说明、验证记录、对应系统安装器，以及 `macos/` 菜单栏源代码。菜单栏原生应用需在 Mac 上用 `macos/build.sh` 构建；跨平台 Go 二进制不包含菜单栏 UI，也不会在 Linux 上生成 `.app`。

GitHub Actions 运行 Go 测试和 Linux race 检查，再上传六个平台的包；独立 macOS 作业构建原生菜单栏应用。编译通过不代表在所有真实设备上验证过；Go 发行物未签名，Mac 菜单栏应用使用 ad-hoc 签名、未经 Apple 公证。原生应用支持 macOS 13+，界面材质和配色跟随系统。
