import Foundation
import Security

/// One device-only generic password in the keychain, such as the assistant's
/// model API keys.
struct LedgerKeychainKeyStore {
    var service: String
    var account: String
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: account, kSecAttrSynchronizable: false]
    }
    /// Readable once the device has been unlocked after boot. `WhenUnlocked`
    /// made a read fail whenever the app ran with the phone locked (a
    /// background launch, a turn finishing after the screen turned off), which
    /// looked exactly like a key that was never saved.
    private static var accessible: CFString { kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }

    func load() throws -> String? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { throw keychainError(status) }
        // Items saved before the accessibility change are moved over while
        // the keychain is readable, so they stay readable once locked.
        _ = SecItemUpdate(query as CFDictionary, [kSecAttrAccessible: Self.accessible] as CFDictionary)
        return key
    }
    func save(_ key: String) throws {
        let attributes: [CFString: Any] = [kSecValueData: Data(key.utf8), kSecAttrAccessible: Self.accessible]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            attributes.forEach { item[$0.key] = $0.value }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw keychainError(added) }
        } else if status != errSecSuccess { throw keychainError(status) }
    }
    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw keychainError(status) }
    }

    /// Whether a thrown error means the keychain could not answer right now
    /// (locked device, data protection not yet available) rather than the
    /// item being gone. Such a read is worth repeating once the device is
    /// unlocked.
    static func isTemporarilyUnavailable(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == errorDomain else { return false }
        return [errSecInteractionNotAllowed, errSecNotAvailable, errSecAuthFailed].contains(OSStatus(error.code))
    }

    private static let errorDomain = "LedgerKeychainKeyStore"
    private func keychainError(_ status: OSStatus) -> NSError {
        NSError(domain: Self.errorDomain, code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: String(localized: "无法访问本机 API Key，请解锁设备后重试。")])
    }
}

/// Smart classification (Jev) and the 一句话记账 semantic parser were removed.
/// Their API keys stayed in the keychain and their switches in UserDefaults;
/// this deletes them once so no unused credential is left on the device.
enum RemovedFeatureCredentials {
    private static let doneKey = "ledger.removed-ai-credentials-purged"

    static func purgeOnce(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: doneKey) else { return }
        do {
            try LedgerKeychainKeyStore(service: "com.qiaoborui.ledger.typesafe", account: "api-key").remove()
            try LedgerKeychainKeyStore(service: "com.qiaoborui.ledger.semantic-parser", account: "api-key").remove()
        } catch {
            // A locked keychain: try again on the next launch.
            return
        }
        defaults.removeObject(forKey: "ledger.import-classification.enabled-ledgers")
        defaults.removeObject(forKey: "ledger.bookkeeping.semantic-configuration")
        defaults.set(true, forKey: doneKey)
    }
}
