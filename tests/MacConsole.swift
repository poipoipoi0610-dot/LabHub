import AppKit

private func requestData(_ request: URLRequest) -> Data {
    var data = request.httpBody ?? Data()
    if data.isEmpty, let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 512)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
    return data
}

private final class FleetReply: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              request.value(forHTTPHeaderField: "Authorization") == "Bearer test-viewer" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if request.httpMethod == "PUT" {
            precondition(url.path == "/api/devices/ts:peer/name")
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = try! JSONDecoder().decode([String: String].self, from: requestData(request))
            let expected = url.host == "restore.invalid" ? ["name": "", "previous_name": "渲染机 🖥️"] : ["name": "渲染机 🖥️", "previous_name": ""]
            precondition(body == expected)
            let status = url.host == "conflict.invalid" ? 409 : 200
            let alias = expected["name"]!
            let data = try! JSONSerialization.data(withJSONObject: ["id": "ts:peer", "name": alias.isEmpty ? "laptop" : alias, "source_name": "laptop", "custom_name": alias])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        precondition(url.path == "/api/devices" && request.httpMethod == "GET")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.query
        let status: Int
        let device: String
        switch url.host {
        case "compact.invalid" where query == "history=0":
            status = 200
            device = #"{"id":"pending","name":"待上报","status":"pending"}"#
        case "full.invalid" where query == nil:
            status = 200
            device = #"""
            {"id":"mac","name":"工作台","custom_name":"工作台","source_name":"Mac mini","status":"online","history":[
              {"timestamp":"2026-12-01T12:30:00Z","cpu_percent":14,"memory_percent":35,"disk_percent":42}
            ],"snapshot":{"os":"macOS","cpu_percent":14,"uptime_seconds":183845,"memory":{"total":24000,"used":8400,"percent":35},
            "disks":[{"path":"/","volume_name":"Macintosh HD","total":1000,"free":580,"percent":42}],
            "gpus":[{"name":"Apple GPU","memory_kind":"unified"}],
            "network":{"sent_bytes":19,"recv_bytes":41},"temperatures":[{"sensor":"CPU","celsius":45}]}}
            """#
        default:
            status = 401
            device = ""
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let capability = url.host == "full.invalid" ? ",\"can_rename\":true" : ""
        client?.urlProtocol(self, didLoad: Data("{\"devices\":[\(device)],\"demo\":false\(capability)}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class TailReply: URLProtocol {
    private static var selected: Set<String> = ["mac"]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-viewer")
        let local = url.host == "local.invalid"
        var status = url.host == "old.invalid" ? 404 : 200
        if request.httpMethod == "PUT" {
            precondition(local && url.path == "/api/tailscale/selection")
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = try! JSONDecoder().decode([String: [String]].self, from: requestData(request))
            if Self.selected == ["mac"] {
                precondition(Set(body["previous_ids"]!) == ["mac"] && Set(body["ids"]!) == ["mac", "gpu"])
                Self.selected.insert("other") // Simulate a save by another client.
                status = 409
            } else {
                precondition(Set(body["previous_ids"]!) == ["mac", "other"] && Set(body["ids"]!) == ["mac", "gpu", "other"])
                Self.selected = Set(body["ids"]!)
            }
        } else {
            precondition(request.httpMethod == "GET" && url.path == "/api/tailscale/devices")
        }
        let devices: [[String: Any]] = ["mac", "gpu", "other"].map { id in
            ["id": id, "name": id, "os": "linux", "ips": ["100.64.0.1"], "self": id == "mac",
             "online": id != "other", "visible": id != "other" || !Self.selected.contains("other"), "selected": Self.selected.contains(id)]
        }
        let data = try! JSONSerialization.data(withJSONObject: ["devices": devices, "can_manage": local, "discovery_error": ""])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
enum MacConsoleSmoke {
    static func checkAlertReceipts() throws {
        let suite = "app.labhub.tests.alerts." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let hub = URL(string: "http://localhost:7331")!, other = URL(string: "http://other.local:7331")!
        func reply(_ alerts: [[String: String]], device: String = "workstation", status: String = "online",
                   demo: Bool = false, gpus: [[String: Any]] = [], disks: [[String: Any]] = []) throws -> Fleet {
            let snapshot: [String: Any] = ["os": "linux", "cpu_percent": 0, "gpus": gpus, "disks": disks,
                                          "memory": ["used": 10, "total": 100, "percent": 10]]
            let row: [String: Any] = ["id": device, "name": "工作站", "status": status, "snapshot": snapshot, "alerts": alerts]
            return try JSONDecoder().decode(Fleet.self, from: JSONSerialization.data(withJSONObject: ["devices": [row], "demo": demo]))
        }
        let disk = ["code": "disk", "level": "warning", "message": "/data2 剩余 30.00 GB（已用 91%）"]
        let mem = ["code": "memory", "level": "warning", "message": "内存使用率 92%"]
        let offline = ["code": "offline", "level": "warning", "message": "设备离线"]
        let first = try reply([disk, mem])
        let diskAlert = first.devices[0].alerts[0], memoryAlert = first.devices[0].alerts[1]
        var inbox = AlertInbox(defaults: prefs)
        inbox.receive(first, from: hub)
        precondition(inbox.unread == [diskAlert.id, memoryAlert.id])
        precondition(inbox.acknowledge(diskAlert) && !inbox.acknowledge(diskAlert) && inbox.unread == [memoryAlert.id])
        precondition(inbox.acknowledge(memoryAlert) && inbox.unread.isEmpty)

        let next = try reply([["code":"memory", "level":"warning", "message":"内存使用率 98%"],
                              ["resource":"/data2", "code":"disk", "level":"warning", "message":"/data2 剩余 29.80 GB（已用 92%）"]])
        inbox = AlertInbox(defaults: prefs)
        inbox.receive(next, from: hub)
        precondition(inbox.unread.isEmpty)
        let disconnected = try reply([offline], status: "offline")
        inbox.receive(disconnected, from: hub)
        precondition(inbox.unread == [disconnected.devices[0].alerts[0].id])
        inbox.receive(next, from: hub)
        precondition(inbox.unread.isEmpty)

        let critical = try reply([["code":"disk", "resource":"/data2", "level":"critical", "message":"磁盘已用 98%"]])
        let severe = critical.devices[0].alerts[0]
        inbox.receive(critical, from: hub)
        precondition(inbox.unread == [severe.id] && !inbox.acknowledge(diskAlert))
        precondition(inbox.acknowledge(severe) && inbox.unread.isEmpty)
        inbox.receive(try reply([disk]), from: hub)
        precondition(inbox.unread.isEmpty)
        for different in [try reply([disk], demo: true), try reply([disk], device: "other-machine", demo: true)] {
            inbox.receive(different, from: hub)
            precondition(inbox.unread.count == 1)
        }
        inbox.receive(first, from: other)
        precondition(inbox.unread.count == 2)
        inbox.receive(try reply([disk]), from: hub)
        precondition(inbox.unread.isEmpty)
        inbox.receive(try reply([]), from: hub)
        precondition(!inbox.acknowledge(diskAlert))
        inbox.receive(first, from: hub)
        precondition(inbox.unread.count == 2)

        let gpuAlert = ["code":"vram", "level":"warning", "message":"RTX 显存使用率超过 95%"]
        func gpu(_ used: Int) -> [String: Any] {
            ["name":"RTX", "memory_used":used, "memory_total":100, "memory_used_known":true]
        }
        let both = try reply([gpuAlert, gpuAlert], gpus: [gpu(96), gpu(97)])
        let second = try reply([gpuAlert], gpus: [gpu(2), gpu(99)])
        inbox.receive(both, from: hub)
        precondition(inbox.acknowledge(both.devices[0].alerts[0]))
        inbox.receive(second, from: hub)
        precondition(inbox.unread == [both.devices[0].alerts[1].id])
        let sameLabel = "Scratch 剩余 9.00 GB（已用 93%）"
        let volumes: [[String: Any]] = ["/a", "/b"].map {
            ["volume_name":"Scratch", "path":$0, "percent":93, "total":100, "free":7]
        }
        let alerts = Array(repeating: ["message":sameLabel, "level":"warning"], count: 2)
        let duplicates = try reply(alerts, disks: volumes)
        precondition(duplicates.devices[0].alerts.map(\.id.resource) == ["/a", "/b"])
    }

    static func checkLANInventory() throws {
        let cache = LANDiscovery.neighbors(
            arp: "? (192.168.1.10) at a:bb:cc:dd:ee:10 on en0\n? (100.64.0.1) at a:bb:cc:dd:ee:99 on utun3",
            ndp: "fe80::10%en0 a:bb:cc:dd:ee:10 en0 permanent R", interfaces: ["en0"])
        precondition(cache.count == 1 && cache[0].addresses == ["192.168.1.10", "fe80::10"])
        let lan = LANDiscovery.Result(neighbors: cache, subnets: [
            LANSubnet(interface: "en0", address: "192.168.1.10", mask: Data([255, 255, 255, 0]))
        ], unavailable: [])
        let devices = try ["192.168.1.10", "192.168.1.77", "192.168.11.77"].map { ip in
            let data = try JSONSerialization.data(withJSONObject: ["id": ip, "name": ip, "status": "online", "snapshot": [
                "os": "linux", "cpu_percent": 0, "memory": ["total": 1, "used": 0, "percent": 0], "ips": [ip]
            ]])
            return try JSONDecoder().decode(Device.self, from: data)
        }
        let rows = LANDiscovery.inventory(lan, fleet: Fleet(devices: devices, demo: false, canRename: nil))
        precondition(rows.count == 2 && rows.first(where: \.isLocal)?.device?.id == "192.168.1.10")
        precondition(rows.first { $0.mac == nil }?.device?.id == "192.168.1.77")
        let demo = LANDiscovery.inventory(lan, fleet: Fleet(devices: devices, demo: true, canRename: nil))
        precondition(demo.count == 1 && demo[0].device == nil)
    }

    static func checkOverviewOrder() throws {
        let domain = "app.labhub.test.order." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let url = URL(string: "https://first.invalid")!
        func device(_ id: String, _ name: String, _ status: String = "online") throws -> Device {
            let data = try JSONEncoder().encode(["id": id, "name": name, "status": status])
            return try JSONDecoder().decode(Device.self, from: data)
        }
        let a = try device("a", "A"), b = try device("b", "B"), c = try device("c", "C", "offline")
        let fleet = Fleet(devices: [c, b, a], demo: false, canRename: nil)
        var layout = OverviewLayout(defaults: defaults)
        func ids(_ fleet: Fleet) -> [String] { layout.ordered(fleet.devices).map(\.id) }
        layout.receive(fleet, from: url)
        precondition(ids(fleet) == ["a", "b", "c"])
        precondition(layout.move("c", to: .first, in: layout.scope) && ids(fleet) == ["c", "a", "b"])
        precondition(layout.move("c", to: .position(of: "b"), in: layout.scope) && ids(fleet) == ["a", "b", "c"])
        precondition(layout.move("c", to: .position(of: "a"), in: layout.scope) && ids(fleet) == ["c", "a", "b"])
        precondition(layout.ordered([b, c]).map(\.id) == ["c", "b"])

        let d = try device("d", "0"), renamed = try device("c", "A", "online")
        let subset = Fleet(devices: [b, d, renamed], demo: false, canRename: nil)
        layout.receive(subset, from: url)
        precondition(ids(subset) == ["c", "b", "d"] && !layout.move("a", to: .first, in: layout.scope))
        let returned = Fleet(devices: [d, b, a, renamed], demo: false, canRename: nil)
        layout = OverviewLayout(defaults: defaults)
        layout.receive(returned, from: url)
        precondition(ids(returned) == ["c", "a", "b", "d"])
        let oldScope = layout.scope
        layout.receive(fleet, from: URL(string: "https://second.invalid")!)
        precondition(ids(fleet) == ["a", "b", "c"] && !layout.move("c", to: .first, in: oldScope))
        layout.receive(Fleet(devices: fleet.devices, demo: true, canRename: nil), from: url)
        precondition(layout.preferredIDs.isEmpty)
        layout.receive(returned, from: url)
        precondition(ids(returned) == ["c", "a", "b", "d"])
        layout.restoreDefault(in: layout.scope)
        precondition(ids(returned) == returned.devices.sorted(by: Device.overviewOrder).map(\.id))
        layout = OverviewLayout(defaults: defaults)
        layout.receive(returned, from: url)
        precondition(layout.preferredIDs.isEmpty)
    }

    static func checkResourceSummaries() throws {
        func sample(disks: [[String: Any]] = [], gpus: [[String: Any]] = []) throws -> Snapshot {
            let fields: [String: Any] = ["os": "linux", "cpu_percent": 0,
                "memory": ["total": 1024, "used": 0, "percent": 0], "disks": disks, "gpus": gpus]
            return try JSONDecoder().decode(Snapshot.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        func volume(_ path: String, _ total: Int, fs: String? = nil, device: String? = nil) -> [String: Any] {
            var fields: [String: Any] = ["path": path, "total": total, "free": total / 2, "percent": 50]
            fields["filesystem"] = fs
            fields["device"] = device
            return fields
        }
        func expectVolume(_ disks: [[String: Any]], _ expected: String?) throws {
            let snapshot = try sample(disks: disks)
            precondition(snapshot.overviewDisk?.path == expected && snapshot.disks.count == disks.count)
        }
        let efi = volume("/boot/efi", 1), factory = volume("/mnt/factory", 8)
        let root = volume("/", 500), nas = volume("/home", 16000, fs: "btrfs")
        try expectVolume([efi, root], "/")
        try expectVolume([volume("/", 50, fs: "overlay"), factory, volume("/volume2", 2000), nas], "/home")
        try expectVolume([volume("/", 500), volume("/System/Volumes/Data", 500, fs: "apfs"),
                          volume("/Volumes/NAS", 16000, fs: "smbfs")], "/System/Volumes/Data")
        try expectVolume([volume("C:\\", 500, fs: "NTFS"), volume("Z:\\", 2000, device: #"\\server\share"#)], "C:\\")
        try expectVolume([efi, factory, volume("/net/export", 16000, device: "nas:/export"), volume("/", 0)], nil)
        try expectVolume([["path": "/data", "total": 2000, "free": 0, "percent": 100], root], "/data")
        let gpus = try sample(gpus: [
            ["name": "Unknown", "memory_total": 16],
            ["name": "Shared", "memory_kind": "unified", "memory_used_known": true, "memory_used": 8, "memory_total": 16],
            ["name": "A", "memory_used_known": true, "memory_used": 0, "memory_total": 16],
            ["name": "B", "memory_used_known": true, "memory_used": 12, "memory_total": 16, "utilization_percent": 9],
            ["name": "No capacity", "memory_used_known": true, "memory_used": 2],
            ["name": "Missing usage", "memory_used_known": true, "memory_total": 16],
            ["name": "Small allocation", "memory_used_known": true, "memory_used": 1, "memory_total": 1000]
        ])
        precondition(gpus.gpus.map(\.memoryPercent) == [nil, nil, 0, 75, nil, nil, 0.1] && gpus.overviewGPUIndex == 3)
        precondition(gpus.gpus.last?.memoryPercentText == "<1%")
    }

    @MainActor
    static func checkFleetNavigation() throws {
        _ = NSApplication.shared
        let controller = DashboardController()
        let data = Data(#"{"devices":[{"id":"a","name":"工作站","status":"offline"},{"id":"b","name":"工作站","status":"online"}],"demo":false}"#.utf8)
        let fleet = try JSONDecoder().decode(Fleet.self, from: data)
        func render(_ fleet: Fleet) {
            controller.render(fleet: fleet, stale: false, error: nil, receivedAt: Date(), configured: true, refreshing: false, unreadAlerts: [])
        }
        func chooser(in view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton { return button }
            return view.subviews.lazy.compactMap { chooser(in: $0) }.first
        }
        render(fleet)
        let menu = chooser(in: controller.view)!
        let twoRowHeight = controller.preferredContentSize.height
        precondition(menu.numberOfItems == 3 && menu.indexOfSelectedItem == 0 && menu.title == "多设备总览")
        precondition(fleet.devices.sorted(by: Device.overviewOrder).map(\.id) == ["b","a"])
        menu.selectItem(at: 2)
        _ = menu.sendAction(menu.action, to: menu.target)
        var changed = fleet
        changed.devices.reverse()
        changed.devices[0].name = "新名称"
        render(changed)
        precondition(menu.indexOfSelectedItem == 1 && menu.selectedItem?.representedObject as? String == "b")
        precondition(controller.preferredContentSize.height > twoRowHeight)
        changed.devices.removeFirst()
        render(changed)
        precondition(menu.indexOfSelectedItem == 0)
        let oneRowHeight = controller.preferredContentSize.height
        precondition(oneRowHeight < twoRowHeight)
        changed.devices.removeAll()
        render(changed)
        precondition(menu.numberOfItems == 1 && !menu.isEnabled)
        precondition(controller.preferredContentSize.height < oneRowHeight)
    }

    @MainActor
    static func checkTailSelection() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TailReply.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let store = TailSelectionStore()
        func waitUntilIdle() async throws {
            for _ in 0..<200 {
                if store.activity == nil { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            fatalError("Timed out waiting for inventory")
        }
        func load(_ host: String) async throws {
            store.connect(to: URL(string: "https://" + host)!, token: "test-viewer", session: session)
            precondition(store.inventory == nil && store.edits.isEmpty)
            store.refresh()
            try await waitUntilIdle()
        }
        try await load("local.invalid")
        precondition(store.canEdit && store.edits.isEmpty)
        store.select("gpu", checked: true)
        var saves = 0
        store.save { saves += 1 }
        try await waitUntilIdle()
        precondition(saves == 0 && store.edits == ["gpu": true] && store.notice?.contains("其他窗口") == true)
        precondition(store.inventory?.devices.filter(\.selected).map(\.id) == ["mac", "other"])
        store.save { saves += 1 }
        try await waitUntilIdle()
        precondition(saves == 1 && store.edits.isEmpty && store.inventory?.devices.filter(\.selected).count == 3)
        try await load("remote.invalid")
        precondition(!store.canEdit && store.inventory?.devices.count == 3)
        store.select("mac", checked: false)
        store.save { fatalError("A remote viewer cannot save") }
        precondition(store.edits.isEmpty && store.activity == nil)
        try await load("old.invalid")
        precondition(store.inventory == nil && !store.canEdit && store.error?.contains("升级") == true)
    }

    static func main() async throws {
        let prefs = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let previous = prefs.volatileDomain(forName: domain)
        func useLanguage(_ language: AppLanguage) {
            var values = previous
            values[AppLanguage.preferenceKey] = language.rawValue
            prefs.setVolatileDomain(values, forName: domain)
        }
        defer { prefs.setVolatileDomain(previous, forName: domain) }
        useLanguage(.chinese)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FleetReply.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        func fetch(_ host: String, includeHistory: Bool) async throws -> Fleet {
            try await withCheckedThrowingContinuation { continuation in
                _ = HubClient.fetch(from: URL(string: "https://" + host)!, token: "test-viewer", session: session,
                                    includeHistory: includeHistory) { continuation.resume(with: $0) }
            }
        }
        let compact = try await fetch("compact.invalid", includeHistory: false)
        precondition(compact.devices.first?.history.isEmpty == true && compact.devices.first?.snapshot == nil)
        let full = try await fetch("full.invalid", includeHistory: true)
        let device = full.devices.first!
        precondition(device.operatingSystem == .apple("macOS") && compact.devices[0].operatingSystem.displayName == "系统未知")
        precondition(DeviceSystem(" Darwin ", fallback: "Linux") == .apple("macOS"))
        precondition(DeviceSystem(" ", fallback: "LINUX") == .linux)
        precondition(DeviceSystem(nil, fallback: "Windows") == .windows)
        precondition(DeviceSystem("iOS") == .apple("iOS") && DeviceSystem("FreeBSD") == .other("FreeBSD"))
        precondition(compact.canRename == nil && compact.devices[0].sourceName == compact.devices[0].name)
        precondition(full.canRename == true && device.name == "工作台" && device.customName == "工作台" && device.sourceName == "Mac mini")
        func rename(_ host: String, _ name: String, previous: String) async throws -> DeviceNameResult {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    _ = try HubClient.rename("ts:peer", change: DeviceNameChange(name: name, previousName: previous),
                                             from: URL(string: "https://" + host)!, token: "test-viewer", session: session) {
                        continuation.resume(with: $0)
                    }
                } catch { continuation.resume(throwing: error) }
            }
        }
        let renamed = try await rename("rename.invalid", "渲染机 🖥️", previous: "")
        precondition(renamed.id == "ts:peer" && renamed.name == "渲染机 🖥️" && renamed.sourceName == "laptop")
        let restored = try await rename("restore.invalid", "", previous: renamed.customName)
        precondition(restored.customName.isEmpty && restored.name == "laptop")
        do {
            _ = try await rename("conflict.invalid", "渲染机 🖥️", previous: "")
            fatalError("Expected rename conflict")
        } catch let error as HubResponseError { precondition(error.statusCode == 409) }

        precondition(device.snapshot?.uptimeText == "2 天 3 小时 4 分钟")
        func formatUptime(_ seconds: UInt64?, warnings: [String] = []) throws -> String? {
            var sample: [String: Any] = ["os": "linux", "cpu_percent": 0, "warnings": warnings,
                                         "memory": ["total": 1024, "used": 512, "percent": 50]]
            sample["uptime_seconds"] = seconds
            let data = try JSONSerialization.data(withJSONObject: sample)
            return try JSONDecoder().decode(Snapshot.self, from: data).uptimeText
        }
        let boundaryCases: [(UInt64?, String?)] = [(nil, nil), (0, "不足 1 分钟"), (59, "不足 1 分钟"),
                                                   (60, "1 分钟"), (3_600, "1 小时 0 分钟"), (86_400, "1 天 0 小时 0 分钟")]
        for (seconds, expected) in boundaryCases {
            let actual = try formatUptime(seconds)
            precondition(actual == expected)
        }
        let unavailable = try formatUptime(0, warnings: ["Uptime unavailable: permission denied"])
        precondition(unavailable == nil)
        precondition(device.history.first?.cpuPercent == 14 && device.history.first?.diskPercent == 42)
        precondition(device.snapshot?.network?.recvBytes == 41 && device.snapshot?.temperatures.first?.celsius == 45)
        precondition(device.snapshot?.disks.first?.displayName == "Macintosh HD")
        precondition(device.snapshot?.gpus.first?.utilizationPercent == nil)
        do {
            _ = try await fetch("denied.invalid", includeHistory: true)
            fatalError("Expected authorization failure")
        } catch is HubResponseError {}
        try await checkTailSelection()
        try checkFleetNavigation()
        try checkResourceSummaries()
        try checkAlertReceipts()
        try checkOverviewOrder()
        try checkLANInventory()
        print("PASS · LAN interface filtering, dual-stack grouping, same-subnet collector matching and demo isolation")
        useLanguage(.english)
        precondition(compact.devices[0].operatingSystem.displayName == "Unknown OS")
        precondition(device.snapshot?.uptimeText == "2d 3h 4m")
        precondition(AppLanguage.current.locale.language.languageCode?.identifier == "en")
        precondition(device.name == "工作台" && device.sourceName == "Mac mini")
        print("PASS · English presentation, unchanged device names and language switching")
        print("PASS · card placement, filtering, returning devices, persistence, Hub isolation and reset")
        print("PASS · persistent per-Hub alert acknowledgement, changing readings, escalation, recovery and independent resources")
        print("PASS · representative local disk, preserved detail volumes, per-GPU VRAM and shared memory")
        print("PASS · native fleet, compact polling, history, hardware data and authorization errors")
        print("PASS · device aliases, restore, concurrent edits and compatibility with older Hubs")
        print("PASS · Tailscale discovery, explicit selection, concurrent saves, read-only and legacy Hub")
        print("PASS · multi-device overview, stable selection across refresh and fallback when devices disappear")
    }
}
