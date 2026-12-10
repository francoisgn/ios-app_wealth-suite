import Foundation

/// Why importing or storing the client certificate failed. Never carries the password or the file content.
public enum CertificateImportError: Error, Equatable, Sendable {
    case wrongPassword
    case notPKCS12
    case noIdentity
    case unreadableCertificate
    /// Refused: the backend would reject it anyway. Carries the date so the app can say when it expired.
    case expired(notAfter: Date)
    case storeFailed
}

/// The identity (certificate + private key) taken from a `.p12`. `reference` is the platform object
/// (`SecIdentity` on Apple platforms, immutable and thread-safe), opaque to the rest of WealthCore.
public struct ImportedIdentity: @unchecked Sendable {
    public let info: CertificateInfo
    public let reference: AnyObject?

    public init(info: CertificateInfo, reference: AnyObject? = nil) {
        self.info = info
        self.reference = reference
    }
}

/// What the Keychain says about the client certificate. "No answer" is kept apart from "none": a locked phone or a
/// Keychain error must never be read as "the certificate is gone" by code that deletes data with it.
public enum IdentityPresence: Equatable, Sendable {
    case present
    /// The Keychain answered that it holds no identity.
    case absent
    /// The Keychain did not answer the question (locked, interaction not allowed, any other error).
    case unknown

    /// From the `OSStatus` of `SecItemCopyMatching`. The two values are those of Security/SecBase.h (iOS 27.2 SDK):
    /// `errSecSuccess` = 0 and `errSecItemNotFound` = -25300; they are written out so that this stays testable
    /// where the Security framework does not exist.
    public init(keychainStatus: Int32) {
        switch keychainStatus {
        case 0: self = .present
        case -25300: self = .absent
        default: self = .unknown
        }
    }
}

public protocol PKCS12Importer: Sendable {
    func importIdentity(pkcs12: Data, password: String) throws(CertificateImportError) -> ImportedIdentity
}

/// One identity per app.
public protocol IdentityStore: Sendable {
    func save(_ identity: ImportedIdentity) throws(CertificateImportError)
    func load() -> ImportedIdentity?
    func delete() throws(CertificateImportError)
}

public struct CertificateImportResult: Equatable, Sendable {
    public let info: CertificateInfo
    public let status: CertificateStatus
}

/// Import, replace, read and remove the app's client certificate (issue #5).
public struct ClientCertificateManager: Sendable {
    private let importer: any PKCS12Importer
    private let store: any IdentityStore
    private let now: @Sendable () -> Date

    public init(importer: any PKCS12Importer, store: any IdentityStore, now: @escaping @Sendable () -> Date = Date.init)
    {
        self.importer = importer
        self.store = store
        self.now = now
    }

    /// Nothing changes unless the file opens, holds an identity and is not expired. The previous identity is
    /// replaced; if the new one cannot be saved, the previous one is put back and the error is reported.
    /// The store is cleared even when the previous identity cannot be read (orphan item, unparsable certificate).
    public func importCertificate(_ pkcs12: Data, password: String) throws(CertificateImportError)
        -> CertificateImportResult
    {
        let identity = try importer.importIdentity(pkcs12: pkcs12, password: password)
        let status = identity.info.status(at: now())
        if status == .expired { throw .expired(notAfter: identity.info.notAfter) }
        let previous = store.load()
        try store.delete()
        do {
            try store.save(identity)
        } catch {
            if let previous { try? store.save(previous) }
            throw error
        }
        return CertificateImportResult(info: identity.info, status: status)
    }

    public func current() -> ImportedIdentity? { store.load() }

    public func remove() throws(CertificateImportError) { try store.delete() }
}
