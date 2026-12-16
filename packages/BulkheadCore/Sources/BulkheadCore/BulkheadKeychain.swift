// BulkheadKeychain — Device-local Keychain secret storage with testable in-memory double.
// INVARIANT: Uses kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly so background wakes work
// without ever syncing webhook secrets to iCloud or persisting plaintext to UserDefaults.
// WHY: Single secret storage primitive shared by Ballast webhooks and future Bulkhead vessels.

import Foundation
import Security

public enum KeychainError: Error, Equatable, LocalizedError, Sendable {
    case unexpectedStatus(OSStatus)
    case invalidUTF8Data

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            return "Keychain operation failed with OSStatus \(status)"
        case .invalidUTF8Data:
            return "Keychain item could not be decoded as UTF-8"
        }
    }
}

public protocol KeychainStore: Sendable {
    func setData(_ data: Data, forAccount account: String) throws
    func data(forAccount account: String) throws -> Data?
    func delete(account: String) throws
}

public extension KeychainStore {
    func setString(_ value: String, forAccount account: String) throws {
        try setData(Data(value.utf8), forAccount: account)
    }

    func string(forAccount account: String) throws -> String? {
        guard let raw = try data(forAccount: account) else { return nil }
        guard let decoded = String(data: raw, encoding: .utf8) else {
            throw KeychainError.invalidUTF8Data
        }
        return decoded
    }

    func hasValue(forAccount account: String) -> Bool {
        (try? data(forAccount: account)) != nil
    }
}

public final class SecurityKeychainStore: KeychainStore, @unchecked Sendable {
    private let service: String

    private let accessGroup: String?

    public init(service: String = "studio.bulkhead.ballast", accessGroup: String? = nil) {
        self.accessGroup = accessGroup
        self.service = service
    }

    public func setData(_ data: Data, forAccount account: String) throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        query[kSecAttrAccessGroup as String] = accessGroup

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.unexpectedStatus(updateStatus)
        }

        var insertQuery = query
        insertQuery[kSecValueData as String] = data
        insertQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(insertQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }

    public func data(forAccount account: String) throws -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        query[kSecAttrAccessGroup as String] = accessGroup

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        return item as? Data
    }

    public func delete(account: String) throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        query[kSecAttrAccessGroup as String] = accessGroup
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}

public final class InMemoryKeychainStore: KeychainStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init(initial: [String: String] = [:]) {
        for (key, value) in initial {
            storage[key] = Data(value.utf8)
        }
    }

    public func setData(_ data: Data, forAccount account: String) throws {
        lock.withLock {
            storage[account] = data
        }
    }

    public func data(forAccount account: String) throws -> Data? {
        lock.withLock {
            storage[account]
        }
    }

    public func delete(account: String) throws {
        lock.withLock {
            _ = storage.removeValue(forKey: account)
        }
    }
}
