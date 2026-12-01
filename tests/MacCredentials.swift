import Foundation
import Security

/// Run via macos-credentials-smoke.sh so the test has a fresh bundle identity.
@main
enum MacCredentials {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "LabHub Smoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() throws {
        guard let identifier = Bundle.main.bundleIdentifier, identifier.hasPrefix("app.labhub.test.credentials.") else {
            throw NSError(domain: "An isolated test bundle identifier is required", code: 2)
        }
        // This check must complete without interacting with the desktop.
        SecKeychainSetUserInteractionAllowed(false)
        let hub = try HubAddress.parse(" HTTP://Lab-Mini.Local:80/ ")
        let second = try HubAddress.parse("http://[::1]:7331")
        try require(hub.absoluteString == "http://lab-mini.local", "Hub origin normalization")
        try require(second.absoluteString == "http://[::1]:7331", "Local IPv6 address")
        try require(try HubAddress.parse("https://example.org:443/").absoluteString == "https://example.org", "Default HTTPS port")
        for invalid in ["http://example.org", "http://192.168.1.2/demo", "http://localhost:0", "https://user@example.org"] {
            try require((try? HubAddress.parse(invalid)) == nil, "Unexpectedly accepted " + invalid)
        }

        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: identifier + ".viewer",
                                  kSecAttrAccount as String: "default"]
        var legacy = item
        legacy[kSecValueData as String] = Data("old-viewer".utf8)
        let status = SecItemAdd(legacy as CFDictionary, nil)
        try require(status == errSecSuccess, "Could not create isolated Keychain fixture (\(status))")
        defer { SecItemDelete(item as CFDictionary) }

        try require(try TokenStore.load(for: hub) == "old-viewer", "Legacy credential migration")
        try require(try TokenStore.load(for: second).isEmpty, "Migrated credential is bound to its original Hub")
        try TokenStore.save("new-viewer", for: second)
        try require(try TokenStore.load(for: second) == "new-viewer", "Credential update")
        try require(try TokenStore.load(for: hub).isEmpty, "Credential must remain bound after switching Hubs")
        try TokenStore.save("", for: second)
        try require(try TokenStore.load(for: second).isEmpty, "Remove credential for demo mode")
        try TokenStore.save("fresh-viewer", for: hub)
        try require(try TokenStore.load(for: hub) == "fresh-viewer", "Fresh credential insertion")
        print("PASS · native Hub addresses, Keychain migration, origin binding, update, removal and insertion")
    }
}
