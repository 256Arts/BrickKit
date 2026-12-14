import Foundation
import Security
import Synchronization

extension BrickLink {
    /// Where the account service's credential is kept.
    public protocol CredentialStore: Sendable {
        func credential() throws -> String?
        /// `nil` deletes it.
        func setCredential(_ credential: String?) throws
    }

    public struct KeychainError: Error, CustomStringConvertible {
        public var status: OSStatus
        public var description: String {
            "Keychain error \(status): \(SecCopyErrorMessageString(status, nil) as String? ?? "unknown")"
        }
    }

    /// The credential as an iCloud Keychain item, so every device signed in to the same Apple Account
    /// shares it. Without the keychain entitlement (unsigned builds, `swift test`) it falls back to a
    /// local item.
    public struct KeychainCredentialStore: CredentialStore {
        public let service: String
        public let account: String

        public init(service: String = "BrickLink", account: String = "credential") {
            self.service = service
            self.account = account
        }

        private var baseQuery: [CFString: Any] {
            [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        }

        /// The synced (data protection) keychain first, then the local fallback (on macOS the legacy file
        /// keychain).
        private var queries: [[CFString: Any]] {
            var synced = baseQuery
            synced[kSecAttrSynchronizable] = kSecAttrSynchronizableAny
            synced[kSecUseDataProtectionKeychain] = true
            return [synced, baseQuery]
        }

        public func credential() throws -> String? {
            for var query in queries {
                query[kSecReturnData] = true
                query[kSecMatchLimit] = kSecMatchLimitOne
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                if status == errSecItemNotFound || status == errSecMissingEntitlement { continue }
                guard status == errSecSuccess else { throw KeychainError(status: status) }
                return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
            }
            return nil
        }

        public func setCredential(_ token: String?) throws {
            for query in queries {
                let status = SecItemDelete(query as CFDictionary)
                guard [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(status) else {
                    throw KeychainError(status: status)
                }
            }
            guard let token, !token.isEmpty else { return }

            var item = baseQuery
            item[kSecValueData] = Data(token.utf8)
            item[kSecAttrLabel] = "BrickLink sign-in"
            item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
            var synced = item
            synced[kSecAttrSynchronizable] = true
            synced[kSecUseDataProtectionKeychain] = true
            var status = SecItemAdd(synced as CFDictionary, nil)
            if status == errSecMissingEntitlement {
                status = SecItemAdd(item as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw KeychainError(status: status) }
        }
    }

    /// Keeps the credential in memory only (tests, previews).
    public final class InMemoryCredentialStore: CredentialStore {
        private let token: Mutex<String?>
        public init(credential: String? = nil) { token = Mutex(credential) }
        public func credential() -> String? { token.withLock { $0 } }
        public func setCredential(_ newValue: String?) { token.withLock { $0 = newValue } }
    }
}
