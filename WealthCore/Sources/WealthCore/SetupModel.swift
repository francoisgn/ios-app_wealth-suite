import Foundation
import Observation

/// Where the backend address is kept. Not a secret (the hostname stays on the device, never in git).
public protocol BackendAddressStore: Sendable {
    func load() -> String?
    /// `nil` removes it.
    func save(_ text: String?)
}

public struct UserDefaultsAddressStore: BackendAddressStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> String? { defaults.string(forKey: key) }

    public func save(_ text: String?) {
        if let text { defaults.set(text, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// First-launch and settings screens (#5, #6): the backend address and the client certificate.
/// The `.p12` password is never a property of this model: it is a parameter of `importSelected`, used for that call
/// only, never logged or kept. The picked file bytes stay in memory only until the import succeeds or the settings sheet
/// closes (`clearSelection`): the model itself lives as long as the app.
@MainActor
@Observable
public final class SetupModel {
    public struct Notice: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case success, warning, error }
        public let kind: Kind
        public let text: String
    }

    /// A `.p12` is a few kilobytes; anything beyond this is not one (and is not loaded into memory further).
    public static let maxFileSize = 1_000_000

    /// Text of the address field. Used only once committed (`commitAddress`, or an import).
    public var addressText: String
    public private(set) var addressError: String?
    /// The committed, valid backend address.
    public private(set) var backend: BackendURL?
    public private(set) var certificate: CertificateInfo?
    public private(set) var notice: Notice?
    public private(set) var selectedFileName: String?
    /// Bumped whenever the address or the certificate changes: the app rebuilds what depends on them.
    public private(set) var revision = 0

    private var selectedData: Data?
    private let manager: ClientCertificateManager
    private let addresses: any BackendAddressStore
    private let wipeBankData: @Sendable () -> Void
    private let wipeBackendData: @Sendable () -> Void
    private let locale: Locale
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date

    /// - Parameters:
    ///   - wipeBankData: clears everything the phone keeps of the bank data; run when the certificate is deleted.
    ///   - wipeBackendData: clears what the previous backend gave, when the address changes; defaults to
    ///     `wipeBankData`. It must not touch the user's own setup (the account order).
    public init(
        manager: ClientCertificateManager, addresses: any BackendAddressStore,
        wipeBankData: @escaping @Sendable () -> Void, wipeBackendData: (@Sendable () -> Void)? = nil,
        locale: Locale = .current, timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.manager = manager
        self.addresses = addresses
        self.wipeBankData = wipeBankData
        self.wipeBackendData = wipeBackendData ?? wipeBankData
        self.locale = locale
        self.timeZone = timeZone
        self.now = now
        let saved = addresses.load()
        addressText = saved ?? ""
        backend = saved.flatMap { try? BackendURL($0) }
        certificate = manager.current()?.info
    }

    /// Both are set: the summary can open.
    public var isComplete: Bool { certificate != nil && backend != nil }

    public var certificateStatus: CertificateStatus? { certificate?.status(at: now()) }

    /// "iphone, valid until Dec 6, 2028"
    public var certificateLine: String? {
        certificate.map { "\(name(of: $0)), valid until \(date($0.notAfter))" }
    }

    /// The address field differs from the committed address (a "Save" is worth showing).
    public var hasUncommittedAddress: Bool {
        let trimmed = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed != (backend?.url.absoluteString ?? "")
    }

    // MARK: - Address

    /// Validates the field (https only, `BackendURL`) and saves it. An invalid text leaves the saved address alone.
    @discardableResult
    public func commitAddress() -> Bool {
        do {
            let valid = try BackendURL(addressText)
            addressError = nil
            // Saved even when unchanged: the value in use may come from a launch argument, not from the store.
            addresses.save(valid.url.absoluteString)
            if valid != backend {
                // What the previous backend gave must not be shown as the new one's.
                if backend != nil { wipeBackendData() }
                backend = valid
                revision += 1
            }
            addressText = valid.url.absoluteString
            return true
        } catch {
            addressError = "Enter the backend address as https://host (https only)."
            return false
        }
    }

    // MARK: - Certificate

    public func select(fileName: String, data: Data) {
        guard data.count <= Self.maxFileSize else {
            selectedFileName = nil
            selectedData = nil
            notice = Notice(kind: .error, text: "This file is too large to be a certificate bundle.")
            return
        }
        selectedFileName = fileName
        selectedData = data
        notice = nil
    }

    public func dismissNotice() { notice = nil }

    /// Forgets the picked file (the settings sheet closed).
    public func clearSelection() {
        selectedFileName = nil
        selectedData = nil
    }

    public func fileUnreadable() {
        selectedFileName = nil
        selectedData = nil
        notice = Notice(kind: .error, text: "The file could not be read. Pick it again.")
    }

    /// Imports the picked file with `password`; the address is committed first. Nothing is stored on failure.
    public func importSelected(password: String) {
        guard let data = selectedData else {
            notice = Notice(kind: .error, text: "Pick the .p12 file first.")
            return
        }
        guard commitAddress() else {
            notice = Notice(kind: .error, text: "Enter the backend address first.")
            return
        }
        do {
            let result = try manager.importCertificate(data, password: password)
            certificate = result.info
            selectedData = nil
            selectedFileName = nil
            revision += 1
            let line = "\(name(of: result.info)), valid until \(date(result.info.notAfter))"
            switch result.status {
            case .expiringSoon(let days):
                notice = Notice(
                    kind: .warning,
                    text: "Certificate installed: \(line). It expires in \(days) \(days == 1 ? "day" : "days"): "
                        + "issue a new one soon.")
            default:
                notice = Notice(kind: .success, text: "Certificate installed: \(line).")
            }
        } catch {
            notice = Notice(kind: .error, text: Self.message(for: error, date: date))
        }
    }

    /// Removes the certificate and the bank data cached on the phone. The address stays.
    public func removeCertificate() {
        do {
            try manager.remove()
        } catch {
            notice = Notice(kind: .error, text: Self.message(for: error, date: date))
            return
        }
        wipeBankData()
        certificate = nil
        selectedData = nil
        selectedFileName = nil
        notice = nil
        revision += 1
    }

    // MARK: - Text

    private func name(of info: CertificateInfo) -> String { info.commonName ?? "client certificate" }

    private func date(_ value: Date) -> String {
        value.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone))
    }

    private static func message(for error: CertificateImportError, date: (Date) -> String) -> String {
        switch error {
        case .wrongPassword: return "Wrong password for this file."
        case .notPKCS12: return "This file is not a PKCS#12 (.p12) certificate bundle."
        case .noIdentity: return "This file holds no client certificate with its private key."
        case .unreadableCertificate: return "The certificate in this file could not be read."
        case .expired(let notAfter): return "This certificate expired on \(date(notAfter)): issue a new one."
        case .storeFailed: return "The certificate could not be saved to the Keychain."
        }
    }
}
