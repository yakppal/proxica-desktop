import Foundation
import Security

/// The metadata store's encryption key, kept in the user's Keychain.
///
/// 32 random bytes, made on first use and stored as a generic password
/// that never leaves this Mac (not synchronized). Keychain access is tied to
/// the app's signature, so a Developer ID signed Proxica reads it without a
/// prompt across updates.
enum StoreKey {
    static let service = "com.yakppal.proxica.metadata-store"
    static let account = "proxica.sqlite"

    enum KeyError: Error, CustomStringConvertible {
        case keychain(OSStatus)
        case random(OSStatus)
        var description: String {
            switch self {
            case .keychain(let s): return "keychain: \(SecCopyErrorMessageString(s, nil) as String? ?? "status \(s)")"
            case .random(let s): return "random bytes: status \(s)"
            }
        }
    }

    /// The stored key, or a new one saved now.
    static func loadOrCreate(service: String = service, account: String = account) throws -> Data {
        if let key = try load(service: service, account: account) { return key }
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw KeyError.random(status) }
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Proxica database key",
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: bytes,
        ]
        let added = SecItemAdd(add as CFDictionary, nil)
        // Another Proxica process saved one first: use theirs.
        if added == errSecDuplicateItem, let key = try load(service: service, account: account) { return key }
        guard added == errSecSuccess else { throw KeyError.keychain(added) }
        return bytes
    }

    private static func load(service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else {
            throw KeyError.keychain(status == errSecSuccess ? errSecDecode : status)
        }
        return data
    }
}
