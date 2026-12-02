import Darwin
import Network
import SwiftUI

struct LANNeighbor: Identifiable {
    let id: String
    let interface: String
    let mac: String?
    let addresses: [String]
}

struct LANSubnet {
    let interface, address: String
    let mask: Data

    func contains(_ ip: String) -> Bool {
        guard let local = IPv4Address(address)?.rawValue ?? IPv6Address(address)?.rawValue,
              let other = IPv4Address(ip)?.rawValue ?? IPv6Address(ip)?.rawValue,
              local.count == mask.count, other.count == mask.count, mask.contains(where: { $0 != 0 }) else { return false }
        return mask.indices.allSatisfy { (local[$0] & mask[$0]) == (other[$0] & mask[$0]) }
    }
}

struct LANEntry: Identifiable {
    enum Source { case neighbor, local, collector }
    let id, interface: String
    let addresses: [String]
    let mac: String?
    let source: Source
    let device: Device?
    var isLocal: Bool { source == .local }
}

enum LANDiscovery {
    struct Result {
        let neighbors: [LANNeighbor]
        let subnets: [LANSubnet]
        let unavailable: [String]
    }

    // Numeric, cache-only reads. Neither command queries a peer or performs a DNS lookup.
    static func read() -> Result {
        let arp = table("/usr/sbin/arp")
        let ndp = table("/usr/sbin/ndp")
        let subnets = activeSubnets()
        let unavailable = [(arp, "ARP"), (ndp, "NDP")].compactMap { $0.0 == nil ? $0.1 : nil }
        return Result(neighbors: neighbors(arp: arp ?? "", ndp: ndp ?? "", interfaces: Set(subnets.map(\.interface))),
                      subnets: subnets, unavailable: unavailable)
    }

    private static func table(_ path: String) -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-an"]
        process.environment = ["LC_ALL": "C"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    private static func activeSubnets() -> [LANSubnet] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(first) }
        var result = [LANSubnet]()
        for node in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = node.pointee
            guard let addr = item.ifa_addr, let bits = item.ifa_netmask, [AF_INET, AF_INET6].contains(Int32(addr.pointee.sa_family)),
                  item.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  item.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
            let name = String(cString: item.ifa_name)
            guard ["en", "bridge", "vlan", "bond"].contains(where: { name.hasPrefix($0) }) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0,
                  let local = address(String(cString: host)) else { continue }
            let mask: Data
            if Int32(addr.pointee.sa_family) == AF_INET {
                var value = UnsafeRawPointer(bits).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                mask = withUnsafeBytes(of: &value) { Data($0) }
            } else {
                var value = UnsafeRawPointer(bits).assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
                mask = withUnsafeBytes(of: &value) { Data($0) }
            }
            result.append(LANSubnet(interface: name, address: local, mask: mask))
        }
        return result
    }

    static func address(_ raw: String) -> String? {
        let ip = String(raw.prefix { $0 != "%" })
        if let addr = IPv4Address(ip), !addr.isMulticast, !addr.isLoopback, addr != .any, addr != .broadcast {
            return addr.debugDescription
        }
        if let addr = IPv6Address(ip), !addr.isMulticast, !addr.isLoopback, addr != .any {
            return addr.debugDescription
        }
        return nil
    }

    static func neighbors(arp: String, ndp: String, interfaces: Set<String>) -> [LANNeighbor] {
        struct Endpoint: Hashable { let interface, key: String; let mac: String? }
        var groups = [Endpoint: Set<String>]()
        func add(_ addressText: Substring, _ macText: Substring, _ interface: Substring) {
            guard interfaces.contains(String(interface)), let ip = address(String(addressText)) else { return }
            let fields = macText.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 6, fields.allSatisfy({ (1...2).contains($0.count) }) else { return }
            let bytes = fields.compactMap { UInt8($0, radix: 16) }
            guard bytes.count == 6, bytes[0] & 1 == 0, bytes.contains(where: { $0 != 0 }) else { return }
            // macOS can redact every hardware address with the same placeholder.
            // In that case an IP is an individual record, never a grouping MAC.
            let mac = bytes == [2, 0, 0, 0, 0, 0] ? nil : bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
            groups[Endpoint(interface: String(interface), key: mac ?? ip, mac: mac), default: []].insert(ip)
        }
        for line in arp.split(whereSeparator: \.isNewline) {
            let f = line.split(whereSeparator: \.isWhitespace)
            guard f.count >= 6, f[1].first == "(", f[1].last == ")", f[2] == "at", f[4] == "on" else { continue }
            add(f[1].dropFirst().dropLast(), f[3], f[5])
        }
        for line in ndp.split(whereSeparator: \.isNewline) {
            let f = line.split(whereSeparator: \.isWhitespace)
            if f.count >= 3 { add(f[0], f[1], f[2]) }
        }
        return groups.map { key, addresses in
            let sorted = addresses.sorted { lhs, rhs in
                let ipv4 = !lhs.contains(":")
                if ipv4 != !rhs.contains(":") { return ipv4 }
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
            return LANNeighbor(id: key.interface + "/" + key.key, interface: key.interface, mac: key.mac, addresses: sorted)
        }.sorted { lhs, rhs in
            let order = lhs.addresses[0].localizedStandardCompare(rhs.addresses[0])
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    // A private IP can occur on multiple LANs, and a cached address may be reused.
    // Offer a detail link only for an unambiguous address reported by a current collector.
    static func matches(_ neighbors: [LANNeighbor], fleet: Fleet?) -> [String: Device] {
        guard let fleet, !fleet.demo else { return [:] }
        let occurrences = Dictionary(grouping: neighbors.flatMap(\.addresses), by: { $0 })
        var candidates = [String: [Device]]()
        for device in fleet.devices where device.status == "online" {
            for ip in Set((device.snapshot?.ips ?? []).compactMap(address)) {
                guard occurrences[ip]?.count == 1,
                      IPv6Address(ip)?.isLinkLocal != true, IPv4Address(ip)?.isLinkLocal != true else { continue }
                candidates[ip, default: []].append(device)
            }
        }
        var result = [String: Device]()
        for peer in neighbors {
            let devices = peer.addresses.flatMap { candidates[$0] ?? [] }
            if let match = devices.first, devices.allSatisfy({ $0.id == match.id }) { result[peer.id] = match }
        }
        return result
    }

    static func inventory(_ result: Result, fleet: Fleet?) -> [LANEntry] {
        func local(_ ips: [String], interface: String) -> Bool {
            result.subnets.contains { $0.interface == interface && ips.contains($0.address) }
        }
        // Privacy settings may leave only this Mac's link-local NDP entries visible.
        // Include its assigned addresses to identify a local collector on the same interface.
        let localGroups = Dictionary(grouping: result.neighbors.filter { local($0.addresses, interface: $0.interface) }, by: \.interface)
        var peers = result.neighbors.filter { !local($0.addresses, interface: $0.interface) }
        for (interface, entries) in localGroups.sorted(by: { $0.key < $1.key }) {
            let assigned = result.subnets.filter { $0.interface == interface }.map(\.address)
            let addresses = Set(entries.flatMap(\.addresses) + assigned).sorted {
                if $0.contains(":") != $1.contains(":") { return !$0.contains(":") }
                return $0.localizedStandardCompare($1) == .orderedAscending
            }
            peers.append(LANNeighbor(id: "local/" + interface, interface: interface,
                                     mac: entries.compactMap(\.mac).first, addresses: addresses))
        }
        let matches = matches(peers, fleet: fleet)
        let cached = peers.map { peer in
            LANEntry(id: peer.id, interface: peer.interface, addresses: peer.addresses, mac: peer.mac,
                     source: local(peer.addresses, interface: peer.interface) ? .local : .neighbor, device: matches[peer.id])
        }
        guard let fleet, !fleet.demo else { return cached }
        var reported = [LANEntry]()
        for device in fleet.devices where device.status == "online" {
            let ips = Set((device.snapshot?.ips ?? []).compactMap(address)).sorted()
            var groups = [String: [String]]()
            for ip in ips where IPv6Address(ip)?.isLinkLocal != true && IPv4Address(ip)?.isLinkLocal != true {
                for interface in Set(result.subnets.filter { $0.contains(ip) }.map(\.interface)) {
                    groups[interface, default: []].append(ip)
                }
            }
            for (interface, ips) in groups.sorted(by: { $0.key < $1.key }) {
                if cached.contains(where: { $0.interface == interface && $0.device?.id == device.id }) { continue }
                reported.append(LANEntry(id: "reported/\(interface)/\(device.id)", interface: interface, addresses: ips,
                                         mac: nil, source: .collector, device: device))
            }
        }
        return (cached.filter { $0.device != nil } + reported).sorted {
            let order = ($0.device?.name ?? "").localizedStandardCompare($1.device?.name ?? "")
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        } + cached.filter { $0.device == nil }
    }
}

struct LANDevicesView: View {
    let fleet: Fleet?
    let search: String
    let open: (String) -> Void
    @ViewState private var snapshot: LANDiscovery.Result?
    @ViewState private var refreshing = false
    @ViewState private var updated: Date?
    @ViewState private var request = 0
    @ViewState private var selectedInterface = ""

    var body: some View {
        let neighbors = snapshot.map { LANDiscovery.inventory($0, fleet: fleet) } ?? []
        let interfaces = Set(neighbors.map(\.interface)).sorted()
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = neighbors.filter { peer in
            let fields = [peer.interface, peer.mac ?? "", peer.device?.name ?? ""] + peer.addresses
            return (selectedInterface.isEmpty || selectedInterface == peer.interface) &&
                (query.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(query) })
        }
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("局域网设备", "LAN Devices")).font(.system(size: 29, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text(L("显示本机缓存的网络邻居及采集器上报的同网段地址。邻居记录可能在设备离开后保留。",
                           "Neighbors cached by this Mac and collector addresses on the same subnet. Cached entries can outlast a connection."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { request += 1 } label: { Label(L("刷新", "Refresh"), systemImage: "arrow.clockwise") }
                    .disabled(refreshing).accessibilityIdentifier("lan.refresh")
            }
            if let unavailable = snapshot?.unavailable, !unavailable.isEmpty {
                Text(L("无法读取邻居缓存：", "Unable to read neighbor cache: ") + unavailable.joined(separator: ", "))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if snapshot == nil {
                ProgressView(L("正在读取网络邻居…", "Reading network neighbors…"))
            } else if !neighbors.isEmpty {
                HStack(spacing: 12) {
                    Picker(L("网络接口", "Interface"), selection: $selectedInterface) {
                        Text(L("所有接口", "All interfaces")).tag("")
                        ForEach(interfaces, id: \.self) { Text($0).tag($0) }
                    }.fixedSize().accessibilityIdentifier("lan.interface")
                    Text(L("\(shown.count) 条记录", "\(shown.count) entries"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let updated {
                        Text(updated, style: .time).foregroundStyle(.secondary)
                            .help(L("上次读取时间", "Last refreshed"))
                    }
                }.font(.callout)
                if shown.isEmpty {
                    Text(L("没有匹配的设备", "No matching devices")).foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { peer in
                        HStack(spacing: 12) {
                            Image(systemName: "network").foregroundStyle(.secondary).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(peer.addresses.joined(separator: "  ·  ") + (peer.isLocal ? L("（本机）", " (This Mac)") : ""))
                                    .font(.headline).textSelection(.enabled)
                                Text([sourceLabel(peer.source), peer.mac, peer.interface].compactMap { $0 }.joined(separator: "  ·  "))
                                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            if let device = peer.device {
                                Button { open(device.id) } label: { Label(device.name, systemImage: "arrow.up.right") }
                                    .help(L("查看报告此 IP 地址的设备", "Open the monitored device reporting this IP address"))
                            }
                        }.padding(.vertical, 9)
                        Divider()
                    }
                }
            } else if snapshot?.unavailable.count != 2 {
                Text(L("当前没有缓存的局域网设备", "No LAN devices in the neighbor cache")).foregroundStyle(.secondary)
            }
        }
        .onChange(of: interfaces) { available in
            if !selectedInterface.isEmpty && !available.contains(selectedInterface) { selectedInterface = "" }
        }
        .task(id: request) {
            refreshing = true
            let result = await Task.detached(priority: .utility) { LANDiscovery.read() }.value
            guard !Task.isCancelled else { return }
            snapshot = result
            updated = Date()
            refreshing = false
        }
    }

    private func sourceLabel(_ source: LANEntry.Source) -> String {
        switch source {
        case .local: return L("本机接口", "Local interface")
        case .neighbor: return L("邻居缓存", "Neighbor cache")
        case .collector: return L("采集器上报 · 同网段", "Collector-reported · Same subnet")
        }
    }
}
