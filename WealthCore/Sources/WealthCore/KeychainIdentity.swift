// iOS implementations of PKCS12Importer and IdentityStore (issue #5).
// iOS only: on macOS, SecPKCS12Import also imports into the login keychain, which this code does not want.
// Not compiled in the Linux CI: built and checked on the Mac (.harness/docs/MAC-HANDOFF.md).
#if os(iOS)
import Foundation
import Security

/// `SecPKCS12Import` (https://developer.apple.com/documentation/security/secpkcs12import(_:_:_:)).
public struct SecurityPKCS12Importer: PKCS12Importer {
    public init() {}

    public func importIdentity(pkcs12: Data, password: String) throws(CertificateImportError) -> ImportedIdentity {
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        switch SecPKCS12Import(pkcs12 as CFData, options as CFDictionary, &items) {
        case errSecSuccess: break
        case errSecAuthFailed: throw .wrongPassword
        default: throw .notPKCS12
        }
        guard let entries = items as? [[String: Any]],
              let value = entries.first?[kSecImportItemIdentity as String],
              CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID()
        else { throw .noIdentity }
        let identity = value as! SecIdentity  // type checked just above
        return ImportedIdentity(info: try Self.info(of: identity), reference: identity)
    }

    static func info(of identity: SecIdentity) throws(CertificateImportError) -> CertificateInfo {
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else {
            throw .noIdentity
        }
        do {
            return try CertificateInfo(der: SecCertificateCopyData(certificate) as Data)
        } catch {
            throw .unreadableCertificate
        }
    }
}

/// The app keychain holds at most one identity: the client certificate of this device.
/// Accessibility: `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (not in backups, not on another device).
public struct KeychainIdentityStore: IdentityStore {
    public init() {}

    public func save(_ identity: ImportedIdentity) throws(CertificateImportError) {
        guard let reference = identity.reference, CFGetTypeID(reference) == SecIdentityGetTypeID() else {
            throw .noIdentity
        }
        let attributes: [String: Any] = [
            kSecValueRef as String: reference,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw .storeFailed }
    }

    public func load() -> ImportedIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let result,
              CFGetTypeID(result) == SecIdentityGetTypeID()
        else { return nil }
        let identity = result as! SecIdentity  // type checked just above
        guard let info = try? SecurityPKCS12Importer.info(of: identity) else { return nil }
        return ImportedIdentity(info: info, reference: identity)
    }

    /// Removes the identity's certificate and private key.
    public func delete() throws(CertificateImportError) {
        for itemClass in [kSecClassIdentity, kSecClassCertificate, kSecClassKey] {
            let status = SecItemDelete([kSecClass as String: itemClass] as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw .storeFailed }
        }
    }
}
#endif
