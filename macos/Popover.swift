import AppKit
import Foundation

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
        meter.setAccessibilityLabel("\(name)已用比例")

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

/// The panel uses native controls so it can stay open across background refreshes.
final class DashboardController: NSViewController {
    static let panelSize = NSSize(width: 430, height: 468)
    var onRefresh: (() -> Void)?
    var onDashboard: (() -> Void)?
    var onSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    private var fleet: Fleet?
    private var stale = true
    private var error: String?
    private var receivedAt: Date?
    private var configured = false
    private var refreshing = false
    private var selectedID: String?
    private let chooser = NSPopUpButton(frame: .zero, pullsDown: false)
    private let fleetState = label(12, weight: .medium, color: .secondaryLabelColor)
    private let deviceInfo = label(12, color: .secondaryLabelColor)
    private let uptimeInfo = label(12, color: .secondaryLabelColor)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let warningIcon = icon("exclamationmark.triangle.fill", color: .systemOrange, size: 13)
    private let gpuTile = MetricTile("显存", symbol: "rectangle.3.group")
    private let memoryTile = MetricTile("内存", symbol: "memorychip")
    private let diskTile = MetricTile("硬盘", symbol: "internaldrive")
    private let ipTile = MetricTile("IP 地址", symbol: "network", smallValue: true)
    private lazy var refreshButton = symbolButton("刷新", symbol: "arrow.clockwise", action: #selector(refresh))

    override func loadView() {
        let bounds = NSRect(origin: .zero, size: Self.panelSize)
        let content = NSVisualEffectView(frame: bounds)
        content.material = .popover
        content.blendingMode = .behindWindow
        view = content

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20)
        ])
        let brand = label(20, weight: .semibold)
        brand.stringValue = "LabHub"
        let header = row([brand, fleetState, NSView(), refreshButton,
                          symbolButton("设置", symbol: "gearshape", action: #selector(openSettings))])
        chooser.controlSize = .regular
        chooser.font = .systemFont(ofSize: 14, weight: .medium)
        chooser.target = self
        chooser.action = #selector(selectDevice)
        chooser.setAccessibilityLabel("选择设备")
        chooser.lineBreakMode = .byTruncatingTail
        chooser.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        uptimeInfo.setAccessibilityIdentifier("popover.uptime")

        status.font = .systemFont(ofSize: 11)
        status.maximumNumberOfLines = 2
        status.preferredMaxLayoutWidth = Self.panelSize.width - 40
        status.cell?.truncatesLastVisibleLine = true
        let statusRow = row([warningIcon, status])
        statusRow.spacing = 6
        statusRow.alignment = .centerY
        warningIcon.setContentHuggingPriority(.required, for: .horizontal)
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let dashboardButton = button("完整控制台", action: #selector(openDashboard))
        dashboardButton.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: nil)
        dashboardButton.imagePosition = .imageLeading
        dashboardButton.keyEquivalent = "\r"
        dashboardButton.toolTip = "打开 LabHub 主窗口"
        dashboardButton.setAccessibilityIdentifier("open-console")
        let footer = row([dashboardButton, NSView(), button("退出", action: #selector(quit))])
        let metrics = MetricGroup(top: [gpuTile, memoryTile], bottom: [diskTile, ipTile])
        metrics.heightAnchor.constraint(equalToConstant: 244).isActive = true
        let divider = NSBox()
        divider.boxType = .separator
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        for item in [header, chooser, deviceInfo, uptimeInfo, metrics, statusRow, divider, footer] as [NSView] {
            stack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        status.heightAnchor.constraint(equalToConstant: 30).isActive = true
        stack.setCustomSpacing(5, after: chooser)
        stack.setCustomSpacing(3, after: deviceInfo)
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

    func render(fleet: Fleet?, stale: Bool, error: String?, receivedAt: Date?, configured: Bool, refreshing: Bool) {
        self.fleet = fleet
        self.stale = stale
        self.error = error
        self.receivedAt = receivedAt
        self.configured = configured
        self.refreshing = refreshing
        _ = view
        let devices = fleet?.devices ?? []
        let online = devices.filter { $0.status == "online" }.count
        let summary = stale ? (receivedAt == nil ? "等待连接" : "状态未知") : "\(online) / \(devices.count) 在线"
        fleetState.stringValue = (fleet?.demo == true ? "演示 · " : "") + summary
        refreshButton.toolTip = refreshing ? "正在同步设备数据" : "刷新"
        refreshButton.isEnabled = configured && !refreshing
        updateChooser(devices)
        updateDevice()
    }

    private func updateChooser(_ devices: [Device]) {
        let selected = devices.firstIndex { $0.id == selectedID } ?? 0
        selectedID = devices.isEmpty ? nil : devices[selected].id
        chooser.isEnabled = !devices.isEmpty
        if devices.isEmpty {
            let placeholder = configured ? "等待设备接入" : "连接你的 LabHub"
            if chooser.itemArray.count != 1 || chooser.lastItem?.representedObject != nil || chooser.title != placeholder {
                chooser.removeAllItems()
                chooser.addItem(withTitle: placeholder)
            }
            return
        }
        // NSPopUpButton.addItem(withTitle:) coalesces identical titles. Agents have
        // distinct IDs but can share a display name (and status), so insert menu items.
        if chooser.itemArray.count != devices.count || zip(chooser.itemArray, devices).contains(where: {
            ($0.0.representedObject as? String) != $0.1.id
        }) {
            chooser.removeAllItems()
            for device in devices {
                let item = NSMenuItem(title: device.name, action: nil, keyEquivalent: "")
                item.representedObject = device.id
                chooser.menu?.addItem(item)
            }
        }
        let names = Dictionary(grouping: devices, by: \.name)
        for (item, device) in zip(chooser.itemArray, devices) {
            let state = stale ? "状态未知" : device.statusLabel
            let display = names[device.name]?.count == 1 ? device.name : "\(device.name) (\(device.id))"
            let title = "\(display)  ·  \(state)"
            if item.title != title { item.title = title }
        }
        chooser.selectItem(at: selected)
    }

    @objc private func selectDevice() {
        selectedID = chooser.selectedItem?.representedObject as? String
        updateDevice()
    }

    private func updateDevice() {
        let device = fleet?.devices.first { $0.id == selectedID }
        let snapshot = device?.snapshot
        uptimeInfo.stringValue = device?.uptimeLabel(stale: stale) ?? "开机时长 —"
        if let snapshot {
            let os = ["darwin": "macOS", "linux": "Linux", "windows": "Windows"][snapshot.os] ?? snapshot.os
            let historic = stale || device?.status != "online"
            deviceInfo.stringValue = "\(os)  ·  CPU \(String(format: "%.0f%%", snapshot.cpuPercent))" + (historic ? "  ·  上次采集数据" : "")
        } else if let device, let os = device.discoveredOS {
            deviceInfo.stringValue = "\(device.discoveryLabel) · \(os) · 尚无采集数据"
        } else {
            deviceInfo.stringValue = device == nil ? "尚无设备数据" : "尚无采集数据"
        }

        if let gpus = snapshot?.gpus, let gpu = gpus.first {
            let identification = gpus.count == 1 ? gpu.name : "\(gpu.name) · 1 / \(gpus.count) 块"
            if gpu.memoryKind == "unified" {
                let capacity = gpu.memoryTotal > 0 ? "共享容量 \(compact(gpu.memoryTotal))" : "与系统内存共享"
                gpuTile.show("统一内存", "\(capacity)\n\(identification)")
            } else if gpu.memoryTotal > 0 {
                let total = compact(gpu.memoryTotal)
                let value = gpu.memoryUsedKnown ? compact(gpu.memoryUsed) : "用量未知"
                gpuTile.show(value, "\(gpu.memoryUsedKnown ? "已用 / " : "总显存 ")\(total)\n\(identification)",
                             ratio: gpu.memoryUsedKnown ? Double(gpu.memoryUsed) / Double(gpu.memoryTotal) : nil)
            } else {
                gpuTile.show("不可获取", "\(identification)\n显存用量不可用")
            }
        } else {
            gpuTile.show("—", snapshot == nil ? "等待显存数据" : "未获得 GPU 显存指标")
        }
        if let memory = snapshot?.memory, memory.total > 0 {
            memoryTile.show(compact(memory.used), "已用 / \(compact(memory.total)) 总内存", ratio: memory.percent / 100)
        } else {
            memoryTile.show("—", snapshot == nil ? "等待内存数据" : "未获得内存数据")
        }
        if let disks = snapshot?.disks, let disk = disks.min(by: { $0.free < $1.free }) {
            let caption = disks.count > 1 ? "最少可用" : "可用"
            diskTile.show(diskCapacity(disk.free), "\(caption) · 总计 \(diskCapacity(disk.total))\n\(disk.displayName) · 已用 \(String(format: "%.0f%%", disk.percent))",
                          ratio: disk.percent / 100)
            if disk.displayName != disk.path { diskTile.toolTip?.append("\n\(disk.path)") }
        } else {
            diskTile.show("—", snapshot == nil ? "等待磁盘数据" : "未获得磁盘数据")
        }
        let ips = snapshot?.ips ?? device?.discoveredIPs ?? []
        // Tailscale uses 100.64.0.0/10 and fd7a:115c:a1e0::/48.
        let addresses = ips.filter(isOverlayAddress) + ips.filter { !isOverlayAddress($0) }
        if let primary = addresses.first {
            let remaining = addresses.dropFirst()
            let source = snapshot == nil ? device?.discoveryLabel : nil
            let detail = ([source].compactMap { $0 } + remaining).joined(separator: "\n")
            ipTile.show(primary, detail.isEmpty ? "设备接口地址" : detail)
        } else {
            ipTile.show("—", snapshot == nil ? "等待网络地址" : "未获得网络地址")
        }
        updateStatus(device)
    }

    private func isOverlayAddress(_ address: String) -> Bool {
        if address.lowercased().hasPrefix("fd7a:115c:a1e0:") { return true }
        let octets = address.split(separator: ".")
        return octets.count == 4 && octets[0] == "100" && UInt8(octets[1]).map { (64...127).contains($0) } == true
    }

    private func updateStatus(_ device: Device?) {
        var message: String
        var warning = false
        if let error {
            message = "连接异常 · \(error)"
            warning = true
        } else if !configured {
            message = "在设置中填写汇总端地址与查看令牌。"
        } else if receivedAt == nil {
            message = refreshing ? "正在连接汇总端…" : "等待首次同步"
        } else if stale {
            message = "数据已过期，请检查汇总端连接。"
            warning = true
        } else if let device, device.status != "online" {
            switch device.status {
            case "collector_unavailable": message = "采集器不可达，请检查采集器是否运行及网络权限。"
            case "metrics_unavailable": message = "采集器未提供有效指标。"
            case "discovery_unavailable": message = "Hub 无法确认设备状态，请检查 Tailscale 连接。"
            default: message = device.statusLabel
            }
            warning = device.status != "pending"
        } else if let alert = device?.alerts.first {
            message = alert.message
            warning = true
        } else if let receivedAt {
            message = "\(receivedAt.formatted(date: .omitted, time: .standard)) 已刷新 · 每 15 秒同步"
        } else {
            message = "等待首次同步"
        }
        if (stale || device?.status != "online"), let seen = device?.lastSeen {
            message += "\n最近收到数据 \(readableDate(seen))"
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
        return date.formatted(date: .numeric, time: .standard)
    }

    @objc private func refresh() { onRefresh?() }
    @objc private func openDashboard() { onDashboard?() }
    @objc private func openSettings() { onSettings?() }
    @objc private func quit() { onQuit?() }
}
