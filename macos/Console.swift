import SwiftUI
import Charts

// Use the property wrapper available on macOS 13, including Command Line Tools builds.
private typealias ViewState<Value> = SwiftUI.State<Value>

final class ConsoleStore: ObservableObject {
    struct State {
        var fleet: Fleet?
        var stale = true
        var error: String?
        var receivedAt: Date?
        var connectionRevision = 0
        var configured = false
        var refreshing = false
    }
    @Published private(set) var state = State()

    func update(fleet: Fleet?, stale: Bool, error: String?, receivedAt: Date?, configured: Bool, refreshing: Bool, connectionRevision: Int) {
        dispatchPrecondition(condition: .onQueue(.main))
        state = State(fleet: fleet, stale: stale, error: error, receivedAt: receivedAt,
                      connectionRevision: connectionRevision, configured: configured, refreshing: refreshing)
    }
}

private enum ConsolePage: Hashable {
    case overview, alerts, tailscale, device(String)
}

extension Device {
    func uptimeLabel(stale: Bool) -> String {
        guard let duration = snapshot?.uptimeText else { return "开机时长 未提供" }
        let qualifier = stale || status != "online" ? "（上次采样）" : ""
        return "开机时长 \(duration)\(qualifier)"
    }
}

private func osName(_ os: String?) -> String {
    switch os?.lowercased() {
    case "darwin", "macos": return "macOS"
    case "linux": return "Linux"
    case "windows": return "Windows"
    default: return os ?? "系统未知"
    }
}

private func deviceSymbol(_ device: Device) -> String {
    switch device.operatingSystem?.lowercased() {
    case "darwin", "macos": return device.sourceName.localizedCaseInsensitiveContains("mini") ? "macmini" : "desktopcomputer"
    case "linux": return "server.rack"
    case "windows": return "pc"
    default: return "desktopcomputer"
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
    return "\(size.formatted(.number.precision(.fractionLength(0...1)))) \(units[index])"
}

private func percent(_ value: Double) -> String {
    (value / 100).formatted(.percent.precision(.fractionLength(0)))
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
        parse(value)?.formatted(date: .abbreviated, time: .standard)
    }
}

struct ConsoleView: View {
    @ObservedObject var store: ConsoleStore
    let tailSelection: TailSelectionStore
    let onRename: DeviceRenameAction
    let onRefresh: () -> Void
    let onSettings: () -> Void
    @ViewState private var page: ConsolePage? = .overview
    @ViewState private var query = ""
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
            let terms = [device.name, device.sourceName, device.id, osName(device.operatingSystem), device.snapshot?.hostname ?? ""] + (device.snapshot?.ips ?? device.discoveredIPs)
            return terms.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }
    private var alertCount: Int { devices.reduce(0) { $0 + $1.alerts.count } }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索设备", text: $query)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("console.search")
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 7)

                List(selection: $page) {
                    Section("控制台") {
                        Label("设备总览", systemImage: "rectangle.grid.2x2").tag(ConsolePage.overview)
                            .accessibilityIdentifier("console.overview")
                        Label("状态提醒", systemImage: "bell").badge(alertCount).tag(ConsolePage.alerts)
                            .accessibilityIdentifier("console.alerts")
                        Label("Tailscale 设备", systemImage: "network").tag(ConsolePage.tailscale)
                            .accessibilityIdentifier("console.tailscale")
                    }
                    Section("设备") {
                        ForEach(displayed, id: \.id) { device in
                            Label(device.name, systemImage: deviceSymbol(device)).tag(ConsolePage.device(device.id))
                                .help("\(device.name) · \(device.id)")
                                .accessibilityIdentifier("console.sidebar.device.\(device.id)")
                        }
                        if displayed.isEmpty {
                            Text(query.isEmpty ? "暂无设备" : "没有匹配的设备")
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
                        .buttonStyle(.borderless).help("设置").accessibilityLabel("设置")
                        .accessibilityIdentifier("console.settings")
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .navigationSplitViewColumnWidth(min: 155, ideal: 200, max: 260)
        } detail: {
            VStack(spacing: 0) {
                if state.fleet != nil, let message = state.error {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("连接异常 · \(message)").font(.callout)
                        Spacer()
                        Button("连接设置", action: onSettings).controlSize(.small)
                    }.padding(10).background(.bar)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if page != .tailscale || !state.configured { contentHeader }
                        if !state.configured {
                            placeholder("连接到 LabHub", symbol: "network", description: "在连接设置中填写汇总端地址和查看令牌。", actionTitle: "连接设置", action: onSettings)
                        } else if page == .tailscale {
                            TailscaleInventoryView(store: tailSelection, fleet: state.fleet, fleetUpdatedAt: state.receivedAt, onSaved: onRefresh)
                        } else if state.fleet == nil {
                            if let message = state.error {
                                placeholder("无法连接汇总端", symbol: "exclamationmark.icloud", description: message, actionTitle: "连接设置", action: onSettings)
                            } else {
                                ProgressView("正在获取设备状态…").frame(maxWidth: .infinity, minHeight: 210)
                            }
                        } else {
                            switch page {
                            case .alerts: alertPage
                            case .device(let id):
                                if let device = devices.first(where: { $0.id == id }) {
                                    ConsoleDeviceDetail(device: device, stale: state.stale)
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
        .sheet(item: $renameTarget) { target in
            DeviceNameEditor(store: store, target: target, onRename: onRename)
        }
        .onChange(of: state.connectionRevision) { _ in renameTarget = nil }
        .onChange(of: page) { _ in renameTarget = nil }
        .onChange(of: devices.map(\.id)) { ids in
            if case let .device(id) = page, !ids.contains(id) { page = .overview }
        }
    }

    private var connectionText: String {
        if !state.configured { return "尚未连接" }
        if state.error != nil { return "汇总端连接异常" }
        if state.fleet?.demo == true { return "演示模式" }
        if state.fleet == nil { return "正在连接汇总端" }
        return state.stale ? "等待汇总端更新" : "汇总端已连接"
    }

    private var title: String {
        if page == .tailscale { return "Tailscale 设备" }
        if case .alerts = page { return "状态提醒" }
        if case let .device(id) = page { return devices.first { $0.id == id }?.name ?? "设备详情" }
        return "设备总览"
    }

    private var subtitle: String {
        if case let .device(id) = page, let device = devices.first(where: { $0.id == id }) {
            var parts = [osName(device.operatingSystem)]
            if let arch = device.snapshot?.arch, !arch.isEmpty { parts.append(arch) }
            parts.append(state.stale ? "状态未知" : device.statusLabel)
            return parts.joined(separator: "  ·  ")
        }
        guard let updated = state.receivedAt else { return connectionText }
        let time = updated.formatted(date: .omitted, time: .standard)
        return state.stale ? "上次同步 \(time) · 数据已过期" : "上次同步 \(time)"
    }

    private var contentHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 29, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                if case let .device(id) = page, let device = devices.first(where: { $0.id == id }) {
                    if !device.customName.isEmpty {
                        Text("原始名称 · " + device.sourceName).font(.callout).foregroundStyle(.secondary)
                    }
                    Label(device.uptimeLabel(stale: state.stale), systemImage: "clock")
                        .font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("console.detail.uptime")
                }
            }
            Spacer(minLength: 8)
            if state.fleet?.canRename == true, case let .device(id) = page, let device = devices.first(where: { $0.id == id }) {
                Button {
                    renameTarget = DeviceNameTarget(device: device, connectionRevision: state.connectionRevision)
                } label: { Label("重命名", systemImage: "pencil") }
                .accessibilityIdentifier("console.rename")
            }
            Button(action: onRefresh) {
                Label(state.refreshing ? "刷新中" : "刷新", systemImage: "arrow.clockwise")
            }
            .disabled(!state.configured || state.refreshing)
            .help("立即刷新设备状态").accessibilityIdentifier("console.refresh")
        }
    }

    @ViewBuilder private var overview: some View {
        if devices.isEmpty {
            placeholder("暂无已接入的设备", symbol: "desktopcomputer", description: "设备与汇总端配对后，会显示在这里。")
        } else {
            ConsolePanel {
                HStack(spacing: 16) {
                    summary("全部设备", "\(devices.count)", "desktopcomputer")
                    Divider()
                    summary("在线设备", state.stale ? "—" : "\(devices.filter { $0.status == "online" }.count)", "antenna.radiowaves.left.and.right")
                    Divider()
                    summary("状态提醒", state.stale ? "—" : "\(alertCount)", "bell")
                }.fixedSize(horizontal: false, vertical: true)
            }
            ConsoleSection("设备", note: query.isEmpty ? nil : "匹配 \(displayed.count) 台") {
                if displayed.isEmpty {
                    Text("没有匹配的设备").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(displayed.enumerated()), id: \.element.id) { index, device in
                        if index > 0 { Divider() }
                        Button { page = .device(device.id) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: deviceSymbol(device)).font(.system(size: 23))
                                    .foregroundStyle(.secondary).frame(width: 40, height: 40)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(device.name).font(.headline)
                                    Text("\(osName(device.operatingSystem)) · \(device.uptimeLabel(stale: state.stale))")
                                        .font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                if let snapshot = device.snapshot {
                                    VStack(alignment: .trailing, spacing: 4) {
                                        Text("CPU  \(percent(snapshot.cpuPercent))")
                                        Text(snapshot.memory.total > 0 ? "内存  \(percent(snapshot.memory.percent))" : "内存  —")
                                    }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                                StatusMark(device: device, stale: state.stale).padding(.leading, 6)
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityIdentifier("console.open.\(device.id)")
                    }
                }
            }
            if let trendDevice = displayed.first(where: { $0.id == trendDeviceID }) ?? displayed.first(where: { !$0.history.isEmpty }) ?? displayed.first {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("资源趋势").font(.title3.weight(.semibold))
                        Spacer()
                        if displayed.count > 1 {
                            Picker("趋势设备", selection: Binding(get: { trendDevice.id }, set: { trendDeviceID = $0 })) {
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

    @ViewBuilder private var alertPage: some View {
        if alertCount == 0 {
            if state.stale {
                placeholder("当前提醒状态未知", symbol: "exclamationmark.icloud", description: "等待汇总端重新连接，以获取最新提醒。")
            } else {
                placeholder("暂无状态提醒", symbol: "bell", description: devices.isEmpty ? "设备接入后可在这里查看提醒。" : "所有已接入设备当前均无提醒。")
            }
        } else {
            ForEach(devices.filter { !$0.alerts.isEmpty }, id: \.id) { device in
                ConsoleSection(device.name, note: state.stale ? "上次同步" : device.statusLabel) {
                    ForEach(Array(device.alerts.enumerated()), id: \.offset) { index, alert in
                        if index > 0 { Divider() }
                        Button { page = .device(device.id) } label: {
                            HStack(spacing: 10) {
                                AlertSymbol(alert: alert)
                                Text(alert.message).multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func placeholder(_ title: String, symbol: String, description: String, actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 35, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(description).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let actionTitle, let action { Button(actionTitle, action: action).padding(.top, 4) }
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
        }) { return "名称需为单行文本。" }
        if newAlias.unicodeScalars.count > 64 { return "名称最多 64 个字符。" }
        return nil
    }

    private var canSave: Bool {
        guard let device else { return false }
        return store.state.fleet?.canRename == true && !saving && validation == nil &&
               conflict != device.customName && newAlias != device.customName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名设备").font(.title2.bold())
            TextField("显示名称", text: $draft).textFieldStyle(.roundedBorder).focused($focused)
                .disabled(saving).accessibilityIdentifier("rename.input").onSubmit { save() }
            if let device {
                Text("原始名称 · " + device.sourceName).font(.callout).foregroundStyle(.secondary)
                if device.customName != target.device.customName {
                    Text("当前显示名称已更新为「" + device.name + "」，请核对后保存。").font(.callout)
                }
            }
            if let message = validation ?? error {
                Text(message).font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("rename.message")
            }
            HStack {
                if let device, !device.customName.isEmpty {
                    Button("恢复原名") { draft = device.sourceName; error = nil }
                        .disabled(saving).accessibilityIdentifier("rename.restore")
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                    .accessibilityIdentifier("rename.cancel")
                Button(saving ? "正在保存…" : "保存") { save() }.keyboardShortcut(.defaultAction)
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
                    error = "名称已被其他客户端修改。请核对最新名称后再保存。"
                case 403: error = "请在汇总端本机修改设备名称。"
                case 404: error = "汇总端找不到这台设备。"
                case 400: error = "汇总端未接受此名称，请修改后重试。"
                default: error = "保存结果未确认。\(issue.localizedDescription)"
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
    @Published private(set) var notice: String?
    @Published private(set) var error: String?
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
        error = nil
        notice = nil
        revision += 1
    }

    var canEdit: Bool { inventory?.canManage == true && activity == nil && error == nil }

    func checked(_ peer: TailInventory.Peer) -> Bool { edits[peer.id] ?? peer.selected }

    func select(_ id: String, checked: Bool) {
        guard canEdit, let peer = inventory?.devices.first(where: { $0.id == id }) else { return }
        edits[id] = checked == peer.selected ? nil : checked
        notice = nil
    }

    func discard() {
        edits = [:]
        notice = nil
    }

    func refresh(messageAfter: String? = nil) {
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
                self.error = nil
                if let messageAfter { self.notice = messageAfter }
                if previousEdits.keys.contains(where: { id in !next.devices.contains(where: { $0.id == id }) }) {
                    self.notice = "部分设备已不在列表中，请核对当前选择。"
                }
            case .failure(let issue):
                self.error = (issue as? HubResponseError)?.statusCode == 404
                    ? "此汇总端尚未提供 Tailscale 设备列表。请升级汇总端。"
                    : "无法读取设备列表。\(issue.localizedDescription)"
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
            self.error = error.localizedDescription
            return
        }
        let current = revision
        activity = .saving
        notice = nil
        task = HubClient.send(request, token: token, session: session) { [weak self] (result: Result<TailInventory, Error>) in
            guard let self, self.revision == current else { return }
            self.task = nil
            self.activity = nil
            switch result {
            case .success(let next):
                self.inventory = next
                self.edits = [:]
                self.notice = "监控选择已保存。"
                onSaved()
            case .failure(let issue):
                switch (issue as? HubResponseError)?.statusCode {
                case 409: self.refresh(messageAfter: "其他窗口已更新监控选择。已重新读取，请核对后再保存。")
                case 400: self.refresh(messageAfter: "设备列表已变化，请核对后再保存。")
                case 403: self.refresh(messageAfter: "当前连接没有修改权限。请在汇总端本机管理监控设备。")
                default: self.error = "未能确认保存结果，请刷新后重试。\(issue.localizedDescription)"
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
                    Text("Tailscale 设备").font(.system(size: 29, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text("已勾选的设备会出现在设备总览中。").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { store.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .disabled(store.activity != nil).accessibilityIdentifier("tailscale.refresh")
            }
            if let error = store.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            if let catalog = store.inventory {
                if !catalog.discoveryError.isEmpty {
                    Label(catalog.discoveryError, systemImage: "info.circle").foregroundStyle(.secondary)
                }
                if catalog.canManage {
                    HStack {
                        Text("已勾选 \(catalog.devices.filter(store.checked).count) 台").font(.callout)
                        Spacer()
                        if !store.edits.isEmpty {
                            Button("撤销更改") { store.discard() }.disabled(store.activity != nil)
                        }
                        Button(store.activity == .saving ? "正在保存…" : "保存选择") { store.save(onSaved: onSaved) }
                            .buttonStyle(.borderedProminent).disabled(!store.canEdit || store.edits.isEmpty)
                            .accessibilityIdentifier("tailscale.save")
                    }
                    if store.edits.values.contains(false) {
                        Label("保存后，汇总端将移除取消监控设备的最近一次采样和历史趋势。", systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if fleet?.demo != true {
                    Label("只读。要修改监控选择，请在运行汇总端的电脑上使用本机地址连接。", systemImage: "lock")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let notice = store.notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                ConsoleSection("网络设备", note: "\(catalog.devices.count) 台") {
                    if catalog.devices.isEmpty {
                        Text("暂无可显示的设备。").foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(catalog.devices.enumerated()), id: \.element.id) { index, peer in
                            if index > 0 { Divider() }
                            peerRow(peer, catalog: catalog)
                        }
                    }
                }
            } else if store.activity == .loading {
                ProgressView("正在读取设备列表…").frame(maxWidth: .infinity, minHeight: 160)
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
        let network = !networkKnown ? "网络状态未知" : !peer.visible ? "当前不可见" : peer.online ? "网络在线" : "网络离线"
        let deviceStatus = fleet?.devices.first { $0.id == "ts:" + peer.id }?.statusLabel
        let source = peer.sourceName.flatMap { $0 != peer.name ? $0 : nil }
        let metadata = [source, osName(peer.os)].compactMap { $0 } + peer.ips
        return HStack(spacing: 12) {
            Toggle(peer.name, isOn: Binding(get: { store.checked(peer) }, set: { store.select(peer.id, checked: $0) }))
                .toggleStyle(.checkbox).labelsHidden().disabled(!store.canEdit)
                .accessibilityLabel("监控 " + peer.name).accessibilityIdentifier("tailscale.peer." + peer.id)
            VStack(alignment: .leading, spacing: 4) {
                Text(peer.name + (peer.isSelf ? "（汇总端本机）" : "")).font(.headline)
                Text(metadata.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(networkKnown && peer.visible && peer.online ? Color(nsColor: .systemGreen) : Color.secondary)
                        .frame(width: 6, height: 6)
                    Text(network)
                }
                if peer.selected { Text("监控 · " + (deviceStatus ?? "等待采集")).font(.caption) }
            }.font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct StatusMark: View {
    let device: Device
    let stale: Bool
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(!stale && device.status == "online" ? Color(nsColor: .systemGreen) : Color.secondary)
                .frame(width: 6, height: 6)
            Text(stale ? "状态未知" : device.statusLabel)
        }.font(.callout).foregroundStyle(.secondary)
    }
}

private struct AlertSymbol: View {
    let alert: DeviceAlert
    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(alert.level == "critical" ? Color(nsColor: .systemRed) : Color(nsColor: .systemOrange))
            .accessibilityLabel(alert.level == "critical" ? "严重" : "提醒")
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
    case cpu = "CPU", memory = "内存", disk = "硬盘"
    func value(_ sample: HistoryPoint) -> Double {
        switch self {
        case .cpu: return sample.cpuPercent
        case .memory: return sample.memoryPercent
        case .disk: return sample.diskPercent
        }
    }
    var description: String {
        switch self {
        case .cpu: return "CPU 使用率"
        case .memory: return "内存使用率"
        case .disk: return "最高磁盘使用率"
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
                Picker("趋势指标", selection: $metric) {
                    ForEach(TrendMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 153)
            }
            if samples.count > 1 {
                Chart(samples, id: \.date) { sample in
                    LineMark(x: .value("时间", sample.date), y: .value(metric.description, sample.value))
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
                .frame(height: 112).accessibilityLabel(metric.description + "历史趋势")
            } else {
                Text(samples.isEmpty ? "等待设备上报历史采样。" : "已收到首个采样，下一次采样后可查看趋势。")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 55)
            }
        }
    }
}

private struct ConsoleDeviceDetail: View {
    let device: Device
    let stale: Bool

    var body: some View {
        if stale || device.status != "online", device.snapshot != nil {
            Label("以下为最近一次上报的数据", systemImage: "clock").font(.callout).foregroundStyle(.secondary)
        }
        if !device.alerts.isEmpty {
            ConsoleSection("状态提醒") {
                ForEach(Array(device.alerts.enumerated()), id: \.offset) { _, alert in
                    HStack { AlertSymbol(alert: alert); Text(alert.message) }
                }
            }
        }
        if let snapshot = device.snapshot {
            ConsoleSection("资源使用") {
                HStack(spacing: 22) {
                    meter("CPU 使用率", value: snapshot.cpuPercent)
                    Divider()
                    meter("内存使用率", value: snapshot.memory.total > 0 ? snapshot.memory.percent : nil,
                          detail: snapshot.memory.total > 0 ? "\(memorySize(snapshot.memory.used)) / \(memorySize(snapshot.memory.total))" : nil)
                }.fixedSize(horizontal: false, vertical: true)
            }
            ConsoleSection("资源趋势") { ResourceTrend(history: device.history) }
            storage(snapshot)
            graphics(snapshot)
            network(snapshot)
            if !snapshot.temperatures.isEmpty {
                ConsoleSection("温度传感器") {
                    ForEach(Array(snapshot.temperatures.enumerated()), id: \.offset) { _, item in
                        detailRow(item.sensor, "\(item.celsius.formatted(.number.precision(.fractionLength(0...1)))) °C")
                    }
                }
            }
            if !snapshot.warnings.isEmpty {
                ConsoleSection("采集说明") {
                    ForEach(Array(snapshot.warnings.enumerated()), id: \.offset) { _, warning in
                        Text(warning).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        } else {
            ConsoleSection(device.id.hasPrefix("ts:") ? "等待采集数据" : "等待设备上报") {
                if device.id.hasPrefix("ts:") {
                    Text("汇总端从这台设备的 LabHub 采集器读取硬件数据。").foregroundStyle(.secondary)
                    if let os = device.discoveredOS { detailRow(device.discoveryLabel, osName(os)) }
                    if !device.discoveredIPs.isEmpty { detailRow("Tailscale 地址", device.discoveredIPs.joined(separator: "\n")) }
                } else {
                    Text("设备首次上报后，资源使用、存储空间与网络数据将显示在这里。").foregroundStyle(.secondary)
                }
                detailRow("设备标识", device.id)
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
        ConsoleSection("硬盘空间", note: "\(snapshot.disks.count) 个卷") {
            if snapshot.disks.isEmpty { Text("未收到磁盘容量数据。").foregroundStyle(.secondary) }
            ForEach(Array(snapshot.disks.enumerated()), id: \.offset) { index, disk in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline) {
                        Label(disk.displayName, systemImage: "internaldrive").font(.headline)
                        Spacer()
                        Text("可用 \(diskCapacity(disk.free))").monospacedDigit().fixedSize()
                    }
                    ProgressView(value: min(100, max(0, disk.percent)), total: 100)
                        .accessibilityLabel("磁盘已用 \(percent(disk.percent))")
                    HStack(alignment: .firstTextBaseline) {
                        if disk.path != disk.displayName { Text(disk.path).textSelection(.enabled) }
                        Spacer()
                        Text("总容量 \(diskCapacity(disk.total)) · 已用 \(percent(disk.percent))").fixedSize()
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func graphics(_ snapshot: Snapshot) -> some View {
        ConsoleSection("图形处理器") {
            if snapshot.gpus.isEmpty { Text("设备未提供 GPU 数据。").foregroundStyle(.secondary) }
            ForEach(Array(snapshot.gpus.enumerated()), id: \.offset) { index, gpu in
                if index > 0 { Divider() }
                Text(gpu.name).font(.headline)
                if gpu.memoryKind == "unified" {
                    detailRow("统一内存（与系统共享）", gpu.memoryTotal > 0 ? memorySize(gpu.memoryTotal) : "未提供")
                } else {
                    detailRow("已用显存", gpu.memoryUsedKnown ? memorySize(gpu.memoryUsed) : "未提供")
                    detailRow("显存容量", gpu.memoryTotal > 0 ? memorySize(gpu.memoryTotal) : "未提供")
                }
                if let usage = gpu.utilizationPercent { detailRow("GPU 使用率", percent(usage)) }
                if let temp = gpu.temperatureC { detailRow("温度", "\(temp.formatted(.number.precision(.fractionLength(0...1)))) °C") }
            }
        }
    }

    private func network(_ snapshot: Snapshot) -> some View {
        ConsoleSection("设备与网络") {
            detailRow("设备标识", device.id)
            if let hostname = snapshot.hostname, !hostname.isEmpty { detailRow("主机名", hostname) }
            detailRow("IP 地址", snapshot.ips.isEmpty ? "未提供" : snapshot.ips.joined(separator: "\n"))
            if let net = snapshot.network {
                detailRow("累计接收", memorySize(net.recvBytes))
                detailRow("累计发送", memorySize(net.sentBytes))
            }
            if let timestamp = ConsoleDate.display(snapshot.timestamp) { detailRow("采样时间", timestamp) }
            if let timestamp = ConsoleDate.display(device.lastSeen) { detailRow("上次上报", timestamp) }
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
