import Foundation
import Security

/// A service the app needs an API key for (see README, "API keys").
enum APIKeyProvider: String, CaseIterable, Identifiable, Sendable {
    case elevenLabs, xAI, anthropic

    var id: Self { self }

    var name: String {
        switch self {
        case .elevenLabs: "ElevenLabs"
        case .xAI: "xAI"
        case .anthropic: "Anthropic"
        }
    }
}

/// Where API keys are kept. Keys are entered in the app and never built into it.
protocol APIKeyStoring: Sendable {
    func key(for provider: APIKeyProvider) -> String?
    /// Stores `key`, or removes the stored key when `key` is nil.
    func setKey(_ key: String?, for provider: APIKeyProvider) throws
}

/// Why the Keychain did not store or remove a key.
struct KeychainError: Error, Equatable, LocalizedError {
    var status: OSStatus

    var errorDescription: String? {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "The Keychain could not save the key: \(reason)"
    }
}

/// Keeps keys in the device's Keychain, one generic password per provider.
struct KeychainKeys: APIKeyStoring {
    /// Separates this app's keys from other apps' on the Mac, where the login keychain is shared.
    var service = (Bundle.main.bundleIdentifier ?? "talkative") + ".api-keys"

    private func query(_ provider: APIKeyProvider) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: provider.rawValue]
    }

    func key(for provider: APIKeyProvider) -> String? {
        var query = query(provider)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setKey(_ key: String?, for provider: APIKeyProvider) throws {
        guard let key else {
            let status = SecItemDelete(query(provider) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = Data(key.utf8)
        var status = SecItemUpdate(query(provider) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(provider)
            item[kSecValueData] = data
            item[kSecAttrLabel] = "Talkative \(provider.name) API key"
            // Readable while the device is unlocked, and never copied to another device or a backup.
            item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

/// Keeps keys in memory only. Used by previews and tests, which must leave the Keychain alone.
final class MemoryKeys: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [APIKeyProvider: String]

    init(_ keys: [APIKeyProvider: String] = [:]) {
        self.keys = keys
    }

    func key(for provider: APIKeyProvider) -> String? {
        lock.withLock { keys[provider] }
    }

    func setKey(_ key: String?, for provider: APIKeyProvider) throws {
        lock.withLock { keys[provider] = key }
    }
}
