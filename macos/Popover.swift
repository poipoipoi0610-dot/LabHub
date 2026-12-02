import AppKit
import Foundation
import SwiftUI

private func label(_ size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
}

private func icon(_ name: String, color: NSColor, size: CGFloat) -> NSImageView {
    let view = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage())
    view.symbolConfiguration = .init(pointSize: size, weight: .medium)
    view.contentTintColor = color
    view.setAccessibilityElement(false)
    return view
}

private final class MetricGroup: NSView {
    init(top: [NSView], bottom: [NSView]) {
        super.init(frame: .zero)
        wantsLayer = true
        let rows = [top, bottom].map { tiles in
            let row = NSStackView(views: tiles)
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.alignment = .centerY
            row.spacing = 0
            for tile in tiles {
                tile.heightAnchor.constraint(equalTo: row.heightAnchor).isActive = true
            }
            return row
        }
        let grid = NSStackView(views: rows)
        grid.orientation = .vertical
        grid.distribution = .fillEqually
        grid.alignment = .centerX
        grid.spacing = 0
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows[0].widthAnchor.constraint(equalTo: grid.widthAnchor),
            rows[1].widthAnchor.constraint(equalTo: grid.widthAnchor)
        ])
        let horizontal = NSBox()
        let vertical = NSBox()
        for line in [horizontal, vertical] {
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            line.setAccessibilityElement(false)
            addSubview(line)
        }
        NSLayoutConstraint.activate([
            horizontal.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            horizontal.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            horizontal.centerYAnchor.constraint(equalTo: centerYAnchor),
            horizontal.heightAnchor.constraint(equalToConstant: 1),
            vertical.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            vertical.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            vertical.centerXAnchor.constraint(equalTo: centerXAnchor),
            vertical.widthAnchor.constraint(equalToConstant: 1)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.68).cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class MetricTile: NSView {
    private let name: String
    private let valueLabel: NSTextField
    private let caption = NSTextField(wrappingLabelWithString: "")
    private let meter = NSProgressIndicator()

    init(_ name: String, symbol: String, smallValue: Bool = false) {
        self.name = name
        valueLabel = label(smallValue ? 16 : 22, weight: .semibold)
        super.init(frame: .zero)
        let title = label(12, weight: .medium, color: .secondaryLabelColor)
        title.stringValue = name
        title.setContentCompressionResistancePriority(.required, for: .vertical)
        let heading = NSStackView(views: [icon(symbol, color: .secondaryLabelColor, size: 12), title])
        heading.spacing = 6
        heading.orientation = .horizontal
        heading.alignment = .centerY

        valueLabel.font = .monospacedDigitSystemFont(ofSize: smallValue ? 16 : 22, weight: .semibold)
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.isSelectable = true
        valueLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        meter.style = .bar
        meter.isIndeterminate = false
        meter.minValue = 0
        meter.maxValue = 1
        meter.controlSize = .small
        meter.setAccessibilityLabel(L("\(name)已用比例", "\(name) usage"))

        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .secondaryLabelColor
        caption.cell?.truncatesLastVisibleLine = true
        caption.preferredMaxLayoutWidth = (DashboardController.panelSize.width - 40) / 2 - 28
        caption.isSelectable = true
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        caption.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        let stack = NSStackView(views: [heading, valueLabel, meter, caption])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -9),
            valueLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            meter.widthAnchor.constraint(equalTo: stack.widthAnchor),
            caption.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        setAccessibilityIdentifier("metric-" + symbol)
        valueLabel.setAccessibilityLabel(name)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ value: String, _ detail: String, ratio: Double? = nil) {
        // Keep text selection intact when an automatic refresh repeats the same value.
        if valueLabel.stringValue != value { valueLabel.stringValue = value }
        // A tile with a usage bar has room for two full lines of detail.
        caption.maximumNumberOfLines = ratio == nil ? 3 : 2
        if caption.stringValue != detail { caption.stringValue = detail }
        meter.isHidden = ratio == nil
        if let ratio { meter.doubleValue = min(1, max(0, ratio)) }
        toolTip = "\(name) · \(value)\n\(detail)"
    }
}

private struct PopoverFleetList: View {
    static let rowHeight: CGFloat = 54
    static let headerHeight: CGFloat = 28

    static func viewportHeight(for count: Int) -> CGFloat {
        count == 0 ? rowHeight : headerHeight + CGFloat(min(count, 6)) * rowHeight
    }

    @ObservedObject var layout: OverviewLayout
    let devices: [Device]
    let stale: Bool
    let onSelect: (String) -> Void

    var body: some View {
        if devices.isEmpty {
            Text(L("暂无设备数据", "No device data")).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(layout.ordered(devices), id: \.id) { device in
                            Button { onSelect(device.id) } label: {
                                let sample = device.snapshot
                                HStack(spacing: 6) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(device.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                        HStack(spacing: 4) {
                                            Circle().fill(device.statusColor(stale: stale))
                                                .frame(width: 5, height: 5)
                                            Text(stale ? L("状态未知", "Status unknown") : device.statusLabel)
                                            if sample != nil && (stale || device.status != "online") {
                                                Text(L("· 上次采样", "· Last sample"))
                                            }
                                        }.font(.system(size: 12)).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    columns(cpu: sample.map { percent($0.cpuPercent) } ?? "—",
                                            ram: sample.flatMap { $0.memory.total > 0 ? percent($0.memory.percent) : nil } ?? "—",
                                            gpu: vram(sample),
                                            disk: sample?.overviewDisk.map { diskCapacity($0.free) } ?? "—")
                                }
                                .font(.system(size: 14, weight: .medium))
                                .frame(height: Self.rowHeight)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(tooltip(for: device))
                            .accessibilityIdentifier("popover.open.\(device.id)")
                            .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text(L("设备", "Device")).frame(maxWidth: .infinity, alignment: .leading)
                            columns(cpu: "CPU", ram: L("内存", "Memory"), gpu: L("显存", "VRAM"), disk: L("磁盘可用", "Disk free"))
                        }
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(height: Self.headerHeight)
                        .background(.regularMaterial)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    @ViewBuilder private func columns(cpu: String, ram: String, gpu: String, disk: String) -> some View {
        Group {
            column(gpu, title: L("显存", "VRAM"), width: AppLanguage.current.isEnglish ? 57 : 46).fontWeight(.semibold)
                .help(L("已用显存占总容量的比例，多块 GPU 显示最高占比", "Percentage of VRAM in use. Shows the highest usage across GPUs."))
            column(cpu, title: "CPU", width: 44)
            column(ram, title: L("内存", "Memory"), width: AppLanguage.current.isEnglish ? 55 : 44)
            column(disk, title: L("磁盘可用", "Disk free"), width: 82)
        }.monospacedDigit().lineLimit(1)
    }

    private func column(_ value: String, title: String, width: CGFloat) -> some View {
        Text(value).frame(width: width, alignment: .trailing)
            .accessibilityLabel(value == title ? title : "\(title) \(value)")
    }

    private func vram(_ snapshot: Snapshot?) -> String {
        guard let snapshot, let index = snapshot.overviewGPUIndex else { return "—" }
        let gpu = snapshot.gpus[index]
        if gpu.memoryKind == "unified" { return L("共享", "Shared") }
        return gpu.memoryPercentText ?? "—"
    }

    private func tooltip(for device: Device) -> String {
        var lines = ["\(device.name) · \(device.discoveredIPs.first ?? device.orderedAddresses.first ?? device.id)"]
        if let snapshot = device.snapshot {
            lines += snapshot.gpus.map { "\($0.name) · \($0.comparisonMemory)" }
            if let disk = snapshot.overviewDisk {
                lines.append(L("磁盘可用 · ", "Disk free · ") + disk.overviewDescription)
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// The panel uses native controls so it can stay open across background refreshes.
final class DashboardController: NSViewController {
    static let panelSize = NSSize(width: 486, height: 468)
    private static let inset: CGFloat = 20
    private static let detailHeight: CGFloat = 290
    var onResize: ((NSSize) -> Void)?
    var onRefresh: (() -> Void)?
    var onDashboard: (() -> Void)?
    var onSettings: (() -> Void)?
    var onQuit: (() -> Void)?
    private let layout: OverviewLayout

    init(layout: OverviewLayout = OverviewLayout()) {
        self.layout = layout
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    private var fleet: Fleet?
    private var unreadAlerts = Set<DeviceAlert.ID>()
    private var stale = true
    private var error: String?
    private var receivedAt: Date?
    private var configured = false
    private var refreshing = false
    private var selectedID: String?
    private let stack = NSStackView()
    private let bodyArea = NSView()
    private lazy var bodyHeight = bodyArea.heightAnchor.constraint(equalToConstant: Self.detailHeight)
    private let singlePane = NSStackView()
    private lazy var fleetList = NSHostingView(rootView: PopoverFleetList(layout: layout, devices: [], stale: true, onSelect: { _ in }))
    private lazy var backButton = symbolButton(L("返回多设备总览", "Back to overview"), symbol: "chevron.left", action: #selector(showAll))
    private let chooser = NSPopUpButton(frame: .zero, pullsDown: false)
    private let fleetState = label(12, weight: .medium, color: .secondaryLabelColor)
    private let deviceInfo = label(12, color: .secondaryLabelColor)
    private let uptimeInfo = label(12, color: .secondaryLabelColor)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let warningIcon = icon("exclamationmark.triangle.fill", color: .systemOrange, size: 13)
    private let gpuTile = MetricTile(L("显存", "VRAM"), symbol: "rectangle.3.group")
    private let memoryTile = MetricTile(L("内存", "Memory"), symbol: "memorychip")
    private let diskTile = MetricTile(L("硬盘", "Storage"), symbol: "internaldrive")
    private let ipTile = MetricTile(L("IP 地址", "IP address"), symbol: "network", smallValue: true)
    private lazy var refreshButton = symbolButton(L("刷新", "Refresh"), symbol: "arrow.clockwise", action: #selector(refresh))

    override func loadView() {
        let bounds = NSRect(origin: .zero, size: Self.panelSize)
        let content = NSVisualEffectView(frame: bounds)
        content.material = .popover
        content.blendingMode = .behindWindow
        view = content

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.inset),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Self.inset)
        ])
        let brand = label(20, weight: .semibold)
        brand.stringValue = "LabHub"
        let header = row([brand, fleetState, NSView(), refreshButton,
                          symbolButton(L("设置", "Settings"), symbol: "gearshape", action: #selector(openSettings))])
        chooser.controlSize = .regular
        chooser.font = .systemFont(ofSize: 14, weight: .medium)
        chooser.target = self
        chooser.action = #selector(selectDevice)
        chooser.setAccessibilityLabel(L("选择设备", "Select device"))
        chooser.lineBreakMode = .byTruncatingTail
        chooser.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        uptimeInfo.setAccessibilityIdentifier("popover.uptime")

        status.font = .systemFont(ofSize: 12)
        status.maximumNumberOfLines = 2
        status.preferredMaxLayoutWidth = Self.panelSize.width - 40
        status.cell?.truncatesLastVisibleLine = true
        let statusRow = row([warningIcon, status])
        statusRow.spacing = 6
        statusRow.alignment = .centerY
        warningIcon.setContentHuggingPriority(.required, for: .horizontal)
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let dashboardButton = button(L("完整控制台", "Open Console"), action: #selector(openDashboard))
        dashboardButton.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: nil)
        dashboardButton.imagePosition = .imageLeading
        dashboardButton.keyEquivalent = "\r"
        dashboardButton.toolTip = L("打开 LabHub 主窗口", "Open the LabHub window")
        dashboardButton.setAccessibilityIdentifier("open-console")
        let footer = row([dashboardButton, NSView(), button(L("退出", "Quit"), action: #selector(quit))])
        let metrics = MetricGroup(top: [gpuTile, memoryTile], bottom: [diskTile, ipTile])
        metrics.heightAnchor.constraint(equalToConstant: 244).isActive = true
        singlePane.orientation = .vertical
        singlePane.alignment = .leading
        singlePane.spacing = 10
        for item in [deviceInfo, uptimeInfo, metrics] as [NSView] {
            singlePane.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: singlePane.widthAnchor).isActive = true
        }
        singlePane.setCustomSpacing(3, after: deviceInfo)
        bodyHeight.isActive = true
        fleetList.sizingOptions = []
        for pane in [singlePane, fleetList] as [NSView] {
            pane.translatesAutoresizingMaskIntoConstraints = false
            bodyArea.addSubview(pane)
            NSLayoutConstraint.activate([
                pane.leadingAnchor.constraint(equalTo: bodyArea.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: bodyArea.trailingAnchor),
                pane.topAnchor.constraint(equalTo: bodyArea.topAnchor)
            ])
        }
        fleetList.bottomAnchor.constraint(equalTo: bodyArea.bottomAnchor).isActive = true
        let navigation = row([backButton, chooser])
        backButton.setContentHuggingPriority(.required, for: .horizontal)
        chooser.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let divider = NSBox()
        divider.boxType = .separator
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        for item in [header, navigation, bodyArea, statusRow, divider, footer] as [NSView] {
            stack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        status.setContentCompressionResistancePriority(.required, for: .vertical)
        stack.setCustomSpacing(5, after: navigation)
        stack.setCustomSpacing(4, after: statusRow)
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        return stack
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func symbolButton(_ title: String, symbol: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .accessoryBarAction
        button.imagePosition = .imageOnly
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
        return button
    }

    func render(fleet: Fleet?, stale: Bool, error: String?, receivedAt: Date?, configured: Bool, refreshing: Bool, unreadAlerts: Set<DeviceAlert.ID>) {
        self.fleet = fleet
        self.stale = stale
        self.error = error
        self.receivedAt = receivedAt
        self.configured = configured
        self.refreshing = refreshing
        self.unreadAlerts = unreadAlerts
        _ = view
        let devices = fleet?.devices ?? []
        let online = devices.filter { $0.status == "online" }.count
        let summary = stale ? (receivedAt == nil ? L("等待连接", "Connecting") : L("状态未知", "Status unknown")) : L("\(online) / \(devices.count) 在线", "\(online) / \(devices.count) online")
        fleetState.stringValue = (fleet?.demo == true ? L("演示 · ", "Demo · ") : "") + summary
        refreshButton.toolTip = refreshing ? L("正在同步设备数据", "Updating devices") : L("刷新", "Refresh")
        refreshButton.isEnabled = configured && !refreshing
        updateChooser(devices)
        fleetList.rootView = PopoverFleetList(layout: layout, devices: devices, stale: stale) { [weak self] id in
            self?.select(id)
        }
        updateDevice()
    }

    private func updateChooser(_ devices: [Device]) {
        if let id = selectedID, !devices.contains(where: { $0.id == id }) { selectedID = nil }
        chooser.isEnabled = !devices.isEmpty
        // NSPopUpButton.addItem(withTitle:) coalesces identical titles. Agents have
        // distinct IDs but can share a display name (and status), so insert menu items.
        if chooser.numberOfItems == 0 || chooser.itemArray.dropFirst().compactMap({ $0.representedObject as? String }) != devices.map(\.id) {
            chooser.removeAllItems()
            chooser.addItem(withTitle: L("多设备总览", "Device overview"))
            for device in devices {
                let item = NSMenuItem(title: device.name, action: nil, keyEquivalent: "")
                item.representedObject = device.id
                chooser.menu?.addItem(item)
            }
        }
        let names = Dictionary(grouping: devices, by: \.name)
        for (item, device) in zip(chooser.itemArray.dropFirst(), devices) {
            let state = stale ? L("状态未知", "Status unknown") : device.statusLabel
            let display = names[device.name]?.count == 1 ? device.name : "\(device.name) (\(device.id))"
            let title = "\(display)  ·  \(state)"
            if item.title != title { item.title = title }
        }
        chooser.selectItem(at: devices.firstIndex { $0.id == selectedID }.map { $0 + 1 } ?? 0)
    }

    @objc func showAll() { select(nil) }

    private func select(_ id: String?) {
        selectedID = id
        updateChooser(fleet?.devices ?? [])
        updateDevice()
    }

    @objc private func selectDevice() {
        selectedID = chooser.selectedItem?.representedObject as? String
        updateDevice()
    }

    private func updateDevice() {
        let device = fleet?.devices.first { $0.id == selectedID }
        singlePane.isHidden = device == nil
        fleetList.isHidden = device != nil
        backButton.isHidden = device == nil
        bodyHeight.constant = device == nil ? PopoverFleetList.viewportHeight(for: fleet?.devices.count ?? 0) : Self.detailHeight
        defer {
            let size = NSSize(width: Self.panelSize.width, height: ceil(stack.fittingSize.height) + Self.inset * 2)
            if preferredContentSize != size {
                preferredContentSize = size
                onResize?(size)
            }
        }
        if device == nil { updateStatus(nil); return }
        let snapshot = device?.snapshot
        uptimeInfo.stringValue = device?.uptimeLabel(stale: stale) ?? L("开机时长 —", "Uptime —")
        if let device, let snapshot {
            let os = device.operatingSystem.displayName
            let historic = stale || device.status != "online"
            deviceInfo.stringValue = "\(os)  ·  CPU \(String(format: "%.0f%%", snapshot.cpuPercent))" + (historic ? L("  ·  上次采集数据", "  ·  Last sample") : "")
        } else if let device, device.discoveredOS != nil {
            deviceInfo.stringValue = L("\(device.discoveryLabel) · \(device.operatingSystem.displayName) · 尚无采集数据", "\(device.discoveryLabel) · \(device.operatingSystem.displayName) · No samples")
        } else {
            deviceInfo.stringValue = device == nil ? L("尚无设备数据", "No device data") : L("尚无采集数据", "No samples")
        }

        if let snapshot, let index = snapshot.overviewGPUIndex {
            let gpu = snapshot.gpus[index]
            let identification = snapshot.gpus.count == 1 ? gpu.name : "\(gpu.name) · GPU \(index + 1) / \(snapshot.gpus.count)"
            if gpu.memoryKind == "unified" {
                let capacity = gpu.memoryTotal > 0 ? L("共享容量 \(compact(gpu.memoryTotal))", "\(compact(gpu.memoryTotal)) shared") : L("与系统内存共享", "Shared with system memory")
                gpuTile.show(L("统一内存", "Unified memory"), "\(capacity)\n\(identification)")
            } else if gpu.memoryTotal > 0 {
                let total = compact(gpu.memoryTotal)
                let value = gpu.memoryUsedKnown ? compact(gpu.memoryUsed) : L("用量未知", "Usage unknown")
                gpuTile.show(value, L("\(gpu.memoryUsedKnown ? "已用 / " : "总显存 ")\(total)\n\(identification)", "\(gpu.memoryUsedKnown ? "used of " : "Total VRAM ")\(total)\n\(identification)"),
                             ratio: gpu.memoryPercent.map { $0 / 100 })
            } else if gpu.memoryUsedKnown {
                gpuTile.show(compact(gpu.memoryUsed), L("已用显存 · 总容量未提供\n\(identification)", "VRAM used · Total unavailable\n\(identification)"))
            } else {
                gpuTile.show(L("不可获取", "Unavailable"), L("\(identification)\n显存用量不可用", "\(identification)\nVRAM usage unavailable"))
            }
        } else {
            gpuTile.show("—", snapshot == nil ? L("等待显存数据", "Waiting for VRAM data") : L("未获得 GPU 显存指标", "No VRAM metrics"))
        }
        if let memory = snapshot?.memory, memory.total > 0 {
            memoryTile.show(compact(memory.used), L("已用 / \(compact(memory.total)) 总内存", "used of \(compact(memory.total)) RAM"), ratio: memory.percent / 100)
        } else {
            memoryTile.show("—", snapshot == nil ? L("等待内存数据", "Waiting for memory data") : L("未获得内存数据", "No memory data"))
        }
        if let disk = snapshot?.overviewDisk {
            diskTile.show(diskCapacity(disk.free), L("可用 / 总计 \(diskCapacity(disk.total))\n\(disk.overviewName) · 已用 \(String(format: "%.0f%%", disk.percent))", "free of \(diskCapacity(disk.total))\n\(disk.overviewName) · \(String(format: "%.0f%%", disk.percent)) used"),
                          ratio: disk.percent / 100)
            diskTile.toolTip = disk.overviewDescription
        } else {
            diskTile.show("—", snapshot == nil ? L("等待磁盘数据", "Waiting for disk data") : L("未获得磁盘数据", "No disk data"))
        }
        let addresses = device?.orderedAddresses ?? []
        if let primary = addresses.first {
            let remaining = addresses.dropFirst()
            let source = snapshot == nil ? device?.discoveryLabel : nil
            let detail = ([source].compactMap { $0 } + remaining).joined(separator: "\n")
            ipTile.show(primary, detail.isEmpty ? L("设备接口地址", "Device interface address") : detail)
        } else {
            ipTile.show("—", snapshot == nil ? L("等待网络地址", "Waiting for an address") : L("未获得网络地址", "No network address"))
        }
        updateStatus(device)
    }

    private func updateStatus(_ device: Device?) {
        var message: String
        var warning = false
        if let error {
            message = L("连接异常 · \(error)", "Connection error · \(error)")
            warning = true
        } else if !configured {
            message = L("在设置中填写汇总端地址与查看令牌。", "Enter your Hub address and viewer token in Settings.")
        } else if receivedAt == nil {
            message = refreshing ? L("正在连接汇总端…", "Connecting to the Hub…") : L("等待首次同步", "Waiting for first sync")
        } else if stale {
            message = L("数据已过期，请检查汇总端连接。", "Data is stale. Check the Hub connection.")
            warning = true
        } else if let device, device.status != "online" {
            switch device.status {
            case "collector_unavailable": message = L("采集器不可达，请检查采集器是否运行及网络权限。", "Collector unreachable. Check that it’s running and has network access.")
            case "metrics_unavailable": message = L("采集器未提供有效指标。", "The collector returned no valid metrics.")
            case "discovery_unavailable": message = L("Hub 无法确认设备状态，请检查 Tailscale 连接。", "The Hub couldn’t confirm device status. Check the Tailscale connection.")
            default: message = device.statusLabel
            }
            warning = device.status != "pending" && (device.alerts.isEmpty || device.alerts.contains { unreadAlerts.contains($0.id) })
        } else if let alert = device?.alerts.first(where: { unreadAlerts.contains($0.id) }) {
            message = alert.displayMessage
            warning = true
        } else if let receivedAt {
            message = L("\(receivedAt.formatted(date: .omitted, time: .standard)) 已刷新 · 每 15 秒同步", "Updated \(receivedAt.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: AppLanguage.current.locale))) · Syncs every 15 seconds")
        } else {
            message = L("等待首次同步", "Waiting for first sync")
        }
        if (stale || device?.status != "online"), let seen = device?.lastSeen {
            message += L("\n最近收到数据 \(readableDate(seen))", "\nLast seen \(readableDate(seen))")
        }
        status.stringValue = message
        warningIcon.isHidden = !warning
        status.textColor = warning ? .labelColor : .secondaryLabelColor
        status.toolTip = message
    }

    private func compact(_ value: UInt64) -> String {
        if value >= 1 << 40 { return String(format: "%.1f TiB", Double(value) / pow(1024, 4)) }
        if value >= 1 << 30 { return String(format: "%.1f GiB", Double(value) / pow(1024, 3)) }
        if value >= 1 << 20 { return String(format: "%.0f MiB", Double(value) / pow(1024, 2)) }
        if value >= 1 << 10 { return String(format: "%.0f KiB", Double(value) / 1024) }
        return "\(value) B"
    }

    private func readableDate(_ value: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let preciseDate = parser.date(from: value)
        parser.formatOptions = [.withInternetDateTime]
        guard let date = preciseDate ?? parser.date(from: value) else { return value }
        return date.formatted(Date.FormatStyle(date: .numeric, time: .standard, locale: AppLanguage.current.locale))
    }

    @objc private func refresh() { onRefresh?() }
    @objc private func openDashboard() { onDashboard?() }
    @objc private func openSettings() { onSettings?() }
    @objc private func quit() { onQuit?() }
}
