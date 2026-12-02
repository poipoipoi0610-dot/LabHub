import AppKit
import SwiftUI

struct GettingStartedView: View {
    let openSettings: () -> Void
    let dismiss: () -> Void

    private enum Page { case welcome, local, devices }
    @ViewState private var page: Page = .welcome
    @AppStorage(AppLanguage.preferenceKey) private var language = AppLanguage.system.rawValue

    private static let guide = URL(string: "https://github.com/poipoipoi0610-dot/LabHub#readme")!
    private static let macPackage = URL(string: "https://github.com/poipoipoi0610-dot/LabHub/releases/latest/download/LabHub-macOS.zip")!

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch page {
                    case .welcome: welcome
                    case .local: localSetup
                    case .devices: moreDevices
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(26)
            }
            .id(page)
            Divider()
            HStack(spacing: 12) {
                if page != .welcome {
                    Button { page = .welcome } label: {
                        Label(L("返回", "Back"), systemImage: "chevron.backward")
                    }
                    .accessibilityIdentifier("gettingStarted.back")
                }
                Link(destination: Self.guide) {
                    Label(L("GitHub 使用指南", "Guide on GitHub"), systemImage: "arrow.up.right.square")
                }
                .accessibilityIdentifier("gettingStarted.guide")
                Spacer()
                Button(L("关闭", "Close"), action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("gettingStarted.close")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .environment(\.locale, (AppLanguage(rawValue: language) ?? .system).locale)
    }

    @ViewBuilder private var welcome: some View {
        HStack(spacing: 14) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: 58, height: 58)
                    .accessibilityHidden(true)
            }
            heading(L("欢迎使用 LabHub", "Welcome to LabHub"),
                    L("在一个窗口查看多台电脑的显存、CPU、内存和磁盘空间。",
                      "See GPU memory, CPU, memory, and disk space across your computers."))
        }
        VStack(spacing: 10) {
            option(L("在这台 Mac 上开始", "Start on this Mac"),
                   L("用这台 Mac 运行汇总端（Hub），查看它自己的实时数据。",
                     "Run a Hub on this Mac and see its live metrics."),
                   icon: "macwindow", id: "gettingStarted.local") { page = .local }
            option(L("连接已有的汇总端", "Connect to an existing Hub"),
                   L("已有 Hub 地址和查看令牌？在设置里输入它们即可。",
                     "Enter the Hub address and viewer token in Settings."),
                   icon: "link", id: "gettingStarted.connect", action: openSettings)
            option(L("接入更多设备", "Add more devices"),
                   L("把同一 Tailscale 网络里的 Windows、Linux 或 Mac 加入总览。",
                     "Monitor another Windows, Linux, or Mac computer on your tailnet."),
                   icon: "network", id: "gettingStarted.devices") { page = .devices }
        }
    }

    @ViewBuilder private var localSetup: some View {
        heading(L("在这台 Mac 上开始", "Start on this Mac"),
                L("这台 Mac 可以同时收集和显示自己的数据。首次体验只需本机，无需 Tailscale。",
                  "This Mac can collect and display its own metrics. You can start locally without Tailscale."))
        VStack(alignment: .leading, spacing: 17) {
            step(L("打开完整工具包", "Open the Mac toolkit"),
                 L("解压 LabHub-macOS.zip，把 LabHubBar.app 拖到「应用程序」。保留解压后的文件夹，下一步要用到里面的启动脚本。",
                   "Unzip LabHub-macOS.zip and drag LabHubBar.app into Applications. Keep the extracted folder for the next step."))
            Link(L("下载 Mac 完整工具包", "Download the Mac toolkit"), destination: Self.macPackage)
                .accessibilityIdentifier("gettingStarted.download")
            step(L("双击 Start LabHub.command", "Double-click Start LabHub.command"),
                 L("在解压后的文件夹里双击脚本。终端会启动汇总端和本机采集，并显示 Hub 地址和查看令牌。保持这个终端窗口打开。",
                   "In the extracted folder, double-click the script. Terminal starts the Hub and local monitoring, then displays the Hub address and viewer token. Keep that window open."))
            step(L("连接并查看这台 Mac", "Connect and view this Mac"),
                 L("把终端显示的地址和查看令牌填入设置，点「保存并连接」。「多设备总览」会显示这台 Mac 的第一份采样。",
                   "Enter the address and viewer token from Terminal in Settings, then choose Save and Connect. The first sample appears in Overview."))
            Button(L("打开连接设置", "Open Connection Settings"), action: openSettings)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("gettingStarted.localSettings")
        }
    }

    @ViewBuilder private var moreDevices: some View {
        heading(L("接入更多设备", "Add more devices"),
                L("汇总端会通过 Tailscale 读取你选择的设备。以下命令在要监控的电脑上运行。",
                  "The Hub reads metrics from the devices you select on your tailnet. Run the collector on the computer you want to monitor."))
        VStack(alignment: .leading, spacing: 17) {
            step(L("加入同一 Tailscale 网络", "Join the same tailnet"),
                 L("在汇总端和要监控的设备上连接同一 Tailscale 网络。在要监控的设备上，解压对应系统和架构的 LabHub 工具包。",
                   "Connect the Hub and the other computer to the same tailnet. On the other computer, extract the LabHub package for its operating system and architecture."))
            step(L("启动设备采集器", "Start the collector"),
                 L("在含有 labhub 的文件夹里打开终端。选择本机系统的命令，运行后保持终端打开。",
                   "Open a terminal in the folder containing labhub. Run the command for that computer and keep the terminal open."))
            command("macOS / Linux", "./labhub collector", id: "unix")
            command("Windows PowerShell", #".\labhub.exe collector"#, id: "windows")
            step(L("在汇总端选中设备", "Select the device on the Hub"),
                 L("在汇总端本机打开控制台，进入「Tailscale 设备」，勾选并保存。收到第一次采样后，可在「多设备总览」查看指标。局域网配对和后台启动步骤见 GitHub 使用指南。",
                   "On the Hub computer, open Tailscale Devices in the console, select the device, and save. Its metrics appear in Overview after the first sample. The guide also covers LAN pairing and running in the background."))
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func step(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func option(_ title: String, _ detail: String, icon: String, id: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title2).foregroundStyle(Color.accentColor)
                    .frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 5)
                Image(systemName: "chevron.forward")
                    .font(.callout.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityIdentifier(id)
    }

    private func command(_ platform: String, _ value: String, id: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(platform).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            }
            Spacer()
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(value, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .help(L("复制命令", "Copy command"))
            .accessibilityLabel(L("复制 \(platform) 命令", "Copy the \(platform) command"))
            .accessibilityIdentifier("gettingStarted.copy.\(id)")
        }
        .padding(9)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
    }
}
