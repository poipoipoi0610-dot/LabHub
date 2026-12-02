import SwiftUI
import Charts

// Use the property wrapper available on macOS 13, including Command Line Tools builds.
typealias ViewState<Value> = SwiftUI.State<Value>

final class ConsoleStore: ObservableObject {
    struct State {
        var fleet: Fleet?
        var stale = true
        var error: String?
        var receivedAt: Date?
        var connectionRevision = 0
        var configured = false
        var refreshing = false
        var unreadAlerts = Set<DeviceAlert.ID>()
    }
    @Published private(set) var state = State()

    func update(fleet: Fleet?, stale: Bool, error: String?, receivedAt: Date?, configured: Bool, refreshing: Bool, connectionRevision: Int, unreadAlerts: Set<DeviceAlert.ID>) {
        dispatchPrecondition(condition: .onQueue(.main))
        state = State(fleet: fleet, stale: stale, error: error, receivedAt: receivedAt,
                      connectionRevision: connectionRevision, configured: configured, refreshing: refreshing, unreadAlerts: unreadAlerts)
    }
}

private enum ConsolePage: Hashable {
    case overview, alerts, tailscale, lan, device(String)
}

extension Device {
    func statusColor(stale: Bool) -> Color {
        guard !stale else { return .secondary }
        switch status {
        case "online": return Color(nsColor: .systemGreen)
        case "collector_unavailable", "metrics_unavailable", "discovery_unavailable": return Color(nsColor: .systemOrange)
        default: return .secondary
        }
    }

    func uptimeLabel(stale: Bool) -> String {
        guard let duration = snapshot?.uptimeText else { return L("开机时长 未提供", "Uptime unavailable") }
        let qualifier = stale || status != "online" ? L("（上次采样）", " (last sample)") : ""
        return L("开机时长 \(duration)\(qualifier)", "Uptime \(duration)\(qualifier)")
    }
}

private extension Image {
    static let linuxMark = bundledMark("Linux", fallback: "desktopcomputer")
    static let windowsMark = bundledMark("Windows", fallback: "desktopcomputer")
    // Original transparent mark from the Tailscale media kit: https://tailscale.com/press
    static let tailscaleMark = bundledMark("Tailscale", fallback: "circle.grid.3x3.fill")

    private static func bundledMark(_ name: String, fallback: String) -> Image {
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "DeviceIcons"),
              let image = NSImage(contentsOf: url) else { return Image(systemName: fallback) }
        return Image(nsImage: image)
    }

    func templateIcon(size: CGFloat) -> some View {
        renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct DeviceSystemIcon: View {
    let system: DeviceSystem
    let size: CGFloat

    private var image: Image {
        switch system {
        case .apple: return Image(systemName: "apple.logo")
        case .linux: return .linuxMark
        case .windows: return .windowsMark
        case .other: return Image(systemName: "desktopcomputer")
        }
    }

    var body: some View {
        image.templateIcon(size: size)
    }
}

private func memorySize(_ value: UInt64) -> String {
    let units = ["B", "KiB", "MiB", "GiB", "TiB"]
    var size = Double(value)
    var index = 0
    while size >= 1024 && index < units.count - 1 {
        size /= 1024
        index += 1
    }
    return "\(size.formatted(.number.precision(.fractionLength(0...1)).locale(AppLanguage.current.locale))) \(units[index])"
}

func percent(_ value: Double) -> String {
    (value / 100).formatted(.percent.precision(.fractionLength(0)).locale(AppLanguage.current.locale))
}

extension GPU {
    var memoryPercentText: String? {
        guard let usage = memoryPercent else { return nil }
        if usage > 0 && usage < 1 { return "<1%" }
        if usage > 99 && usage < 100 { return ">99%" }
        return percent(usage)
    }

    var comparisonMemory: String {
        if memoryKind == "unified" {
            return memoryTotal > 0 ? L("共享 ", "Shared ") + memorySize(memoryTotal) : L("统一内存", "Unified memory")
        }
        if memoryUsedKnown && memoryTotal > 0 {
            return "\(memorySize(memoryUsed)) / \(memorySize(memoryTotal))"
        }
        if memoryUsedKnown { return L("已用 ", "Used ") + memorySize(memoryUsed) }
        return memoryTotal > 0 ? L("容量 ", "Capacity ") + memorySize(memoryTotal) : "—"
    }
}

private enum ConsoleDate {
    static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    static let whole = ISO8601DateFormatter()
    static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        return fractional.date(from: value) ?? whole.date(from: value)
    }
    static func display(_ value: String?) -> String? {
        parse(value)?.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: AppLanguage.current.locale))
    }
}

struct ConsoleView: View {
    @AppStorage(AppLanguage.preferenceKey) private var language = AppLanguage.system.rawValue
    @ObservedObject var store: ConsoleStore
    let overviewLayout: OverviewLayout
    let tailSelection: TailSelectionStore
    let onRename: DeviceRenameAction
    let onAcknowledge: (DeviceAlert, Int) -> Void
    let onRefresh: () -> Void
    let onSettings: () -> Void
    let onGettingStarted: () -> Void
    @ViewState private var page: ConsolePage? = .overview
    @ViewState private var query = ""
    @ViewState private var arrangingCards = false
    @ViewState private var trendDeviceID = ""
    @ViewState private var renameTarget: DeviceNameTarget?
    private var state: ConsoleStore.State { store.state }
    private var devices: [Device] {
        (state.fleet?.devices ?? []).sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
    private var displayed: [Device] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return devices }
        return devices.filter { device in
            let terms = [device.name, device.sourceName, device.id, device.operatingSystem.displayName, device.snapshot?.hostname ?? ""] + (device.snapshot?.ips ?? device.discoveredIPs)
            return terms.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("搜索设备", "Search devices"), text: $query)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("console.search")
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L("清除搜索", "Clear search"))
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 7)

                List(selection: $page) {
                    Section(L("控制台", "Console")) {
                        Label(L("多设备总览", "Overview"), systemImage: "rectangle.grid.2x2").tag(ConsolePage.overview)
                            .accessibilityIdentifier("console.overview")
                        Label(L("状态提醒", "Alerts"), systemImage: "bell").badge(state.unreadAlerts.count).tag(ConsolePage.alerts)
                            .accessibilityIdentifier("console.alerts")
                        Label {
                            Text(L("Tailscale 设备", "Tailscale Devices"))
                        } icon: {
                            Image.tailscaleMark.templateIcon(size: 18)
                        }
                        .tag(ConsolePage.tailscale)
                        .accessibilityIdentifier("console.tailscale")
                        Label(L("局域网设备", "LAN Devices"), systemImage: "network")
                            .tag(ConsolePage.lan)
                            .accessibilityIdentifier("console.lan")
                    }
                    Section(L("设备", "Devices")) {
                        ForEach(displayed, id: \.id) { device in
                            Label {
                                Text(device.name)
                            } icon: {
                                DeviceSystemIcon(system: device.operatingSystem, size: 16)
                            }
                            .tag(ConsolePage.device(device.id))
                            .accessibilityValue(device.operatingSystem.displayName)
                            .help("\(device.name) · \(device.id)")
                            .accessibilityIdentifier("console.sidebar.device.\(device.id)")
                        }
                        if displayed.isEmpty {
                            Text(query.isEmpty ? L("暂无设备", "No devices") : L("没有匹配的设备", "No matching devices"))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .listStyle(.sidebar)
                Divider()
                HStack(spacing: 7) {
                    Image(systemName: "server.rack").foregroundStyle(.secondary)
                    Text(connectionText).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(action: onSettings) { Image(systemName: "gearshape") }
                        .buttonStyle(.borderless).help(L("设置", "Settings")).accessibilityLabel(L("设置", "Settings"))
                        .accessibilityIdentifier("console.settings")
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .navigationSplitViewColumnWidth(min: 155, ideal: 200, max: 260)
        } detail: {
            VStack(spacing: 0) {
                if page != .lan, state.fleet != nil, let message = state.error {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(L("连接异常 · \(message)", "Connection issue · \(message)")).font(.callout)
                        Spacer()
                        Button(L("连接设置", "Connection Settings"), action: onSettings).controlSize(.small)
                    }.padding(10).background(.bar)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if page != .lan && (page != .tailscale || !state.configured) { contentHeader }
                        if page == .lan {
                            LANDevicesView(fleet: state.stale ? nil : state.fleet, search: query) {
                                page = .device($0)
                            }
                        } else if !state.configured {
                            placeholder(L("连接到 LabHub", "Connect to LabHub"), symbol: "network", description: state.error ?? L("第一次使用？从这台 Mac 开始，或填写已有汇总端的地址与查看令牌。", "Get started with this Mac or connect using an existing Hub address and viewer token."), actionTitle: L("连接设置", "Connection Settings"), action: onSettings, showGuide: true)
                        } else if page == .tailscale {
                            TailscaleInventoryView(store: tailSelection, fleet: state.fleet, fleetUpdatedAt: state.receivedAt, onSaved: onRefresh)
                        } else if state.fleet == nil {
                            if let message = state.error {
                                placeholder(L("无法连接汇总端", "Unable to connect to the hub"), symbol: "exclamationmark.icloud", description: message, actionTitle: L("连接设置", "Connection Settings"), action: onSettings)
                            } else {
                                ProgressView(L("正在获取设备状态…", "Loading device status…")).frame(maxWidth: .infinity, minHeight: 210)
                            }
                        } else {
                            switch page {
                            case .alerts: alertPage
                            case .device(let id):
                                if let device = devices.first(where: { $0.id == id }) {
                                    ConsoleDeviceDetail(device: device, stale: state.stale, unread: state.unreadAlerts,
                                                        acknowledge: acknowledgeAction)
                                }
                            default: overview
                            }
                        }
                    }
                    .padding(.horizontal, 30).padding(.top, 24).padding(.bottom, 32)
                    .frame(maxWidth: 1200, alignment: .leading).frame(maxWidth: .infinity)
                }
                .id(page)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .id(language)
        .environment(\.locale, AppLanguage.current.locale)
        .sheet(item: $renameTarget) { target in
            DeviceNameEditor(store: store, target: target, onRename: onRename)
        }
        .onChange(of: state.connectionRevision) { _ in renameTarget = nil }
        .onChange(of: page) { _ in
            renameTarget = nil
            arrangingCards = false
        }
        .onChange(of: devices.map(\.id)) { ids in
            if case let .device(id) = page, !ids.contains(id) { page = .overview }
        }
    }

    private var connectionText: String {
        if !state.configured { return L("尚未连接", "Not connected") }
        if state.error != nil { return L("汇总端连接异常", "Hub connection issue") }
        if state.fleet?.demo == true { return L("演示模式", "Demo mode") }
        if state.fleet == nil { return L("正在连接汇总端", "Connecting to hub") }
        return state.stale ? L("等待汇总端更新", "Waiting for hub update") : L("汇总端已连接", "Connected to hub")
    }

    private var title: String {
        if page == .tailscale { return L("Tailscale 设备", "Tailscale Devices") }
        if case .alerts = page { return L("状态提醒", "Alerts") }
        if case let .device(id) = page { return devices.first { $0.id == id }?.name ?? L("设备详情", "Device Details") }
        return L("多设备总览", "Overview")
    }

    private var subtitle: String {
        if case let .device(id) = page, let device = devices.first(where: { $0.id == id }) {
            var parts = [device.operatingSystem.displayName]
            if let arch = device.snapshot?.arch, !arch.isEmpty { parts.append(arch) }
            parts.append(state.stale ? L("状态未知", "Status unknown") : device.statusLabel)
            return parts.joined(separator: "  ·  ")
        }
        guard let updated = state.receivedAt else { return connectionText }
        let time = updated.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: AppLanguage.current.locale))
        return state.stale ? L("上次同步 \(time) · 数据已过期", "Last synced \(time) · Data is stale") : L("上次同步 \(time)", "Last synced \(time)")
    }

    private var contentHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 29, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                if case let .device(id) = page, let device = devices.first(where: { $0.id == id }) {
                    if !device.customName.isEmpty {
                        Text(L("原始名称 · ", "Original name · ") + device.sourceName).font(.callout).foregroundStyle(.secondary)
                    }
                    Label(device.uptimeLabel(stale: state.stale), systemImage: "clock")
                        .font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("console.detail.uptime")
                }
            }
            Spacer(minLength: 8)
            if (page == .overview || page == nil) && (devices.count > 1 || arrangingCards) {
                Button { arrangingCards.toggle() } label: {
                    Label(arrangingCards ? L("完成", "Done") : L("排列卡片", "Arrange Cards"), systemImage: arrangingCards ? "checkmark" : "arrow.up.arrow.down")
                }
                .help(L("调整设备在总览中的顺序", "Change the order of devices in the overview")).accessibilityIdentifier("overview.order.edit")
            }
            if state.fleet?.canRename == true, case let .device(id) = page, let device = devices.first(where: { $0.id == id }) {
                Button {
                    renameTarget = DeviceNameTarget(device: device, connectionRevision: state.connectionRevision)
                } label: { Label(L("重命名", "Rename"), systemImage: "pencil") }
                .accessibilityIdentifier("console.rename")
            }
            Button(action: onRefresh) {
                Label(state.refreshing ? L("刷新中", "Refreshing") : L("刷新", "Refresh"), systemImage: "arrow.clockwise")
            }
            .disabled(!state.configured || state.refreshing)
            .help(L("立即刷新设备状态", "Refresh device status now")).accessibilityIdentifier("console.refresh")
        }
    }

    @ViewBuilder private var overview: some View {
        if devices.isEmpty {
            placeholder(L("接入第一台设备", "Add your first device"), symbol: "desktopcomputer", description: L("汇总端已连接。选择运行了采集器的 Tailscale 设备，或按快速入门配对这台电脑。", "Your Hub is connected. Select a Tailscale device running a collector, or follow Getting Started to pair this computer."), actionTitle: L("选择 Tailscale 设备", "Select Tailscale Devices"), action: { page = .tailscale }, showGuide: true)
        } else {
            ConsolePanel {
                HStack(spacing: 16) {
                    summary(L("全部设备", "All devices"), "\(devices.count)", "desktopcomputer")
                    Divider()
                    summary(L("在线设备", "Online"), state.stale ? "—" : "\(devices.filter { $0.status == "online" }.count)", "antenna.radiowaves.left.and.right")
                    Divider()
                    summary(L("未读提醒", "Unread alerts"), state.stale ? "—" : "\(state.unreadAlerts.count)", "bell")
                }.fixedSize(horizontal: false, vertical: true)
            }
            if displayed.isEmpty {
                Text(L("没有匹配的设备", "No matching devices")).foregroundStyle(.secondary)
            } else {
                OverviewGrid(layout: overviewLayout, devices: displayed, stale: state.stale, arranging: arrangingCards) {
                    page = .device($0)
                }
            }
            if let trendDevice = displayed.first(where: { $0.id == trendDeviceID }) ?? displayed.first(where: { !$0.history.isEmpty }) ?? displayed.first {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L("资源趋势", "Resource History")).font(.title3.weight(.semibold))
                        Spacer()
                        if displayed.count > 1 {
                            Picker(L("趋势设备", "Device history"), selection: Binding(get: { trendDevice.id }, set: { trendDeviceID = $0 })) {
                                ForEach(displayed, id: \.id) { device in Text(device.name).tag(device.id) }
                            }.labelsHidden().fixedSize()
                        } else {
                            Text(trendDevice.name).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    ConsolePanel { ResourceTrend(history: trendDevice.history) }
                }
            }
        }
    }

    private func summary(_ name: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(name, systemImage: icon).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 27, weight: .medium)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var acknowledgeAction: (DeviceAlert) -> Void {
        let revision = state.connectionRevision
        return { onAcknowledge($0, revision) }
    }

    @ViewBuilder private var alertPage: some View {
        let affected = devices.filter { !$0.alerts.isEmpty }
        if affected.isEmpty {
            if state.stale {
                placeholder(L("当前提醒状态未知", "Alert status unknown"), symbol: "exclamationmark.icloud", description: L("等待汇总端重新连接，以获取最新提醒。", "Alerts will update when the hub reconnects."))
            } else {
                placeholder(L("暂无状态提醒", "No active alerts"), symbol: "bell", description: devices.isEmpty ? L("设备接入后可在这里查看提醒。", "Device alerts will appear here.") : L("所有已接入设备当前均无提醒。", "All monitored devices are clear."))
            }
        } else {
            ForEach(affected, id: \.id) { device in
                ConsoleSection(device.name, note: state.stale ? L("上次同步", "Last sync") : device.statusLabel) {
                    ForEach(device.alerts) { alert in
                        if device.alerts.first?.id != alert.id { Divider() }
                        ConsoleAlertRow(alert: alert, unread: state.unreadAlerts.contains(alert.id),
                                        acknowledge: acknowledgeAction, openDevice: { page = .device(device.id) })
                    }
                }
            }
        }
    }

    private func placeholder(_ title: String, symbol: String, description: String, actionTitle: String? = nil, action: (() -> Void)? = nil, showGuide: Bool = false) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 35, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(description).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let actionTitle, let action {
                HStack {
                    Button(actionTitle, action: action)
                    if showGuide {
                        Button(L("快速入门", "Getting Started"), action: onGettingStarted)
                            .accessibilityIdentifier("console.gettingStarted")
                    }
                }.padding(.top, 4)
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 62)
    }
}

struct DeviceNameTarget: Identifiable {
    let device: Device
    let connectionRevision: Int
    var id: String { device.id }
}

typealias DeviceRenameAction = (DeviceNameTarget, DeviceNameChange, @escaping (Result<Void, Error>) -> Void) -> Void

private struct DeviceNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: ConsoleStore
    let target: DeviceNameTarget
    let onRename: DeviceRenameAction
    @ViewState private var draft: String
    @ViewState private var saving = false
    @ViewState private var error: String?
    @ViewState private var conflict: String?
    @FocusState private var focused: Bool

    init(store: ConsoleStore, target: DeviceNameTarget, onRename: @escaping DeviceRenameAction) {
        self.store = store
        self.target = target
        self.onRename = onRename
        _draft = ViewState(initialValue: target.device.name)
    }

    private var device: Device? {
        guard store.state.connectionRevision == target.connectionRevision else { return nil }
        return store.state.fleet?.devices.first { $0.id == target.id }
    }

    private var newAlias: String {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == device?.sourceName ? "" : trimmed
    }

    private var validation: String? {
        if draft.unicodeScalars.contains(where: {
            [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }) { return L("名称需为单行文本。", "Enter a name on a single line.") }
        if newAlias.unicodeScalars.count > 64 { return L("名称最多 64 个字符。", "Names can be up to 64 characters long.") }
        return nil
    }

    private var canSave: Bool {
        guard let device else { return false }
        return store.state.fleet?.canRename == true && !saving && validation == nil &&
               conflict != device.customName && newAlias != device.customName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("重命名设备", "Rename Device")).font(.title2.bold())
            TextField(L("显示名称", "Display name"), text: $draft).textFieldStyle(.roundedBorder).focused($focused)
                .disabled(saving).accessibilityIdentifier("rename.input").onSubmit { save() }
            if let device {
                Text(L("原始名称 · ", "Original name · ") + device.sourceName).font(.callout).foregroundStyle(.secondary)
                if device.customName != target.device.customName {
                    Text(L("当前显示名称已更新为「\(device.name)」，请核对后保存。", "The display name changed to “\(device.name)”. Review it before saving.")).font(.callout)
                }
            }
            if let message = validation ?? error {
                Text(message).font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("rename.message")
            }
            HStack {
                if let device, !device.customName.isEmpty {
                    Button(L("恢复原名", "Restore Original Name")) { draft = device.sourceName; error = nil }
                        .disabled(saving).accessibilityIdentifier("rename.restore")
                }
                Spacer()
                Button(L("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                    .accessibilityIdentifier("rename.cancel")
                Button(saving ? L("正在保存…", "Saving…") : L("保存", "Save")) { save() }.keyboardShortcut(.defaultAction)
                    .disabled(!canSave).accessibilityIdentifier("rename.save")
            }
        }
        .padding(22).frame(width: 390).interactiveDismissDisabled(saving)
        .onAppear { focused = true }
    }

    private func save() {
        guard canSave, let device else { return }
        saving = true
        error = nil
        let previous = device.customName
        onRename(target, DeviceNameChange(name: newAlias, previousName: previous)) { result in
            saving = false
            switch result {
            case .success: dismiss()
            case .failure(let issue):
                switch (issue as? HubResponseError)?.statusCode {
                case 409:
                    conflict = previous
                    error = L("名称已被其他客户端修改。请核对最新名称后再保存。", "Another client changed this name. Review the new name before saving.")
                case 403: error = L("请在汇总端本机修改设备名称。", "Rename devices on the computer running the hub.")
                case 404: error = L("汇总端找不到这台设备。", "The hub could not find this device.")
                case 400: error = L("汇总端未接受此名称，请修改后重试。", "The hub could not accept this name. Edit it and try again.")
                default: error = L("保存结果未确认。\(issue.localizedDescription)", "Unable to confirm the change. \(issue.localizedDescription)")
                }
            }
        }
    }
}

struct TailInventory: Decodable {
    struct Peer: Decodable, Identifiable {
        let id, name, os: String
        let sourceName: String?
        let ips: [String]
        let isSelf, online, selected, visible: Bool

        enum CodingKeys: String, CodingKey {
            case id, name, os, ips, online, selected, visible
            case isSelf = "self", sourceName = "source_name"
        }
    }
    let devices: [Peer]
    let discoveryError: String
    let canManage: Bool

    enum CodingKeys: String, CodingKey {
        case devices, discoveryError = "discovery_error", canManage = "can_manage"
    }
}

final class TailSelectionStore: ObservableObject {
    enum Activity { case loading, saving }
    @Published private(set) var revision = 0
    @Published private(set) var inventory: TailInventory?
    @Published private(set) var activity: Activity?
    private struct Feedback {
        let chinese: String
        let english: String
        init(_ chinese: String, _ english: String) { self.chinese = chinese; self.english = english }
        var text: String { L(chinese, english) }
    }
    @Published private var savedNotice: Feedback?
    @Published private var savedError: Feedback?
    var notice: String? { savedNotice?.text }
    var error: String? { savedError?.text }
    @Published private(set) var edits: [String: Bool] = [:]
    private var hub: URL?
    private var token = ""
    private var session: URLSession?
    private var task: URLSessionDataTask?

    func connect(to hub: URL, token: String, session: URLSession) {
        task?.cancel()
        task = nil
        self.hub = hub
        self.token = token
        self.session = session
        inventory = nil
        activity = nil
        edits = [:]
        savedError = nil
        savedNotice = nil
        revision += 1
    }

    var canEdit: Bool { inventory?.canManage == true && activity == nil && savedError == nil }

    func checked(_ peer: TailInventory.Peer) -> Bool { edits[peer.id] ?? peer.selected }

    func select(_ id: String, checked: Bool) {
        guard canEdit, let peer = inventory?.devices.first(where: { $0.id == id }) else { return }
        edits[id] = checked == peer.selected ? nil : checked
        savedNotice = nil
    }

    func discard() {
        edits = [:]
        savedNotice = nil
    }

    func refresh() { refresh(messageAfter: nil) }

    private func refresh(messageAfter: Feedback?) {
        guard activity == nil, let hub, let session else { return }
        activity = .loading
        let current = revision
        let request = URLRequest(url: hub.appendingPathComponent("api/tailscale/devices"))
        task = HubClient.send(request, token: token, session: session) { [weak self] (result: Result<TailInventory, Error>) in
            guard let self, self.revision == current else { return }
            self.task = nil
            self.activity = nil
            switch result {
            case .success(let next):
                // Keep only the user's explicit changes, relative to the new server selection.
                let previousEdits = self.edits
                self.edits = [:]
                if next.canManage {
                    for peer in next.devices {
                        if let wanted = previousEdits[peer.id], wanted != peer.selected { self.edits[peer.id] = wanted }
                    }
                }
                self.inventory = next
                self.savedError = nil
                if let messageAfter { self.savedNotice = messageAfter }
                if previousEdits.keys.contains(where: { id in !next.devices.contains(where: { $0.id == id }) }) {
                    self.savedNotice = Feedback("部分设备已不在列表中，请核对当前选择。", "Some devices have left the list. Review your selection.")
                }
            case .failure(let issue):
                self.savedError = (issue as? HubResponseError)?.statusCode == 404
                    ? Feedback("此汇总端尚未提供 Tailscale 设备列表。请升级汇总端。", "Update the hub to view its Tailscale devices.")
                    : Feedback("无法读取设备列表。\(issue.localizedDescription)", "Unable to load devices. \(issue.localizedDescription)")
            }
        }
    }

    func save(onSaved: @escaping () -> Void) {
        guard canEdit, !edits.isEmpty, let inventory, let hub, let session else { return }
        let ids = inventory.devices.filter(checked).map(\.id)
        let previous = inventory.devices.filter(\.selected).map(\.id)
        var request = URLRequest(url: hub.appendingPathComponent("api/tailscale/selection"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(["ids": ids, "previous_ids": previous])
        } catch {
            self.savedError = Feedback(error.localizedDescription, error.localizedDescription)
            return
        }
        let current = revision
        activity = .saving
        savedNotice = nil
        task = HubClient.send(request, token: token, session: session) { [weak self] (result: Result<TailInventory, Error>) in
            guard let self, self.revision == current else { return }
            self.task = nil
            self.activity = nil
            switch result {
            case .success(let next):
                self.inventory = next
                self.edits = [:]
                self.savedNotice = Feedback("监控选择已保存。", "Monitoring selection saved.")
                onSaved()
            case .failure(let issue):
                switch (issue as? HubResponseError)?.statusCode {
                case 409: self.refresh(messageAfter: Feedback("其他窗口已更新监控选择。已重新读取，请核对后再保存。", "Another window changed the monitoring selection. Review the updated list before saving."))
                case 400: self.refresh(messageAfter: Feedback("设备列表已变化，请核对后再保存。", "The device list has changed. Review it before saving."))
                case 403: self.refresh(messageAfter: Feedback("当前连接没有修改权限。请在汇总端本机管理监控设备。", "This connection is read-only. Manage monitored devices on the computer running the hub."))
                default: self.savedError = Feedback("未能确认保存结果，请刷新后重试。\(issue.localizedDescription)", "Unable to confirm the change. Refresh and try again. \(issue.localizedDescription)")
                }
            }
        }
    }
}

private struct TailscaleInventoryView: View {
    @ObservedObject var store: TailSelectionStore
    let fleet: Fleet?
    let fleetUpdatedAt: Date?
    let onSaved: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Tailscale 设备", "Tailscale Devices")).font(.system(size: 29, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text(L("已勾选的设备会出现在设备总览中。", "Selected devices appear in the overview.")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { store.refresh() } label: { Label(L("刷新", "Refresh"), systemImage: "arrow.clockwise") }
                    .disabled(store.activity != nil).accessibilityIdentifier("tailscale.refresh")
            }
            if let error = store.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            if let catalog = store.inventory {
                if !catalog.discoveryError.isEmpty {
                    Label(localizedCollectorMessage(catalog.discoveryError), systemImage: "info.circle").foregroundStyle(.secondary)
                }
                if catalog.canManage {
                    HStack {
                        Text(L("已勾选 \(catalog.devices.filter(store.checked).count) 台", "\(catalog.devices.filter(store.checked).count) selected")).font(.callout)
                        Spacer()
                        if !store.edits.isEmpty {
                            Button(L("撤销更改", "Discard Changes")) { store.discard() }.disabled(store.activity != nil)
                        }
                        Button(store.activity == .saving ? L("正在保存…", "Saving…") : L("保存选择", "Save Selection")) { store.save(onSaved: onSaved) }
                            .buttonStyle(.borderedProminent).disabled(!store.canEdit || store.edits.isEmpty)
                            .accessibilityIdentifier("tailscale.save")
                    }
                    if store.edits.values.contains(false) {
                        Label(L("保存后，汇总端将移除取消监控设备的最近一次采样和历史趋势。", "Saving removes stored samples and history for devices you deselect."), systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if fleet?.demo != true {
                    Label(L("只读。要修改监控选择，请在运行汇总端的电脑上使用本机地址连接。", "To change which devices are monitored, connect to the hub from its own computer using its local address."), systemImage: "lock")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let notice = store.notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                ConsoleSection(L("网络设备", "Network Devices"), note: L("\(catalog.devices.count) 台", "\(catalog.devices.count)")) {
                    if catalog.devices.isEmpty {
                        Text(L("暂无可显示的设备。", "No devices to show.")).foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(catalog.devices.enumerated()), id: \.element.id) { index, peer in
                            if index > 0 { Divider() }
                            peerRow(peer, catalog: catalog)
                        }
                    }
                }
            } else if store.activity == .loading {
                ProgressView(L("正在读取设备列表…", "Loading devices…")).frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .onAppear { store.refresh() }
        .onChange(of: store.revision) { _ in store.refresh() }
        .onChange(of: fleetUpdatedAt) { _ in
            if store.edits.isEmpty && store.error == nil { store.refresh() }
        }
    }

    private func peerRow(_ peer: TailInventory.Peer, catalog: TailInventory) -> some View {
        let networkKnown = store.error == nil && catalog.discoveryError.isEmpty
        let network = !networkKnown ? L("网络状态未知", "Network status unknown") : !peer.visible ? L("当前不可见", "Not visible") : peer.online ? L("网络在线", "Online") : L("网络离线", "Offline")
        let deviceStatus = fleet?.devices.first { $0.id == "ts:" + peer.id }?.statusLabel
        let source = peer.sourceName.flatMap { $0 != peer.name ? $0 : nil }
        let system = DeviceSystem(peer.os)
        let metadata = [source, system.displayName].compactMap { $0 } + peer.ips
        return HStack(spacing: 12) {
            Toggle(peer.name, isOn: Binding(get: { store.checked(peer) }, set: { store.select(peer.id, checked: $0) }))
                .toggleStyle(.checkbox).labelsHidden().disabled(!store.canEdit)
                .accessibilityLabel(L("监控 ", "Monitor ") + peer.name).accessibilityIdentifier("tailscale.peer." + peer.id)
            DeviceSystemIcon(system: system, size: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(peer.name + (peer.isSelf ? L("（汇总端本机）", " (hub)") : "")).font(.headline)
                Text(metadata.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(networkKnown && peer.visible && peer.online ? Color(nsColor: .systemGreen) : Color.secondary)
                        .frame(width: 6, height: 6)
                    Text(network)
                }
                if peer.selected { Text(L("监控 · ", "Monitoring · ") + (deviceStatus ?? L("等待采集", "Waiting for metrics"))).font(.caption) }
            }.font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct GraphicsMemoryMeter: View {
    let gpu: GPU
    let number: Int?
    let historical: Bool

    private var tint: Color { historical ? .secondary : Color(nsColor: .systemIndigo) }
    private var model: String { number.map { "GPU \($0) · \(gpu.name)" } ?? gpu.name }
    private var reading: (label: String, amount: String?, detail: String) {
        let total = gpu.memoryTotal > 0 ? memorySize(gpu.memoryTotal) : nil
        if gpu.memoryKind == "unified" { return (L("统一内存", "Unified memory"), total, L("CPU 与 GPU 共享", "Shared by CPU and GPU")) }
        if gpu.memoryUsedKnown {
            return (L("已用显存", "VRAM used"), memorySize(gpu.memoryUsed), total.map { "/ " + $0 } ?? L("总容量未提供", "Capacity unavailable"))
        }
        return (L("显存容量", "VRAM capacity"), total, L("用量未提供", "Usage unavailable"))
    }

    var body: some View {
        let value = reading
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label(value.label, systemImage: "rectangle.3.group")
                    .font(.callout.weight(.semibold)).foregroundStyle(tint).fixedSize()
                Spacer(minLength: 0)
                Text(model).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true).help(model)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let amount = value.amount {
                    Text(amount).font(.system(size: 21, weight: .semibold)).monospacedDigit().fixedSize()
                }
                Text(value.detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer(minLength: 2)
                if let usage = gpu.memoryPercentText {
                    Text(usage).font(.callout.weight(.semibold)).foregroundStyle(tint).monospacedDigit()
                }
            }
            if let usage = gpu.memoryPercent {
                GeometryReader { track in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(tint).frame(width: track.size.width * CGFloat(usage / 100))
                    }
                }.frame(height: 6).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct FleetDeviceCard: View {
    let device: Device
    let stale: Bool
    let arranging: Bool

    var body: some View {
        ConsolePanel {
            HStack(spacing: 9) {
                DeviceSystemIcon(system: device.operatingSystem, size: 20)
                    .frame(width: 30, height: 30)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.headline).lineLimit(2)
                    let address = device.discoveredIPs.first ?? device.orderedAddresses.first ?? device.id
                    Text("\(device.operatingSystem.displayName) · \(address)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                StatusMark(device: device, stale: stale).fixedSize()
                if arranging {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            if !arranging, let snapshot = device.snapshot {
                let historical = stale || device.status != "online"
                if snapshot.gpus.isEmpty {
                    valueRow(L("显存", "VRAM"), value: L("未提供", "Unavailable"))
                } else {
                    ForEach(Array(snapshot.gpus.enumerated()), id: \.offset) { index, gpu in
                        GraphicsMemoryMeter(gpu: gpu, number: snapshot.gpus.count > 1 ? index + 1 : nil,
                                            historical: historical)
                    }
                }
                Divider()
                HStack(spacing: 16) {
                    meter("CPU", value: snapshot.cpuPercent, tint: historical ? .secondary : .accentColor)
                    meter(L("内存", "Memory"), value: snapshot.memory.total > 0 ? snapshot.memory.percent : nil,
                          tint: historical ? .secondary : Color(nsColor: .systemTeal))
                        .help(L("已用 \(memorySize(snapshot.memory.used)) / \(memorySize(snapshot.memory.total))", "\(memorySize(snapshot.memory.used)) of \(memorySize(snapshot.memory.total)) used"))
                }
                if let disk = snapshot.overviewDisk {
                    valueRow(L("磁盘可用 · \(disk.overviewName)", "Disk free · \(disk.overviewName)"), value: diskCapacity(disk.free))
                        .help(disk.overviewDescription)
                } else {
                    valueRow(L("磁盘可用", "Disk free"), value: L("未提供", "Unavailable")).help(L("未上报可用于总览的本地存储卷", "No local storage volume reported for the overview"))
                }
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                    Text(device.uptimeLabel(stale: stale))
                    if historical && snapshot.uptimeText == nil { Text(L("· 上次采样", "· Last sample")) }
                }.font(.caption).foregroundStyle(.secondary)
            } else if !arranging {
                Text(L("尚无采样", "No samples yet")).font(.callout).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func meter(_ label: String, value: Double?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 3)
                Text(value.map(percent) ?? "—").fontWeight(.semibold).monospacedDigit()
            }.font(.callout)
            ProgressView(value: min(100, max(0, value ?? 0)), total: 100)
                .tint(tint).controlSize(.small).opacity(value == nil ? 0 : 1).accessibilityHidden(true)
        }.frame(maxWidth: .infinity)
    }

    private func valueRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing).layoutPriority(1)
        }.font(.callout)
    }
}

private struct StatusMark: View {
    let device: Device
    let stale: Bool
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(device.statusColor(stale: stale))
                .frame(width: 6, height: 6)
            Text(stale ? L("状态未知", "Status unknown") : device.statusLabel)
        }.font(.callout).foregroundStyle(.secondary)
    }
}

private struct AlertSymbol: View {
    let alert: DeviceAlert
    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(alert.level == "critical" ? Color(nsColor: .systemRed) : Color(nsColor: .systemOrange))
            .accessibilityLabel(alert.level == "critical" ? L("严重", "Critical") : L("提醒", "Warning"))
    }
}

private struct ConsoleAlertRow: View {
    let alert: DeviceAlert
    let unread: Bool
    let acknowledge: (DeviceAlert) -> Void
    var openDevice: (() -> Void)? = nil

    private var message: some View {
        HStack(spacing: 8) {
            AlertSymbol(alert: alert)
            Text(alert.displayMessage).multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            if openDevice != nil {
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    var body: some View {
        HStack(spacing: 12) {
            if let openDevice {
                Button(action: openDevice) { message }.buttonStyle(.plain).help(L("查看设备详情", "View device details"))
            } else { message }
            if unread {
                Button(L("知道了", "Mark as Read")) { acknowledge(alert) }
                    .controlSize(.small).fixedSize()
                    .accessibilityHint(L("将这条提醒标为已读", "Mark this alert as read"))
                    .accessibilityIdentifier("console.alert.acknowledge")
            } else {
                Label(L("已读", "Read"), systemImage: "checkmark").font(.callout).foregroundStyle(.secondary).fixedSize()
            }
        }
    }
}

private struct ConsolePanel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.7))
    }
}

private struct ConsoleSection<Content: View>: View {
    let title: String
    let note: String?
    @ViewBuilder let content: () -> Content
    init(_ title: String, note: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.note = note
        self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
            }
            ConsolePanel(content: content)
        }
    }
}

private enum TrendMetric: String, CaseIterable {
    case cpu, memory, disk
    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L("内存", "Memory")
        case .disk: return L("硬盘", "Disk")
        }
    }
    func value(_ sample: HistoryPoint) -> Double {
        switch self {
        case .cpu: return sample.cpuPercent
        case .memory: return sample.memoryPercent
        case .disk: return sample.diskPercent
        }
    }
    var description: String {
        switch self {
        case .cpu: return L("CPU 使用率", "CPU usage")
        case .memory: return L("内存使用率", "Memory usage")
        case .disk: return L("最高磁盘使用率", "Highest disk usage")
        }
    }
}

private struct ResourceTrend: View {
    let history: [HistoryPoint]
    @ViewState private var metric: TrendMetric = .cpu
    private struct Sample {
        let date: Date
        let value: Double
    }
    var body: some View {
        let samples = history.compactMap { sample -> Sample? in
            guard let date = ConsoleDate.parse(sample.timestamp) else { return nil }
            return Sample(date: date, value: metric.value(sample))
        }
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(metric.description).font(.callout).foregroundStyle(.secondary)
                    Text(samples.last.map { percent($0.value) } ?? "—")
                        .font(.system(size: 24, weight: .medium)).monospacedDigit()
                }
                Spacer()
                Picker(L("趋势指标", "Metric"), selection: $metric) {
                    ForEach(TrendMetric.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if samples.count > 1 {
                Chart(samples, id: \.date) { sample in
                    LineMark(x: .value(L("时间", "Time"), sample.date), y: .value(metric.description, sample.value))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(Color.accentColor)
                }
                .chartYScale(domain: 0...100)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                        AxisGridLine()
                        AxisValueLabel { if let v = value.as(Int.self) { Text("\(v)%") } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisValueLabel(format: .dateTime.hour().minute())
                    }
                }
                .frame(height: 112).accessibilityLabel(metric.description + L("历史趋势", " history"))
            } else {
                Text(samples.isEmpty ? L("等待设备上报历史采样。", "Waiting for device history.") : L("已收到首个采样，下一次采样后可查看趋势。", "First sample received. History will appear after the next sample."))
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 55)
            }
        }
    }
}

private struct ConsoleDeviceDetail: View {
    let device: Device
    let stale: Bool
    let unread: Set<DeviceAlert.ID>
    let acknowledge: (DeviceAlert) -> Void

    var body: some View {
        if stale || device.status != "online", device.snapshot != nil {
            Label(L("以下为最近一次上报的数据", "Showing the last reported sample"), systemImage: "clock").font(.callout).foregroundStyle(.secondary)
        }
        if !device.alerts.isEmpty {
            ConsoleSection(L("状态提醒", "Alerts")) {
                ForEach(device.alerts) { alert in
                    ConsoleAlertRow(alert: alert, unread: unread.contains(alert.id), acknowledge: acknowledge)
                }
            }
        }
        if let snapshot = device.snapshot {
            graphics(snapshot)
            ConsoleSection(L("资源使用", "Resource Usage")) {
                HStack(spacing: 22) {
                    meter(L("CPU 使用率", "CPU usage"), value: snapshot.cpuPercent)
                    Divider()
                    meter(L("内存使用率", "Memory usage"), value: snapshot.memory.total > 0 ? snapshot.memory.percent : nil,
                          detail: snapshot.memory.total > 0 ? "\(memorySize(snapshot.memory.used)) / \(memorySize(snapshot.memory.total))" : nil)
                }.fixedSize(horizontal: false, vertical: true)
            }
            ConsoleSection(L("资源趋势", "Resource History")) { ResourceTrend(history: device.history) }
            storage(snapshot)
            network(snapshot)
            if !snapshot.temperatures.isEmpty {
                ConsoleSection(L("温度传感器", "Temperature Sensors")) {
                    ForEach(Array(snapshot.temperatures.enumerated()), id: \.offset) { _, item in
                        detailRow(item.sensor, "\(item.celsius.formatted(.number.precision(.fractionLength(0...1)).locale(AppLanguage.current.locale))) °C")
                    }
                }
            }
            if !snapshot.warnings.isEmpty {
                ConsoleSection(L("采集说明", "Collector Notes")) {
                    ForEach(Array(snapshot.warnings.enumerated()), id: \.offset) { _, warning in
                        Text(localizedCollectorMessage(warning)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        } else {
            ConsoleSection(device.id.hasPrefix("ts:") ? L("等待采集数据", "Waiting for metrics") : L("等待设备上报", "Waiting for the device")) {
                if device.id.hasPrefix("ts:") {
                    Text(L("汇总端从这台设备的 LabHub 采集器读取硬件数据。", "The hub reads hardware metrics from the LabHub collector on this device.")).foregroundStyle(.secondary)
                    if let os = device.discoveredOS { detailRow(device.discoveryLabel, DeviceSystem(os).displayName) }
                    if !device.discoveredIPs.isEmpty { detailRow(L("Tailscale 地址", "Tailscale addresses"), device.discoveredIPs.joined(separator: "\n")) }
                } else {
                    Text(L("设备首次上报后，资源使用、存储空间与网络数据将显示在这里。", "Resource usage, storage, and network activity will appear after the first report.")).foregroundStyle(.secondary)
                }
                detailRow(L("设备标识", "Device ID"), device.id)
            }
        }
    }

    private func meter(_ label: String, value: Double?, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value.map(percent) ?? "—").font(.system(size: 24, weight: .medium)).monospacedDigit()
            if let value { ProgressView(value: min(100, max(0, value)), total: 100).accessibilityLabel(label) }
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func storage(_ snapshot: Snapshot) -> some View {
        ConsoleSection(L("硬盘空间", "Storage"), note: L("\(snapshot.disks.count) 个卷", snapshot.disks.count == 1 ? "1 volume" : "\(snapshot.disks.count) volumes")) {
            if snapshot.disks.isEmpty { Text(L("未收到磁盘容量数据。", "No storage data reported.")).foregroundStyle(.secondary) }
            ForEach(Array(snapshot.disks.enumerated()), id: \.offset) { index, disk in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline) {
                        Label(disk.displayName, systemImage: "internaldrive").font(.headline)
                        Spacer()
                        Text(L("可用 \(diskCapacity(disk.free))", "\(diskCapacity(disk.free)) free")).monospacedDigit().fixedSize()
                    }
                    ProgressView(value: min(100, max(0, disk.percent)), total: 100)
                        .accessibilityLabel(L("磁盘已用 \(percent(disk.percent))", "\(percent(disk.percent)) of disk space used"))
                    HStack(alignment: .firstTextBaseline) {
                        if disk.path != disk.displayName { Text(disk.path).textSelection(.enabled) }
                        Spacer()
                        Text(L("总容量 \(diskCapacity(disk.total)) · 已用 \(percent(disk.percent))", "\(diskCapacity(disk.total)) total · \(percent(disk.percent)) used")).fixedSize()
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func graphics(_ snapshot: Snapshot) -> some View {
        ConsoleSection(L("显存与 GPU", "GPU & VRAM")) {
            if snapshot.gpus.isEmpty { Text(L("设备未提供 GPU 数据。", "No GPU data reported.")).foregroundStyle(.secondary) }
            ForEach(Array(snapshot.gpus.enumerated()), id: \.offset) { index, gpu in
                if index > 0 { Divider() }
                GraphicsMemoryMeter(gpu: gpu, number: snapshot.gpus.count > 1 ? index + 1 : nil,
                                    historical: stale || device.status != "online")
                if let usage = gpu.utilizationPercent { detailRow(L("GPU 使用率", "GPU utilization"), percent(usage)) }
                if let temp = gpu.temperatureC { detailRow(L("温度", "Temperature"), "\(temp.formatted(.number.precision(.fractionLength(0...1)).locale(AppLanguage.current.locale))) °C") }
            }
        }
    }

    private func network(_ snapshot: Snapshot) -> some View {
        ConsoleSection(L("设备与网络", "Device & Network")) {
            detailRow(L("设备标识", "Device ID"), device.id)
            if let hostname = snapshot.hostname, !hostname.isEmpty { detailRow(L("主机名", "Hostname"), hostname) }
            detailRow(L("IP 地址", "IP addresses"), snapshot.ips.isEmpty ? L("未提供", "Unavailable") : snapshot.ips.joined(separator: "\n"))
            if let net = snapshot.network {
                detailRow(L("累计接收", "Data received"), memorySize(net.recvBytes))
                detailRow(L("累计发送", "Data sent"), memorySize(net.sentBytes))
            }
            if let timestamp = ConsoleDate.display(snapshot.timestamp) { detailRow(L("采样时间", "Sample time"), timestamp) }
            if let timestamp = ConsoleDate.display(device.lastSeen) { detailRow(L("上次上报", "Last report"), timestamp) }
        }
    }

    private func detailRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(key).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
