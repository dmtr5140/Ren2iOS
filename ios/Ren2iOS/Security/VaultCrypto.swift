import CryptoKit
import Foundation
import Security

enum VaultCryptoError: LocalizedError {
    case keychainFailure(OSStatus)
    case invalidKeyData

    var errorDescription: String? {
        switch self {
        case .keychainFailure(let status):
            return "Keychain error (OSStatus \(status))"
        case .invalidKeyData:
            return "Stored encryption key has invalid length"
        }
    }
}

/// Manages the per-app 256-bit AES-GCM master key in Keychain and encrypts/decrypts vault metadata.
final class VaultCrypto {
    static let shared = VaultCrypto()

    private let account = "ren2ios.vault.masterKey.v1"
    private var cachedKey: SymmetricKey?
    private let lock = NSLock()

    private var serviceName: String {
        Bundle.main.bundleIdentifier ?? "local.personal.ren2ios"
    }

    private init() {}

    func seal(_ plaintext: Data) throws -> Data {
        let key = try loadOrCreateMasterKey()
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw VaultCryptoError.invalidKeyData
        }
        return combined
    }

    func open(_ combinedCiphertext: Data) throws -> Data {
        let key = try loadOrCreateMasterKey()
        let box = try AES.GCM.SealedBox(combined: combinedCiphertext)
        return try AES.GCM.open(box, using: key)
    }

    private func loadOrCreateMasterKey() throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }

        if let existing = cachedKey {
            return existing
        }

        if let raw = try readKeyFromKeychain() {
            guard raw.count == 32 else {
                throw VaultCryptoError.invalidKeyData
            }
            let key = SymmetricKey(data: raw)
            cachedKey = key
            return key
        }

        let newKey = SymmetricKey(size: .bits256)
        let raw = newKey.withUnsafeBytes { Data($0) }
        try saveKeyToKeychain(raw)
        cachedKey = newKey
        return newKey
    }

    private func readKeyFromKeychain() throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw VaultCryptoError.keychainFailure(status)
        }
        return result as? Data
    }

    private func saveKeyToKeychain(_ keyData: Data) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(baseQuery as CFDictionary)

        var attrs = baseQuery
        attrs[kSecValueData as String] = keyData
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw VaultCryptoError.keychainFailure(status)
        }
    }
}
