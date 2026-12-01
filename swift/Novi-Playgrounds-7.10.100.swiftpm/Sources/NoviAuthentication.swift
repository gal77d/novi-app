import Foundation
import Security

/// Optional provider token retained only when Google grants additional scopes
/// (for example, future YouTube/course access). Novi account authentication itself
/// is always handled by Supabase Auth in `NoviHostedAuthentication.swift`.
struct NoviGoogleGrant: Codable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var scope: String?

    var isUsable: Bool {
        !accessToken.isEmpty && expiresAt > Date().addingTimeInterval(60)
    }
}

enum NoviGoogleGrantStore {
    private static let service = "com.novi.auth.google"
    private static let account = "oauth-grant"

    static func load() -> NoviGoogleGrant? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(NoviGoogleGrant.self, from: data)
    }

    static func save(accessToken: String, refreshToken: String?, expiresIn: TimeInterval, scope: String?) throws {
        let previousRefresh = load()?.refreshToken
        let grant = NoviGoogleGrant(
            accessToken: accessToken,
            refreshToken: (refreshToken?.isEmpty == false ? refreshToken : previousRefresh),
            expiresAt: Date().addingTimeInterval(max(60, expiresIn)),
            scope: scope
        )
        let data = try JSONEncoder().encode(grant)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            attrs.forEach { add[$0.key] = $0.value }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus))
            }
        } else if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
