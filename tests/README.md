# 测试

核心：`go test -race ./... && go vet ./...`。

Linux 真实采集/上报/重启与短窗口资源观测：

```sh
go build -o dist/labhub ./cmd/labhub
python3 tests/live-smoke.py dist/labhub
```

浏览器测试需开发环境安装 Node.js、Playwright 包，以及 `/usr/bin/chromium`。它们不是程序运行依赖。在另一个终端运行 `dist/labhub hub --demo --listen 127.0.0.1:3000`，然后：

```sh
mkdir -p artifacts
node tests/browser-smoke.cjs
node tests/auth-browser-smoke.cjs
```

浏览器测试会生成 `artifacts/` 截图；认证测试启动临时本地 Hub、临时凭证和本地采集，并在结束后清理。所有测试都不会联系用户真实设备。

认证测试也覆盖旧版菜单栏的一次性网页登录链接、过期后的提示，以及同一个浏览器标签页重新接收登录链接。可以用 `CHROMIUM_PATH` 指定本机 Chrome 或 Chromium 的可执行文件，用 `LABHUB_BINARY` 指定待验证的 LabHub 程序。

服务脚本测试：`python3 scripts/test-install-service.py`，使用隔离目录和 systemctl stub，不会安装真实服务。

在 macOS 上验证原生应用的实时设备响应、精简轮询、历史数据、硬件指标和鉴权错误：

```sh
work=$(mktemp -d)
swiftc -parse-as-library macos/main.swift macos/Popover.swift macos/Console.swift macos/Alerts.swift macos/OverviewGrid.swift macos/AppLanguage.swift macos/LANDevices.swift macos/GettingStarted.swift tests/MacConsole.swift -o "$work/test-console"
"$work/test-console"
```

## Tailscale 接入

- `go test -race ./...` 覆盖模拟的设备发现、选择持久化、指标权限和采集器状态切换。
- `node tests/tailscale-browser-smoke.cjs` 在独立浏览器会话中验证勾选、并发保存、只读模式和状态提示。
- 在已登录 Tailscale 且 TCP 7332 空闲的 Mac 上运行 `python3 tests/tailscale-self-smoke.py /absolute/path/labhub` 可验证真实接入。脚本使用临时 Hub 配置，只勾选本机，并在退出时停止本次测试启动的 Hub 和采集器。
- `python3 scripts/test-install-service.py` 在 Mac 上使用临时用户目录与模拟的 launchctl 验证采集器安装、更新和卸载。
