// iOS implementations of PKCS12Importer and IdentityStore (issue #5).
// iOS only: on macOS, SecPKCS12Import also imports into the login keychain, which this code does not want.
// Not compiled by `swift test` (Linux or macOS): only an iOS build compiles it, on the Mac:
//   cd WealthCore && xcodebuild build -scheme WealthCore -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
// (.harness/docs/MAC-HANDOFF.md).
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

    /// The app keychain holds at most one identity: the client certificate of this device (the manager deletes before
    /// it saves, and puts the previous identity back if the save fails).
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

        /// Whether the Keychain holds an identity, with "no answer" kept apart from "none" (`IdentityPresence`):
        /// `load()` returns nil in both cases.
        public func presence() -> IdentityPresence {
            let query: [String: Any] = [
                kSecClass as String: kSecClassIdentity,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            return IdentityPresence(keychainStatus: SecItemCopyMatching(query as CFDictionary, nil))
        }

        /// Removes the stored identity (its certificate and private key) by reference, never by class alone, so other
        /// certificates or keys the app may keep later are not touched. Works even if the certificate cannot be parsed.
        /// To check on the Mac: deleting an identity reference removes both its certificate and its key.
        public func delete() throws(CertificateImportError) {
            let query: [String: Any] = [
                kSecClass as String: kSecClassIdentity,
                kSecReturnRef as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll,
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return }
            guard status == errSecSuccess, let identities = result as? [AnyObject] else { throw .storeFailed }
            for identity in identities {
                let deleted = SecItemDelete([kSecValueRef as String: identity] as CFDictionary)
                guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw .storeFailed }
            }
        }
    }
#endif
