import Foundation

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
        print("PASS · native fleet, compact polling, history, hardware data and authorization errors")
        print("PASS · device aliases, restore, concurrent edits and compatibility with older Hubs")
        print("PASS · Tailscale discovery, explicit selection, concurrent saves, read-only and legacy Hub")
    }
}
