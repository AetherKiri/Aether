import Foundation
import Security

// Keep the entire configuration together so that a failed update can never
// pair an old password with a new server. Never sync it through iCloud.
private let webDAVQuery: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "org.aether") + ".WebDAV.v1",
    kSecAttrAccount as String: "saves",
]

@_cdecl("aether_webdav_config_read")
public func aetherWebDAVConfigRead() -> UnsafeMutablePointer<CChar>? {
    var query = webDAVQuery
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return strdup("") }
    guard status == errSecSuccess, let data = result as? Data,
          let json = String(data: data, encoding: .utf8) else { return nil }
    return strdup(json)
}

@_cdecl("aether_webdav_config_write")
public func aetherWebDAVConfigWrite(_ value: UnsafePointer<CChar>) -> Bool {
    if value.pointee == 0 {
        let status = SecItemDelete(webDAVQuery as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
    let data = Data(bytes: value, count: strlen(value))
    let status = SecItemUpdate(webDAVQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status != errSecItemNotFound { return status == errSecSuccess }
    var item = webDAVQuery
    item[kSecValueData as String] = data
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
}
