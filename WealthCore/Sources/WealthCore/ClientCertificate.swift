import Foundation

/// Why importing or storing the client certificate failed. Never carries the password or the file content.
public enum CertificateImportError: Error, Equatable, Sendable {
    case wrongPassword
    case notPKCS12
    case noIdentity
    case unreadableCertificate
    case expired
    case storeFailed
}

/// The identity (certificate + private key) taken from a `.p12`. `reference` is the platform object
/// (`SecIdentity` on Apple platforms), opaque to the rest of WealthCore.
public struct ImportedIdentity: @unchecked Sendable {
    public let info: CertificateInfo
    public let handle: Data
    public let reference: AnyObject?

    public init(info: CertificateInfo, handle: Data = Data(), reference: AnyObject? = nil) {
        self.info = info
        self.handle = handle
        self.reference = reference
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

    public init(importer: any PKCS12Importer, store: any IdentityStore, now: @escaping @Sendable () -> Date = Date.init) {
        self.importer = importer
        self.store = store
        self.now = now
    }

    /// Nothing is stored unless the file opens, holds an identity and is not expired. A previous identity is replaced.
    public func importCertificate(_ pkcs12: Data, password: String) throws(CertificateImportError) -> CertificateImportResult {
        let identity = try importer.importIdentity(pkcs12: pkcs12, password: password)
        let status = identity.info.status(at: now())
        if status == .expired { throw .expired }
        if store.load() != nil { try store.delete() }
        try store.save(identity)
        return CertificateImportResult(info: identity.info, status: status)
    }

    public func current() -> ImportedIdentity? { store.load() }

    public func remove() throws(CertificateImportError) { try store.delete() }
}
