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

/// Keeps keys in the Keychain, one generic password per provider.
///
/// A key is stored as an iCloud Keychain item in the access group the six apps share (see
/// `Targets/Talkative.entitlements`), so a key entered on one device reaches the user's others.
/// A build without that entitlement (an unsigned Mac build) cannot use iCloud Keychain, and keeps
/// its keys on the device instead.
struct KeychainKeys: APIKeyStoring {
    /// The same in all six apps, whose bundle identifiers differ only in the last part.
    var service = Self.appFamily + ".api-keys"
    /// Where a version that kept each app's keys apart stored them. Keys found here are moved.
    var legacyService: String? = Bundle.main.bundleIdentifier.map { $0 + ".api-keys" }
    /// Whether keys go to iCloud Keychain. Tests turn this off to keep out of the user's account.
    var syncs = true

    private static var appFamily: String {
        guard let id = Bundle.main.bundleIdentifier else { return "talkative" }
        return id.split(separator: ".").dropLast().joined(separator: ".")
    }

    private func query(_ provider: APIKeyProvider, service: String, synced: Bool) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: provider.rawValue,
         kSecAttrSynchronizable: synced]
    }

    /// Every place a key for `provider` may be, in the order they are read.
    private func places(_ provider: APIKeyProvider) -> [[CFString: Any]] {
        var places = syncs ? [query(provider, service: service, synced: true)] : []
        places.append(query(provider, service: service, synced: false))
        if let legacyService, legacyService != service {
            places.append(query(provider, service: legacyService, synced: false))
        }
        return places
    }

    private func read(_ query: [CFString: Any]) -> String? {
        var query = query
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func write(_ key: String, to query: [CFString: Any]) -> OSStatus {
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var item = query
        item[kSecValueData] = data
        item[kSecAttrLabel] = "Talkative \(query[kSecAttrAccount] ?? "") API key"
        // Readable while the device is unlocked. Only an item that is not tied to this device can
        // travel through iCloud Keychain.
        let synced = query[kSecAttrSynchronizable] as? Bool == true
        item[kSecAttrAccessible] = synced ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    private func remove(_ places: some Sequence<[CFString: Any]>) throws {
        for place in places {
            let status = SecItemDelete(place as CFDictionary)
            // A build that may not use iCloud Keychain has nothing there to remove.
            guard [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(status) else {
                throw KeychainError(status: status)
            }
        }
    }

    func key(for provider: APIKeyProvider) -> String? {
        let places = places(provider)
        guard let index = places.firstIndex(where: { read($0) != nil }), let key = read(places[index]) else { return nil }
        // A key found anywhere but the first place was stored by an earlier version, or before
        // this build could use iCloud Keychain. Move it, so that the other devices get it too.
        if index > 0 { try? setKey(key, for: provider) }
        return key
    }

    func setKey(_ key: String?, for provider: APIKeyProvider) throws {
        let places = places(provider)
        guard let key else { return try remove(places) }
        for (index, place) in places.enumerated() {
            let status = write(key, to: place)
            // Without the entitlement iCloud Keychain refuses; the next place is on the device.
            if status == errSecMissingEntitlement, place[kSecAttrSynchronizable] as? Bool == true { continue }
            guard status == errSecSuccess else { throw KeychainError(status: status) }
            // Leave no older copy behind to be read in place of this one.
            return try remove(places.dropFirst(index + 1))
        }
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
