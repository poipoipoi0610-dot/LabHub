import Foundation

struct DeviceAlert: Identifiable {
    struct ID: Hashable, Codable {
        let device: String
        let code: String
        let resource: String
        let occurrence: Int
    }

    struct Payload: Decodable {
        let level, message: String
        let code, resource: String?

        var kind: String {
            if let code, !code.isEmpty { return code }
            if message.hasPrefix("内存使用率 ") { return "memory" }
            if message.contains(" 显存使用率") { return "vram" }
            if message.contains(" 剩余 ") { return "disk" }
            return "message"
        }

        private func label(before separator: String) -> String {
            guard let range = message.range(of: separator, options: .backwards) else { return message }
            return String(message[..<range.lowerBound])
        }

        // Legacy Hubs name the resource in the message. Same-named resources occur
        // in snapshot order, with only the ones crossing the threshold included.
        func sources(in snapshot: Snapshot?) -> [String] {
            if let resource, !resource.isEmpty { return [resource] }
            switch kind {
            case "disk":
                let name = label(before: " 剩余 ")
                let disks = snapshot?.disks.filter { $0.displayName == name } ?? []
                if disks.count == 1 { return [disks[0].path] }
                let paths = disks.filter { disk in
                    if level == "critical" { return disk.percent >= 97 }
                    return disk.percent < 97 && (disk.percent >= 90 || (disk.total >= (32 << 30) && disk.free < (10 << 30)))
                }.map(\.path)
                return paths.isEmpty ? [name] : paths
            case "vram":
                let name = label(before: " 显存使用率")
                let indices = snapshot?.gpus.enumerated().filter {
                    $0.element.name == name && ($0.element.memoryPercent ?? 0) >= 95
                }.map { String($0.offset) } ?? []
                return indices.isEmpty ? [name] : indices
            case "memory", "offline", "collector_unavailable", "metrics_unavailable", "discovery_unavailable":
                return [""]
            default:
                return [message]
            }
        }
    }

    let id: ID
    let level, message: String

    // The Hub sends Chinese descriptions. Translate its known message formats
    // for display while retaining device names, measurements and alert IDs.
    var displayMessage: String {
        guard AppLanguage.current.isEnglish else { return message }
        switch message {
        case "设备离线，以下为最后一次上报的数据": return "Device offline. Showing the last reported sample."
        case "Tailscale 显示设备离线": return "Tailscale reports this device is offline."
        case "设备在 Tailscale 在线，Hub 无法连接采集器": return "Online in Tailscale, but the hub cannot reach the collector."
        case "采集器未提供有效的近期指标": return "The collector has no recent metrics."
        case "本机当前无法确认此 Tailscale 设备的状态": return "The hub cannot determine this device’s Tailscale status."
        default: break
        }
        let memoryPrefix = "内存使用率 "
        let vramSuffix = " 显存使用率超过 95%"
        if id.code == "memory", message.hasPrefix(memoryPrefix) {
            return "Memory usage " + message.dropFirst(memoryPrefix.count)
        }
        if id.code == "vram", message.hasSuffix(vramSuffix) {
            return String(message.dropLast(vramSuffix.count)) + " VRAM usage exceeds 95%."
        }
        if id.code == "disk", message.hasSuffix("）"),
           let free = message.range(of: " 剩余 ", options: .backwards),
           let used = message.range(of: "（已用 ", range: free.upperBound..<message.endIndex) {
            let volume = message[..<free.lowerBound]
            let available = message[free.upperBound..<used.lowerBound]
            let percentage = message[used.upperBound...].dropLast()
            return "\(volume) · \(available) free (\(percentage) used)"
        }
        return message
    }

    static func identify(_ alerts: [Payload], device: String, snapshot: Snapshot?) -> [Self] {
        var legacyOffsets: [[String]: Int] = [:]
        var occurrences: [ID: Int] = [:]
        return alerts.map { alert in
            let sources = alert.sources(in: snapshot)
            var subject = sources[0]
            if sources.count > 1 {
                let group = [alert.kind, alert.level] + sources
                let index = legacyOffsets[group, default: 0]
                legacyOffsets[group] = index + 1
                subject = sources[min(index, sources.count - 1)]
            }
            let base = ID(device: device, code: alert.kind, resource: subject, occurrence: 0)
            let index = occurrences[base, default: 0]
            occurrences[base] = index + 1
            let id = ID(device: device, code: alert.kind, resource: subject, occurrence: index)
            return Self(id: id, level: alert.level, message: alert.message)
        }
    }
}

func localizedCollectorMessage(_ message: String) -> String {
    guard AppLanguage.current.isEnglish else { return message }
    switch message {
    case "Apple Silicon 使用统一内存，当前不采集 GPU 独占用量":
        return "Apple silicon uses unified memory. Dedicated GPU memory usage is unavailable."
    case "正在读取本机 Tailscale 状态": return "Reading Tailscale status on the hub…"
    case "演示模式不读取本机 Tailscale 设备": return "Local Tailscale discovery is turned off in demo mode."
    case "未找到 Tailscale 客户端，请安装并登录官方客户端": return "Install the Tailscale client on the hub and sign in."
    case "无法读取 Tailscale 状态，请检查本机客户端是否已启动并登录": return "Check that Tailscale is running on the hub and signed in."
    case "Tailscale 客户端返回了无效的设备列表": return "Tailscale returned an invalid device list."
    case "Tailscale 未提供本机节点 ID": return "Tailscale did not report the local node ID."
    default:
        let prefix = "Tailscale 尚未连接（", suffix = "），请在官方客户端登录并连接"
        if message.hasPrefix(prefix), message.hasSuffix(suffix) {
            let state = message.dropFirst(prefix.count).dropLast(suffix.count)
            return "Tailscale is disconnected (\(state)). Sign in and connect using the Tailscale client."
        }
        return message
    }
}

final class AlertInbox {
    private let defaults: UserDefaults
    private var storageKey: String?
    private var active: [DeviceAlert.ID: String] = [:]
    private var receipts: [DeviceAlert.ID: String] = [:]

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var unread: Set<DeviceAlert.ID> {
        Set(active.compactMap { id, level in
            let seen = receipts[id]
            return seen == level || (seen == "critical" && level == "warning") ? nil : id
        })
    }

    // Only a successful fleet response can establish that a condition has cleared.
    func receive(_ fleet: Fleet, from hub: URL) {
        let key = "alertReceipts.v1.\(fleet.demo ? "demo" : "live").\(hub.absoluteString)"
        if storageKey != key {
            storageKey = key
            receipts = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([DeviceAlert.ID: String].self, from: $0) } ?? [:]
        }
        active.removeAll(keepingCapacity: true)
        var unavailable = Set<String>()
        for device in fleet.devices {
            for alert in device.alerts { active[alert.id] = alert.level }
            if device.status != "online" || device.snapshot == nil { unavailable.insert(device.id) }
        }
        let retained = receipts.filter { id, _ in
            if active[id] != nil { return true }
            // An offline collector cannot tell us whether its resource pressure has cleared.
            return unavailable.contains(id.device) && ["disk", "memory", "vram"].contains(id.code)
        }
        if retained != receipts {
            receipts = retained
            save()
        }
    }

    @discardableResult func acknowledge(_ alert: DeviceAlert) -> Bool {
        guard active[alert.id] == alert.level, unread.contains(alert.id) else { return false }
        receipts[alert.id] = alert.level
        save()
        return true
    }

    private func save() {
        guard let storageKey else { return }
        if receipts.isEmpty { defaults.removeObject(forKey: storageKey) }
        else if let data = try? JSONEncoder().encode(receipts) { defaults.set(data, forKey: storageKey) }
    }
}
