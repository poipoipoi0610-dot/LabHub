import AppKit
import SwiftUI
import Foundation
import Security
import Darwin

// Keep the wire model deliberately small. Unknown server fields are ignored,
// while a missing snapshot represents a device that has never reported.
struct Fleet: Decodable {
    var devices: [Device]
    let demo: Bool
    let canRename: Bool?
    enum CodingKeys: String, CodingKey { case devices, demo, canRename = "can_rename" }
}

enum DeviceSystem: Equatable {
    case apple(String), linux, windows, other(String)

    init(_ reported: String?, fallback: String? = nil) {
        let name = [reported, fallback].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        switch name.lowercased() {
        case "darwin", "macos", "mac os x", "os x": self = .apple("macOS")
        case "ios": self = .apple("iOS")
        case "ipados": self = .apple("iPadOS")
        case "tvos": self = .apple("tvOS")
        case "linux": self = .linux
        case "windows": self = .windows
        default: self = .other(name)
        }
    }

    var displayName: String {
        switch self {
        case .apple(let name): return name
        case .linux: return "Linux"
        case .windows: return "Windows"
        case .other(let name): return name.isEmpty ? L("系统未知", "Unknown OS") : name
        }
    }
}

struct Device: Decodable {
    let id: String
    var name: String
    var customName: String
    var sourceName: String
    let status: String
    let lastSeen: String?
    let snapshot: Snapshot?
    let alerts: [DeviceAlert]
    let history: [HistoryPoint]
    let discoveredOS: String?
    let discoveredIPs: [String]
    var operatingSystem: DeviceSystem { DeviceSystem(snapshot?.os, fallback: discoveredOS) }
    var orderedAddresses: [String] {
        let reported = snapshot?.ips ?? []
        let ips = reported.isEmpty ? discoveredIPs : reported
        return ips.filter(Self.isOverlayAddress) + ips.filter { !Self.isOverlayAddress($0) }
    }
    private static func isOverlayAddress(_ address: String) -> Bool {
        if address.lowercased().hasPrefix("fd7a:115c:a1e0:") { return true }
        let octets = address.split(separator: ".")
        return octets.count == 4 && octets[0] == "100" && UInt8(octets[1]).map { (64...127).contains($0) } == true
    }
    static func overviewOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        let leftOnline = lhs.status == "online", rightOnline = rhs.status == "online"
        if leftOnline != rightOnline { return leftOnline }
        let order = lhs.name.localizedStandardCompare(rhs.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }
    var discoveryLabel: String {
        ["discovery_unavailable", "offline", "pending"].contains(status) ? L("上次发现", "Last discovered") : L("Tailscale 发现", "Discovered by Tailscale")
    }
    var statusLabel: String {
        switch status {
        case "online": return L("在线", "Online")
        case "offline": return L("设备离线", "Offline")
        case "pending": return id.hasPrefix("ts:") ? L("等待首次采集", "Awaiting first sample") : L("等待上报", "Awaiting report")
        case "collector_unavailable": return L("采集器不可达", "Collector unreachable")
        case "metrics_unavailable": return L("指标不可用", "Metrics unavailable")
        case "discovery_unavailable": return L("设备发现不可用", "Discovery unavailable")
        default: return L("状态未知", "Status unknown")
        }
    }
    enum CodingKeys: String, CodingKey {
        case id, name, status, snapshot, alerts, history
        case customName = "custom_name", sourceName = "source_name"
        case lastSeen = "last_seen"
        case discoveredOS = "os", discoveredIPs = "ips"
    }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        name = try fields.decode(String.self, forKey: .name)
        customName = try fields.decodeIfPresent(String.self, forKey: .customName) ?? ""
        sourceName = try fields.decodeIfPresent(String.self, forKey: .sourceName) ?? name
        status = try fields.decode(String.self, forKey: .status)
        lastSeen = try fields.decodeIfPresent(String.self, forKey: .lastSeen)
        snapshot = try fields.decodeIfPresent(Snapshot.self, forKey: .snapshot)
        history = try fields.decodeIfPresent([HistoryPoint].self, forKey: .history) ?? []
        let payloads = try fields.decodeIfPresent([DeviceAlert.Payload].self, forKey: .alerts) ?? []
        alerts = DeviceAlert.identify(payloads, device: id, snapshot: snapshot)
        discoveredOS = try fields.decodeIfPresent(String.self, forKey: .discoveredOS)
        discoveredIPs = try fields.decodeIfPresent([String].self, forKey: .discoveredIPs) ?? []
    }
}
struct HistoryPoint: Decodable {
    let timestamp: String
    let cpuPercent: Double
    let memoryPercent: Double
    let diskPercent: Double
    enum CodingKeys: String, CodingKey {
        case timestamp
        case cpuPercent = "cpu_percent"
        case memoryPercent = "memory_percent"
        case diskPercent = "disk_percent"
    }
}
struct NetworkCounters: Decodable {
    let sentBytes: UInt64
    let recvBytes: UInt64
    enum CodingKeys: String, CodingKey {
        case sentBytes = "sent_bytes"
        case recvBytes = "recv_bytes"
    }
}
struct Temperature: Decodable { let sensor: String; let celsius: Double }
struct Snapshot: Decodable {
    let arch: String?
    let hostname: String?
    let timestamp: String?
    let uptimeSeconds: UInt64?
    let network: NetworkCounters?
    let temperatures: [Temperature]
    let os: String
    let ips: [String]
    let cpuPercent: Double
    let memory: Memory
    let disks: [Disk]
    let gpus: [GPU]
    let warnings: [String]

    var overviewDisk: Disk? {
        disks.filter(\.isLocalStorageVolume).max { left, right in
            if left.total != right.total { return left.total < right.total }
            // APFS can report the same capacity for its system and writable Data volume.
            if left.path == "/System/Volumes/Data" { return false }
            if right.path == "/System/Volumes/Data" { return true }
            return left.path > right.path
        }
    }

    var overviewGPUIndex: Int? {
        gpus.indices.max { (gpus[$0].memoryPercent ?? -1) < (gpus[$1].memoryPercent ?? -1) }
    }

    var uptimeText: String? {
        // Older collectors also send a zero when the system uptime query fails.
        guard let seconds = uptimeSeconds,
              !warnings.contains(where: { $0.hasPrefix("Uptime unavailable:") }) else { return nil }
        let days = seconds / 86_400
        let hours = seconds / 3_600 % 24
        let minutes = seconds / 60 % 60
        if days > 0 { return L("\(days) 天 \(hours) 小时 \(minutes) 分钟", "\(days)d \(hours)h \(minutes)m") }
        if hours > 0 { return L("\(hours) 小时 \(minutes) 分钟", "\(hours)h \(minutes)m") }
        return minutes > 0 ? L("\(minutes) 分钟", "\(minutes)m") : L("不足 1 分钟", "Less than a minute")
    }
    enum CodingKeys: String, CodingKey {
        case os, ips, memory, disks, gpus, warnings, arch, hostname, timestamp, network, temperatures
        case uptimeSeconds = "uptime_seconds"
        case cpuPercent = "cpu_percent"
    }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        arch = try fields.decodeIfPresent(String.self, forKey: .arch)
        hostname = try fields.decodeIfPresent(String.self, forKey: .hostname)
        timestamp = try fields.decodeIfPresent(String.self, forKey: .timestamp)
        uptimeSeconds = try fields.decodeIfPresent(UInt64.self, forKey: .uptimeSeconds)
        network = try fields.decodeIfPresent(NetworkCounters.self, forKey: .network)
        temperatures = try fields.decodeIfPresent([Temperature].self, forKey: .temperatures) ?? []
        os = try fields.decode(String.self, forKey: .os)
        cpuPercent = try fields.decode(Double.self, forKey: .cpuPercent)
        memory = try fields.decode(Memory.self, forKey: .memory)
        ips = try fields.decodeIfPresent([String].self, forKey: .ips) ?? []
        disks = try fields.decodeIfPresent([Disk].self, forKey: .disks) ?? []
        gpus = try fields.decodeIfPresent([GPU].self, forKey: .gpus) ?? []
        warnings = try fields.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }
}
struct Memory: Decodable { let percent: Double; let used: UInt64; let total: UInt64 }
struct GPU: Decodable {
    let name: String
    let memoryUsed: UInt64
    let memoryTotal: UInt64
    let memoryKind: String
    let memoryUsedKnown: Bool
    let utilizationPercent: Double?
    let temperatureC: Double?
    var memoryPercent: Double? {
        guard memoryKind != "unified", memoryUsedKnown, memoryTotal > 0 else { return nil }
        return min(100, 100 * Double(memoryUsed) / Double(memoryTotal))
    }
    enum CodingKeys: String, CodingKey {
        case name
        case memoryUsed = "memory_used"
        case memoryTotal = "memory_total"
        case utilizationPercent = "utilization_percent"
        case temperatureC = "temperature_c"
        case memoryKind = "memory_kind"
        case memoryUsedKnown = "memory_used_known"
    }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        name = try fields.decode(String.self, forKey: .name)
        utilizationPercent = try fields.decodeIfPresent(Double.self, forKey: .utilizationPercent)
        temperatureC = try fields.decodeIfPresent(Double.self, forKey: .temperatureC)
        let reportedUsed = try fields.decodeIfPresent(UInt64.self, forKey: .memoryUsed)
        memoryUsed = reportedUsed ?? 0
        memoryTotal = try fields.decodeIfPresent(UInt64.self, forKey: .memoryTotal) ?? 0
        memoryKind = try fields.decodeIfPresent(String.self, forKey: .memoryKind) ?? "unknown"
        memoryUsedKnown = try fields.decodeIfPresent(Bool.self, forKey: .memoryUsedKnown) == true && reportedUsed != nil
    }
}
struct Disk: Decodable {
    let path: String
    let volumeName: String?
    let filesystem: String?
    let device: String?
    let free: UInt64
    let total: UInt64
    let percent: Double

    enum CodingKeys: String, CodingKey {
        case path, free, total, percent, filesystem, device
        case volumeName = "volume_name"
    }
    var displayName: String {
        guard let volumeName, !volumeName.isEmpty else { return path }
        return volumeName
    }

    private static let nonLocalFilesystems: Set<String> = [
        "smbfs", "smb3", "cifs", "nfs", "nfs4", "afpfs", "webdav", "davfs", "davfs2",
        "sshfs", "fuse.sshfs", "fuse.rclone", "9p", "virtiofs", "ceph", "lustre", "glusterfs",
        "tmpfs", "devtmpfs", "ramfs", "overlay", "aufs", "squashfs", "autofs", "proc", "sysfs"
    ]

    private static func isNetworkLocation(_ location: String) -> Bool {
        let name = location.replacingOccurrences(of: "\\", with: "/").lowercased()
        if name.hasPrefix("//?/unc/") { return true }
        if name.hasPrefix("//") { return !name.hasPrefix("//?/") && !name.hasPrefix("//./") }
        // An NFS/SSHFS source is host:/path, while a Windows drive is C:/path.
        guard let colon = name.range(of: ":/") else { return false }
        return name.distance(from: name.startIndex, to: colon.lowerBound) > 1
    }

    var isLocalStorageVolume: Bool {
        guard total > 0, !path.isEmpty, !Self.nonLocalFilesystems.contains(filesystem?.lowercased() ?? ""),
              !Self.isNetworkLocation(path), !Self.isNetworkLocation(device ?? "") else { return false }
        let mount = path.lowercased()
        for helper in ["/boot", "/efi", "/mnt/factory", "/recovery"] {
            if mount == helper || mount.hasPrefix(helper + "/") { return false }
        }
        return !mount.hasPrefix("/system/volumes/") || mount == "/system/volumes/data"
    }

    var overviewDescription: String {
        L("容量最大的本地存储卷 · \(path)\n可用 \(diskCapacity(free)) / 总计 \(diskCapacity(total))", "Largest local volume · \(path)\n\(diskCapacity(free)) free of \(diskCapacity(total))")
    }
    var overviewName: String { displayName == "/" ? L("系统卷 /", "System volume /") : displayName }
}

// System Settings uses decimal units for storage. RAM and VRAM keep their binary units.
func diskCapacity(_ bytes: UInt64) -> String {
    var amount = Double(bytes)
    var unit = "B"
    for nextUnit in ["kB", "MB", "GB", "TB", "PB", "EB"] {
        guard amount >= 1_000 else { break }
        amount /= 1_000
        unit = nextUnit
    }
    return "\(amount.formatted(.number.precision(.fractionLength(0...2)).locale(AppLanguage.current.locale))) \(unit)"
}
enum SetupError: LocalizedError {
    case invalidURL
    case insecurePublicURL
    case keychain(OSStatus)
    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return L("请输入汇总端的完整地址，如 http://100.80.10.20:7331。地址不能包含账户、路径、查询参数或令牌。", "Enter the full Hub address, such as http://100.80.10.20:7331. Omit credentials, paths, queries, and tokens.")
        case .insecurePublicURL:
            return L("公网地址需要 HTTPS。HTTP 仅支持局域网 IP、localhost、Tailscale IP、.ts.net、.local 或单段 MagicDNS 主机名。", "Public addresses require HTTPS. HTTP supports LAN and Tailscale IPs, localhost, .ts.net, .local, and single-label MagicDNS names.")
        case .keychain(let status):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? L("未知错误", "Unknown error")
            return L("无法访问 macOS 钥匙串：\(detail)（\(status)）。", "Couldn’t access the macOS Keychain (\(status)). \(detail)")
        }
    }
}

enum HubAddress {
    static func parse(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.port == nil || (1...65535).contains(parts.port!),
              !host.contains(where: { $0.isWhitespace }) else { throw SetupError.invalidURL }
        if scheme == "http" && !isPrivateHost(host) { throw SetupError.insecurePublicURL }
        parts.scheme = scheme
        parts.host = host.lowercased()
        if (scheme == "http" && parts.port == 80) || (scheme == "https" && parts.port == 443) { parts.port = nil }
        parts.path = ""
        guard let url = parts.url else { throw SetupError.invalidURL }
        return url
    }

    private static func isPrivateHost(_ input: String) -> Bool {
        let host = input.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".ts.net") {
            return true
        }
        // Validate numeric addresses before considering a single-label DNS name.
        var address4 = in_addr()
        if inet_pton(AF_INET, host, &address4) == 1 {
            let octets = host.split(separator: ".").compactMap { Int($0) }
            guard octets.count == 4 else { return false }
            return octets[0] == 10 || octets[0] == 127 ||
                (octets[0] == 172 && (16...31).contains(octets[1])) ||
                (octets[0] == 192 && octets[1] == 168) ||
                (octets[0] == 169 && octets[1] == 254) ||
                (octets[0] == 100 && (64...127).contains(octets[1]))
        }
        var address6 = in6_addr()
        if inet_pton(AF_INET6, host, &address6) == 1 {
            return withUnsafeBytes(of: address6) { bytes in
                let loopback = bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
                let uniqueLocal = (bytes[0] & 0xfe) == 0xfc
                let linkLocal = bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80
                return loopback || uniqueLocal || linkLocal
            }
        }
        // A MagicDNS short hostname cannot be numeric or contain URL punctuation.
        // URL loading may interpret a hexadecimal integer as an IPv4 address.
        if host.hasPrefix("0x") && host.dropFirst(2).allSatisfy({ $0.isHexDigit }) { return false }
        return !host.contains(".") && !host.isEmpty &&
            host.contains(where: { $0.isLetter }) &&
            host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}

enum TokenStore {
    private static var query: [String: Any] {
        let identifier = Bundle.main.bundleIdentifier ?? "app.labhub.menubar"
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: identifier + ".viewer",
                kSecAttrAccount as String: "default"]
    }
    static func load(for hub: URL) throws -> String {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess else { throw SetupError.keychain(status) }
        guard let item = result as? [String: Any], let data = item[kSecValueData as String] as? Data,
              let token = String(data: data, encoding: .utf8) else { throw SetupError.keychain(errSecDecode) }
        if let origin = item[kSecAttrGeneric as String] as? Data, !origin.isEmpty {
            return origin == Data(hub.absoluteString.utf8) ? token : ""
        }
        // Earlier builds kept just the token. Bind it to the saved Hub on first launch.
        try save(token, for: hub)
        return token
    }
    static func save(_ token: String, for hub: URL) throws {
        if token.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw SetupError.keychain(status) }
            return
        }
        // The origin and secret change atomically even if saving preferences is interrupted.
        let update = [kSecValueData as String: Data(token.utf8), kSecAttrGeneric as String: Data(hub.absoluteString.utf8)]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(update) { _, new in new }
            item[kSecAttrLabel as String] = L("LabHub 查看令牌", "LabHub viewer token")
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw SetupError.keychain(addStatus) }
        } else if status != errSecSuccess { throw SetupError.keychain(status) }
    }
}

// Do not forward a bearer token to a redirect target. Configure the final hub URL.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct HubResponseError: LocalizedError {
    let message: String
    let statusCode: Int?
    init(_ message: String, statusCode: Int? = nil) { self.message = message; self.statusCode = statusCode }
    var errorDescription: String? { message }
}

struct DeviceNameChange: Encodable {
    let name: String
    let previousName: String
    enum CodingKeys: String, CodingKey { case name, previousName = "previous_name" }
}

struct DeviceNameResult: Decodable {
    let id, name, sourceName, customName: String
    enum CodingKeys: String, CodingKey { case id, name, sourceName = "source_name", customName = "custom_name" }
}

enum HubClient {
    static func rename(_ id: String, change: DeviceNameChange, from hub: URL, token: String, session: URLSession,
                       completion: @escaping (Result<DeviceNameResult, Error>) -> Void) throws -> URLSessionDataTask {
        let endpoint = hub.appending(component: "api").appending(component: "devices").appending(component: id).appending(component: "name")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(change)
        return send(request, token: token, session: session, completion: completion)
    }

    static func fetch(from hub: URL, token: String, session: URLSession, includeHistory: Bool = false,
                      completion: @escaping (Result<Fleet, Error>) -> Void) -> URLSessionDataTask {
        let devices = hub.appendingPathComponent("api/devices")
        let endpoint = includeHistory ? devices : devices.appending(queryItems: [URLQueryItem(name: "history", value: "0")])
        return send(URLRequest(url: endpoint), token: token, session: session, completion: completion)
    }

    static func send<Payload: Decodable>(_ input: URLRequest, token: String, session: URLSession,
                                         completion: @escaping (Result<Payload, Error>) -> Void) -> URLSessionDataTask {
        var request = input
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let task = session.dataTask(with: request) { data, response, error in
            let result = Result { () throws -> Payload in
                if let error = error { throw error }
                guard let response = response as? HTTPURLResponse else { throw HubResponseError(L("没有收到有效的 HTTP 响应。", "The Hub did not return a valid HTTP response.")) }
                switch response.statusCode {
                case 200:
                    guard let data = data, !data.isEmpty, data.count <= 8 * 1024 * 1024 else {
                        throw HubResponseError(L("汇总端返回的数据为空或过大。", "The Hub response was empty or too large."))
                    }
                    do { return try JSONDecoder().decode(Payload.self, from: data) }
                    catch { throw HubResponseError(L("汇总端返回了无法识别的数据，请确认版本和地址。", "The Hub returned unrecognized data. Check the Hub version and address.")) }
                case 401, 403: throw HubResponseError(L("查看权限不足，请检查连接设置中的令牌。", "Access denied. Check the viewer token in Settings."), statusCode: response.statusCode)
                case 300...399: throw HubResponseError(L("地址发生重定向，请填写最终汇总端地址。", "The Hub redirected the request. Enter its final address."))
                default: throw HubResponseError(L("汇总端返回 HTTP \(response.statusCode)。", "The Hub returned HTTP \(response.statusCode)."), statusCode: response.statusCode)
                }
            }
            DispatchQueue.main.async { completion(result) }
        }
        task.resume()
        return task
    }
}

private enum AppearanceMode: String, CaseIterable {
    case system, light, dark

    static let preferenceKey = "appearanceMode"
    static var saved: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    var title: String {
        switch self {
        case .system: return L("跟随系统", "System")
        case .light: return L("浅色", "Light")
        case .dark: return L("深色", "Dark")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum MenuBarIcon {
    static let wave: NSImage = {
        let image = Bundle.main.url(forResource: "MenuBarWave", withExtension: "svg")
            .flatMap { NSImage(contentsOf: $0) } ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)!
        image.isTemplate = true
        return image
    }()

    static let unread = badged {
        NSBezierPath(ovalIn: NSRect(x: 1.8, y: 1.8, width: 4.4, height: 4.4)).fill()
    }

    static let unavailable = badged {
        let cross = NSBezierPath()
        cross.lineWidth = 1.45
        cross.lineCapStyle = .round
        cross.move(to: NSPoint(x: 2.4, y: 2.3))
        cross.line(to: NSPoint(x: 5.6, y: 5.5))
        cross.move(to: NSPoint(x: 5.6, y: 2.3))
        cross.line(to: NSPoint(x: 2.4, y: 5.5))
        cross.stroke()
    }

    private static func badged(_ drawBadge: @escaping () -> Void) -> NSImage {
        let image = NSImage(size: wave.size, flipped: true) { rect in
            wave.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSColor.black.set()
            drawBadge()
            return true
        }
        image.isTemplate = true
        return image
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var timer: Timer?
    private var task: URLSessionDataTask?
    private var renameTask: URLSessionDataTask?
    private let consoleStore = ConsoleStore()
    private let overviewLayout = OverviewLayout()
    private let alertInbox = AlertInbox()
    private let tailSelection = TailSelectionStore()
    private var consoleWindow: NSWindow?
    private var gettingStartedWindow: NSWindow?
    private var fetchingHistory = false
    private let redirectGuard = NoRedirects()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
    }()
    private var hubURL: URL?
    private var token = ""
    private var fleet: Fleet?
    private var receivedAt: Date?
    private var errorMessage: String?
    private var generation = 0
    private var settings: NSWindow?
    private var urlField: NSTextField!
    private var tokenField: NSSecureTextField!
    private var settingsMessage: NSTextField!
    private var saveButton: NSButton!
    private var settingsCheck: URLSessionDataTask?
    private var settingsRevision = 0
    private var userEditedToken = false
    private var appearanceObservation: NSKeyValueObservation?
    private var dockIconResource: String?
    private let popover = NSPopover()
    private lazy var dashboard = DashboardController(layout: overviewLayout)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = AppearanceMode.saved.appearance
        // A status-item popover has its own appearance, separate from the main window.
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak popover] app, _ in
            popover?.appearance = app.effectiveAppearance
        }
        NSApp.setActivationPolicy(.regular)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(systemThemeChanged(_:)),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil,
            suspensionBehavior: .deliverImmediately)
        updateDockIcon()
        installMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.autoenablesItems = false
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        popover.behavior = .transient
        popover.contentSize = DashboardController.panelSize
        configureDashboard()
        if let value = UserDefaults.standard.string(forKey: "hubURL") {
            do {
                let url = try HubAddress.parse(value)
                token = try TokenStore.load(for: url)
                hubURL = url
                tailSelection.connect(to: url, token: token, session: session)
            } catch { errorMessage = error.localizedDescription }
        }
        updateStatus()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                         name: NSWorkspace.didWakeNotification, object: nil)
        if !ProcessInfo.processInfo.arguments.contains("--menu-bar-only") { openDashboard() }
        if hubURL != nil { startPolling(); refresh() }
    }

    private func configureDashboard() {
        popover.contentViewController = dashboard
        dashboard.onResize = { [weak popover] size in popover?.contentSize = size }
        dashboard.onRefresh = { [weak self] in self?.refresh() }
        dashboard.onDashboard = { [weak self] in self?.openDashboard() }
        dashboard.onSettings = { [weak self] in self?.showSettings() }
        dashboard.onQuit = { [weak self] in self?.quit() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDashboard()
        return false
    }

    private func installMainMenu() {
        let bar = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            bar.addItem(item)
            return menu
        }
        let app = submenu("LabHub")
        app.addItem(withTitle: L("关于 LabHub", "About LabHub"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: L("设置…", "Settings…"), action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: L("隐藏 LabHub", "Hide LabHub"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: L("退出 LabHub", "Quit LabHub"), action: #selector(quit), keyEquivalent: "q").target = self

        let edit = submenu(L("编辑", "Edit"))
        edit.addItem(withTitle: L("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("复制", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let view = submenu(L("显示", "View"))
        view.addItem(withTitle: L("刷新设备", "Refresh Devices"), action: #selector(refresh), keyEquivalent: "r").target = self
        let windows = submenu(L("窗口", "Window"))
        windows.addItem(withTitle: L("完整控制台", "Open Console"), action: #selector(openDashboard), keyEquivalent: "1").target = self
        windows.addItem(withTitle: L("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: L("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let help = submenu(L("帮助", "Help"))
        help.addItem(withTitle: L("快速入门", "Getting Started"), action: #selector(showGettingStarted), keyEquivalent: "").target = self
        NSApp.mainMenu = bar
        NSApp.windowsMenu = windows
        NSApp.helpMenu = help
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        task?.cancel()
        settingsCheck?.cancel()
        renameTask?.cancel()
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        session.invalidateAndCancel()
    }

    private func startPolling() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 1
    }

    @objc private func systemThemeChanged(_ notification: Notification) {
        updateDockIcon()
    }

    private func updateDockIcon() {
        // The Dock follows the desktop, even when the user overrides LabHub's windows.
        let style = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String
        let resource = style == "Dark" ? "LabHub-Dark" : "LabHub"
        guard dockIconResource != resource,
              let url = Bundle.main.url(forResource: resource, withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return }
        NSApp.applicationIconImage = image
        dockIconResource = resource
    }

    @objc private func didWake(_ notification: Notification) {
        updateDockIcon()
        updateStatus()
        if popover.isShown { updatePopover() }
        refresh()
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        updateStatus()
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            popover.performClose(nil)
            rebuildMenu()
            let bottom = button.isFlipped ? button.bounds.maxY : button.bounds.minY
            menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: bottom), in: button)
            return
        }
        if popover.isShown { popover.performClose(nil) }
        else {
            updatePopover()
            dashboard.showAll()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func updatePopover() {
        dashboard.render(fleet: fleet, stale: isStale, error: errorMessage, receivedAt: receivedAt,
                         configured: hubURL != nil, refreshing: task != nil, unreadAlerts: alertInbox.unread)
    }

    private func receive(_ fleet: Fleet, from url: URL) {
        alertInbox.receive(fleet, from: url)
        overviewLayout.receive(fleet, from: url)
        self.fleet = fleet
        receivedAt = Date()
        errorMessage = nil
    }

    private func acknowledge(_ alert: DeviceAlert, revision: Int) {
        guard revision == tailSelection.revision, alertInbox.acknowledge(alert) else { return }
        updateStatus()
        if popover.isShown { updatePopover() }
    }

    private var isStale: Bool {
        guard let receivedAt = receivedAt else { return true }
        return errorMessage != nil || Date().timeIntervalSince(receivedAt) > 40
    }

    private func updateStatus() {
        let unread = alertInbox.unread
        consoleStore.update(fleet: fleet, stale: isStale, error: errorMessage, receivedAt: receivedAt,
                            configured: hubURL != nil, refreshing: task != nil, connectionRevision: tailSelection.revision,
                            unreadAlerts: unread)
        guard let button = statusItem.button else { return }
        let image: NSImage
        let status: String
        if hubURL == nil {
            image = MenuBarIcon.wave
            button.title = " LabHub"
            status = L("尚未连接汇总端", "No Hub connected")
        } else if errorMessage == nil && receivedAt == nil {
            image = MenuBarIcon.wave
            button.title = " …"
            status = L("正在连接汇总端", "Connecting to Hub")
        } else if isStale {
            image = MenuBarIcon.unavailable
            button.title = " —"
            status = errorMessage ?? L("等待汇总端更新", "Waiting for a fresh Hub update")
        } else if let fleet = fleet {
            let online = fleet.devices.filter { $0.status == "online" }.count
            image = unread.isEmpty ? MenuBarIcon.wave : MenuBarIcon.unread
            button.title = fleet.demo ? L(" 演示 \(online)/\(fleet.devices.count)", " Demo \(online)/\(fleet.devices.count)") : " \(online)/\(fleet.devices.count)"
            let count = L("\(online) / \(fleet.devices.count) 台设备在线", "\(online) of \(fleet.devices.count) devices online")
            let alerts = unread.isEmpty ? "" : L(" · \(unread.count) 条未读提醒", " · \(unread.count) unread \(unread.count == 1 ? "alert" : "alerts")")
            status = (fleet.demo ? L("演示 · ", "Demo · ") : "") + count + alerts
        } else {
            image = MenuBarIcon.wave
            button.title = " …"
            status = L("正在获取设备状态", "Loading device status")
        }
        button.image = image
        button.imagePosition = .imageLeading
        button.toolTip = "LabHub · " + status
        button.setAccessibilityLabel("LabHub · " + status)
    }

    private func info(_ title: String, into target: NSMenu? = nil) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        (target ?? menu).addItem(item)
    }

    private func action(_ title: String, selector: Selector, key: String = "") {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        info(fleet?.demo == true ? L("LabHub · 演示数据", "LabHub · Demo data") : L("LabHub · 我的设备", "LabHub · My devices"))
        if let error = errorMessage { info(L("连接异常：\(truncate(error, limit: 70))", "Connection error · \(truncate(error, limit: 70))")) }
        else if isStale && hubURL != nil { info(L("等待刷新 · 当前数据不可视为实时状态", "Waiting for a fresh sample")) }
        if let date = receivedAt {
            let formatter = DateFormatter()
            formatter.locale = AppLanguage.current.locale
            formatter.dateFormat = "HH:mm:ss"
            info(L("上次成功刷新 \(formatter.string(from: date))\(isStale ? " · 已过期" : " · 每 15 秒刷新")", "Last updated \(formatter.string(from: date))\(isStale ? " · Stale" : " · Every 15 seconds")"))
        }
        menu.addItem(.separator())
        if let fleet = fleet, !fleet.devices.isEmpty {
            for device in fleet.devices {
                let state = isStale ? L("状态未知", "Status unknown") : device.statusLabel
                let item = NSMenuItem(title: "\(truncate(device.name, limit: 40)) · \(state)", action: nil, keyEquivalent: "")
                let details = NSMenu()
                info(L("设备 ID：\(truncate(device.id, limit: 60))", "Device ID · \(truncate(device.id, limit: 60))"), into: details)
                if let snapshot = device.snapshot {
                    if isStale || device.status != "online" { info(L("以下为最近一次成功采集的数据", "Last successful sample"), into: details) }
                    info("\(snapshot.os) · CPU \(percent(snapshot.cpuPercent))", into: details)
                    info(L("开机时长：\(snapshot.uptimeText ?? "未提供")", "Uptime · \(snapshot.uptimeText ?? "Unavailable")"), into: details)
                    info(L("内存：\(bytes(snapshot.memory.used)) / \(bytes(snapshot.memory.total))（\(percent(snapshot.memory.percent))）", "Memory · \(bytes(snapshot.memory.used)) / \(bytes(snapshot.memory.total)) (\(percent(snapshot.memory.percent)))"), into: details)
                    for ip in snapshot.ips { info(L("IP：\(ip)", "IP · \(ip)"), into: details) }
                    if snapshot.gpus.isEmpty { info(L("显存：不可获取", "VRAM unavailable"), into: details) }
                    for gpu in snapshot.gpus {
                        if gpu.memoryKind == "unified" { info(L("\(gpu.name)：统一内存，无独立显存", "\(gpu.name) · Unified memory"), into: details) }
                        else if gpu.memoryTotal > 0 {
                            let used = gpu.memoryUsedKnown ? bytes(gpu.memoryUsed) : L("用量未知", "Usage unknown")
                            info(L("\(truncate(gpu.name, limit: 32))：\(used) / \(bytes(gpu.memoryTotal)) 显存", "\(truncate(gpu.name, limit: 32)) · \(used) / \(bytes(gpu.memoryTotal)) VRAM"), into: details)
                        } else { info(L("\(truncate(gpu.name, limit: 32))：显存不可获取", "\(truncate(gpu.name, limit: 32)) · VRAM unavailable"), into: details) }
                    }
                    if snapshot.disks.isEmpty { info(L("未获得磁盘数据", "No disk data"), into: details) }
                    for disk in snapshot.disks {
                        info(L("\(truncate(disk.displayName, limit: 28))  可用 \(diskCapacity(disk.free)) / 总计 \(diskCapacity(disk.total))（已用 \(percent(disk.percent))）", "\(truncate(disk.displayName, limit: 28)) · \(diskCapacity(disk.free)) free of \(diskCapacity(disk.total)) (\(percent(disk.percent)) used)"), into: details)
                        details.items.last?.toolTip = disk.path
                    }
                    if let disk = snapshot.overviewDisk {
                        item.title += L(" · 磁盘可用 \(diskCapacity(disk.free))", " · \(diskCapacity(disk.free)) disk free")
                        item.toolTip = disk.overviewDescription
                    }
                    for warning in snapshot.warnings.prefix(5) {
                        info(L("采集提示：\(truncate(warning, limit: 95))", "Collector note · \(truncate(localizedCollectorMessage(warning), limit: 95))"), into: details)
                    }
                } else {
                    info(L("尚未收到这台设备的采集数据", "No samples from this device yet"), into: details)
                    if let os = device.discoveredOS { info("\(device.discoveryLabel) · \(os)", into: details) }
                    for ip in device.discoveredIPs { info("\(device.discoveryLabel) · \(ip)", into: details) }
                }
                for alert in device.alerts {
                    let label = consoleStore.state.unreadAlerts.contains(alert.id) ? (alert.level == "critical" ? L("严重", "Critical") : L("提醒", "Warning")) : L("已读", "Read")
                    info("\(label) · \(truncate(alert.displayMessage, limit: 95))", into: details)
                }
                if let date = device.lastSeen { info(L("最近收到数据：\(readableDate(date))", "Last seen · \(readableDate(date))"), into: details) }
                item.submenu = details
                menu.addItem(item)
            }
        } else if hubURL == nil { info(L("先设置你的汇总端地址", "Set your Hub address in Settings")) }
        else { info(fleet == nil ? L("尚未取得设备列表", "Waiting for device list") : L("尚无监控设备", "No monitored devices")) }
        menu.addItem(.separator())
        action(task == nil ? L("立即刷新", "Refresh Now") : L("正在刷新…", "Refreshing…"), selector: #selector(refresh), key: "r")
        menu.items.last?.isEnabled = hubURL != nil && task == nil
        action(L("完整控制台", "Open Console"), selector: #selector(openDashboard), key: "o")
        action(L("设置…", "Settings…"), selector: #selector(showSettings), key: ",")
        menu.addItem(.separator())
        action(L("退出 LabHub", "Quit LabHub"), selector: #selector(quit), key: "q")
    }

    @objc private func refresh() {
        guard task == nil, let url = hubURL else { return }
        let currentGeneration = generation
        fetchingHistory = consoleWindow?.isVisible == true
        task = HubClient.fetch(from: url, token: token, session: session, includeHistory: fetchingHistory) { [weak self] result in
            guard let self = self, self.generation == currentGeneration else { return }
            self.task = nil
            switch result {
            case .success(let fleet):
                self.receive(fleet, from: url)
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
            self.updateStatus()
            if self.popover.isShown { self.updatePopover() }
        }
        updateStatus()
        if popover.isShown { updatePopover() }
    }

    private func renameDevice(_ target: DeviceNameTarget, change: DeviceNameChange, completion: @escaping (Result<Void, Error>) -> Void) {
        guard target.connectionRevision == tailSelection.revision, fleet?.canRename == true, let url = hubURL, renameTask == nil else {
            completion(.failure(HubResponseError(L("当前连接无法修改名称，请重新打开设备详情。", "This connection can’t rename the device. Reopen device details."))))
            return
        }
        do {
            renameTask = try HubClient.rename(target.id, change: change, from: url, token: token, session: session) { [weak self] result in
                guard let self, target.connectionRevision == self.tailSelection.revision else { return }
                self.renameTask = nil
                do {
                    let updated = try result.get()
                    guard updated.id == target.id else { throw HubResponseError(L("汇总端返回了其他设备的名称。", "The Hub returned a name for a different device.")) }
                    if let index = self.fleet?.devices.firstIndex(where: { $0.id == updated.id }) {
                        self.fleet?.devices[index].name = updated.name
                        self.fleet?.devices[index].customName = updated.customName
                        self.fleet?.devices[index].sourceName = updated.sourceName
                    }
                    completion(.success(()))
                } catch { completion(.failure(error)) }
                // An earlier fleet request may still contain the previous name.
                self.generation += 1
                self.task?.cancel()
                self.task = nil
                self.refresh()
            }
        } catch { completion(.failure(error)) }
    }

    @objc private func openDashboard() {
        popover.performClose(nil)
        if consoleWindow == nil {
            let controller = NSHostingController(rootView: ConsoleView(
                store: consoleStore,
                overviewLayout: overviewLayout,
                tailSelection: tailSelection,
                onRename: renameDevice,
                onAcknowledge: acknowledge,
                onRefresh: { [weak self] in self?.refresh() },
                onSettings: { [weak self] in self?.showSettings() },
                onGettingStarted: { [weak self] in self?.showGettingStarted() }
            ))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 700),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "LabHub"
            window.identifier = NSUserInterfaceItemIdentifier("LabHubConsole")
            window.setAccessibilityIdentifier("LabHubConsole")
            window.tabbingMode = .disallowed
            window.toolbarStyle = .unified
            window.contentViewController = controller
            window.contentMinSize = NSSize(width: 780, height: 520)
            window.setContentSize(NSSize(width: 1040, height: 700))
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("LabHubConsole")
            consoleWindow = window
        }
        guard let window = consoleWindow else { return }
        let wasVisible = window.isVisible && !window.isMiniaturized
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !wasVisible {
            // A compact menu-bar poll in flight does not include trend samples.
            if task != nil && !fetchingHistory {
                generation += 1
                task?.cancel()
                task = nil
            }
            refresh()
        }
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "hubURL") == nil && !defaults.bool(forKey: "hasSeenGettingStarted") {
            showGettingStarted()
        }
    }

    @objc private func showGettingStarted() {
        popover.performClose(nil)
        if gettingStartedWindow == nil {
            let view = GettingStartedView(openSettings: { [weak self] in
                self?.gettingStartedWindow?.close()
                self?.showSettings()
            }, dismiss: { [weak self] in self?.gettingStartedWindow?.close() })
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = L("快速入门", "Getting Started")
            window.styleMask = [.titled, .closable, .resizable]
            window.identifier = NSUserInterfaceItemIdentifier("LabHubGettingStarted")
            window.setAccessibilityIdentifier("LabHubGettingStarted")
            window.tabbingMode = .disallowed
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 540, height: 440)
            window.setContentSize(NSSize(width: 620, height: 530))
            window.center()
            gettingStartedWindow = window
        }
        gettingStartedWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        UserDefaults.standard.set(true, forKey: "hasSeenGettingStarted")
    }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func showSettings() {
        popover.performClose(nil)
        if settings == nil { makeSettingsWindow() }
        if settings?.isVisible != true {
            urlField.stringValue = hubURL?.absoluteString ?? UserDefaults.standard.string(forKey: "hubURL") ?? "http://127.0.0.1:7331"
            tokenField.stringValue = token
            userEditedToken = false
            settingsMessage.stringValue = errorMessage ?? L("查看令牌存入 macOS 钥匙串。", "The viewer token is stored in your macOS Keychain.")
            settings?.center()
        }
        settings?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeSettingsWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 510),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        settings = window
        buildSettingsContent(in: window)
    }

    private func buildSettingsContent(in window: NSWindow) {
        window.title = L("设置", "Settings")
        window.contentView = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 24)
        ])
        func label(_ text: String, size: CGFloat = 13, bold: Bool = false) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
            return field
        }
        let picker = NSSegmentedControl(labels: AppearanceMode.allCases.map(\.title), trackingMode: .selectOne,
                                        target: self, action: #selector(changeAppearance(_:)))
        picker.selectedSegment = AppearanceMode.allCases.firstIndex(of: .saved) ?? 0
        picker.setAccessibilityLabel(L("外观", "Appearance"))
        picker.setAccessibilityIdentifier("settings.appearance")
        let appearanceRow = NSStackView(views: [label(L("外观", "Appearance"), size: 15, bold: true), picker])
        appearanceRow.spacing = 18
        stack.addArrangedSubview(appearanceRow)
        let language = NSSegmentedControl(labels: AppLanguage.allCases.map(\.title), trackingMode: .selectOne,
                                          target: self, action: #selector(changeLanguage(_:)))
        language.selectedSegment = AppLanguage.allCases.firstIndex(of: .current) ?? 0
        language.setAccessibilityLabel(L("语言", "Language"))
        language.setAccessibilityIdentifier("settings.language")
        let languageRow = NSStackView(views: [label(L("语言", "Language"), size: 15, bold: true), language])
        languageRow.spacing = 18
        stack.addArrangedSubview(languageRow)
        let separator = NSBox()
        separator.boxType = .separator
        stack.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(label(L("汇总端连接", "Hub Connection"), size: 15, bold: true))
        stack.addArrangedSubview(label(L("输入汇总端地址和查看令牌，即可查看设备状态。", "Enter the Hub address and viewer token to monitor your devices.")))
        stack.addArrangedSubview(label(L("汇总端地址", "Hub address"), bold: true))
        urlField = NSTextField(string: "")
        urlField.placeholderString = "http://100.80.10.20:7331"
        urlField.setAccessibilityLabel(L("汇总端地址", "Hub address"))
        urlField.delegate = self
        stack.addArrangedSubview(urlField)
        urlField.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(label(L("查看令牌（viewer_token）", "Viewer token (viewer_token)"), bold: true))
        tokenField = NSSecureTextField(string: "")
        tokenField.placeholderString = L("从 hub.json 获取；演示模式可留空", "From hub.json. Optional in demo mode.")
        tokenField.setAccessibilityLabel(L("查看令牌", "Viewer token"))
        tokenField.delegate = self
        stack.addArrangedSubview(tokenField)
        tokenField.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let note = label(L("可填写本机或 Tailscale 私网地址。公网连接需使用 HTTPS。", "Use a local or Tailscale address. Public connections require HTTPS."))
        note.textColor = .secondaryLabelColor
        stack.addArrangedSubview(note)
        note.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        settingsMessage = label("")
        settingsMessage.textColor = .secondaryLabelColor
        stack.addArrangedSubview(settingsMessage)
        settingsMessage.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        saveButton = NSButton(title: L("保存并连接", "Save and Connect"), target: self, action: #selector(saveSettings))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        let guideButton = NSButton(title: L("快速入门", "Getting Started"), target: self, action: #selector(showGettingStarted))
        guideButton.bezelStyle = .rounded
        guideButton.setAccessibilityIdentifier("settings.gettingStarted")
        stack.addArrangedSubview(NSStackView(views: [saveButton, guideButton]))
    }

    @objc private func changeLanguage(_ sender: NSSegmentedControl) {
        guard let window = settings, AppLanguage.allCases.indices.contains(sender.selectedSegment) else { return }
        let language = AppLanguage.allCases[sender.selectedSegment]
        guard language != .current else { return }
        let draftURL = urlField.stringValue
        let draftToken = tokenField.stringValue
        UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.preferenceKey)
        buildSettingsContent(in: window)
        urlField.stringValue = draftURL
        tokenField.stringValue = draftToken
        let checking = settingsCheck != nil
        setChecking(checking)
        settingsMessage.stringValue = checking
            ? L("正在验证汇总端地址与查看令牌…", "Checking the Hub address and viewer token…")
            : L("查看令牌存入 macOS 钥匙串。", "The viewer token is stored in your macOS Keychain.")
        installMainMenu()
        gettingStartedWindow?.title = L("快速入门", "Getting Started")
        dashboard = DashboardController(layout: overviewLayout)
        configureDashboard()
        updateStatus()
    }

    @objc private func changeAppearance(_ sender: NSSegmentedControl) {
        let modes = AppearanceMode.allCases
        guard modes.indices.contains(sender.selectedSegment) else { return }
        let selected = modes[sender.selectedSegment]
        UserDefaults.standard.set(selected.rawValue, forKey: AppearanceMode.preferenceKey)
        NSApp.appearance = selected.appearance
    }

    func controlTextDidChange(_ notice: Notification) {
        if notice.object as? NSTextField === tokenField { userEditedToken = true }
        if notice.object as? NSTextField === urlField && !userEditedToken {
            tokenField.stringValue = (try? HubAddress.parse(urlField.stringValue)) == hubURL ? token : ""
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settings else { return }
        settingsRevision += 1
        settingsCheck?.cancel()
        settingsCheck = nil
        tokenField.stringValue = ""
        setChecking(false)
    }

    private func setChecking(_ checking: Bool) {
        urlField.isEnabled = !checking
        tokenField.isEnabled = !checking
        saveButton.isEnabled = !checking
        saveButton.title = checking ? L("正在连接…", "Connecting…") : L("保存并连接", "Save and Connect")
    }

    @objc private func saveSettings() {
        guard settingsCheck == nil else { return }
        do {
            let url = try HubAddress.parse(urlField.stringValue)
            // Prefilled credentials are valid only for the previously selected Hub.
            let enteredToken = tokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let oldPrefill = !userEditedToken && url != hubURL && enteredToken == token
            let newToken = oldPrefill ? "" : enteredToken
            guard !newToken.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                settingsMessage.stringValue = L("查看令牌不能包含控制字符。", "The viewer token contains a control character."); return
            }
            let revision = settingsRevision
            setChecking(true)
            settingsMessage.stringValue = L("正在验证汇总端地址与查看令牌…", "Checking the Hub address and viewer token…")
            settingsCheck = HubClient.fetch(from: url, token: newToken, session: session, includeHistory: consoleWindow?.isVisible == true) { [weak self] result in
                guard let self = self, self.settingsRevision == revision else { return }
                self.settingsCheck = nil
                self.setChecking(false)
                do {
                    let verified = try result.get()
                    try TokenStore.save(newToken, for: url)
                    self.generation += 1
                    self.task?.cancel()
                    self.task = nil
                    self.renameTask?.cancel()
                    self.renameTask = nil
                    self.hubURL = url
                    self.token = newToken
                    self.tailSelection.connect(to: url, token: newToken, session: self.session)
                    self.receive(verified, from: url)
                    UserDefaults.standard.set(url.absoluteString, forKey: "hubURL")
                    self.updateStatus()
                    if self.popover.isShown { self.updatePopover() }
                    self.startPolling()
                    self.settings?.close()
                } catch { self.settingsMessage.stringValue = error.localizedDescription }
            }
        } catch { settingsMessage.stringValue = error.localizedDescription }
    }

    private func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }
    private func bytes(_ value: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB, .usePB]
        formatter.includesActualByteCount = false
        return formatter.string(fromByteCount: Int64(min(value, UInt64(Int64.max))))
    }
    private func truncate(_ value: String, limit: Int) -> String {
        let text = value.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
    private func readableDate(_ value: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = parser.date(from: value)
        if date == nil { parser.formatOptions = [.withInternetDateTime]; date = parser.date(from: value) }
        guard let date = date else { return truncate(value, limit: 40) }
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.current.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter.string(from: date)
    }
}

#if LABHUB_NATIVE_APP
@main
enum LabHubApplication {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
#endif
