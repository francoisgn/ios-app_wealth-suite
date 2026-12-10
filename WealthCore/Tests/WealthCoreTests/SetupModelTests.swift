import Foundation
import Testing

@testable import WealthCore

private func utc(_ y: Int, _ mo: Int, _ d: Int) -> Date {
    var c = DateComponents()
    (c.year, c.month, c.day) = (y, mo, d)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    return cal.date(from: c)!
}

private final class FakeImporter: PKCS12Importer, @unchecked Sendable {
    var result: Result<ImportedIdentity, CertificateImportError>
    var passwords: [String] = []
    init(_ result: Result<ImportedIdentity, CertificateImportError>) { self.result = result }
    func importIdentity(pkcs12: Data, password: String) throws(CertificateImportError) -> ImportedIdentity {
        passwords.append(password)
        return try result.get()
    }
}

private final class FakeStore: IdentityStore, @unchecked Sendable {
    var saved: ImportedIdentity?
    var failDelete = false
    func save(_ identity: ImportedIdentity) throws(CertificateImportError) { saved = identity }
    func load() -> ImportedIdentity? { saved }
    func delete() throws(CertificateImportError) {
        if failDelete { throw .storeFailed }
        saved = nil
    }
}

private final class FakeAddresses: BackendAddressStore, @unchecked Sendable {
    var text: String?
    init(_ text: String? = nil) { self.text = text }
    func load() -> String? { text }
    func save(_ text: String?) { self.text = text }
}

private final class Counter: @unchecked Sendable {
    var wipes = 0
    var backendWipes = 0
}

private let now = utc(2026, 12, 9)

private func identity(_ cn: String?, expires: Date) -> ImportedIdentity {
    ImportedIdentity(info: CertificateInfo(commonName: cn, notAfter: expires))
}

@MainActor
private struct Rig {
    let importer: FakeImporter
    let store = FakeStore()
    let addresses: FakeAddresses
    let counter = Counter()
    let model: SetupModel

    init(
        _ result: Result<ImportedIdentity, CertificateImportError> = .failure(.notPKCS12), address: String? = nil,
        installed: ImportedIdentity? = nil
    ) {
        importer = FakeImporter(result)
        addresses = FakeAddresses(address)
        store.saved = installed
        let counter = counter
        model = SetupModel(
            manager: ClientCertificateManager(importer: importer, store: store, now: { now }),
            addresses: addresses, wipeBankData: { counter.wipes += 1 },
            wipeBackendData: { counter.backendWipes += 1 },
            locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!, now: { now })
    }
}

@MainActor
@Suite("Setup model")
struct SetupModelTests {
    @Test("fresh install: nothing set, not complete")
    func fresh() {
        let r = Rig()
        #expect(r.model.certificate == nil)
        #expect(r.model.backend == nil)
        #expect(r.model.addressText == "")
        #expect(!r.model.isComplete)
    }

    @Test("a saved address and an installed certificate at launch: complete")
    func restored() {
        let r = Rig(address: "https://wealth.example/", installed: identity("iphone", expires: utc(2028, 1, 1)))
        #expect(r.model.isComplete)
        #expect(r.model.addressText == "https://wealth.example/")
        #expect(r.model.certificate?.commonName == "iphone")
    }

    @Test("an invalid saved address is shown but not used")
    func invalidSaved() {
        let r = Rig(address: "http://insecure.example", installed: identity("iphone", expires: utc(2028, 1, 1)))
        #expect(r.model.addressText == "http://insecure.example")
        #expect(r.model.backend == nil)
        #expect(!r.model.isComplete)
    }

    @Test("commitAddress accepts https only, saves, and bumps the revision once")
    func commit() {
        let r = Rig()
        r.model.addressText = " https://wealth.example/ "
        let before = r.model.revision
        r.model.commitAddress()
        #expect(r.model.addressError == nil)
        #expect(r.model.backend?.url.absoluteString == "https://wealth.example")
        #expect(r.addresses.text == "https://wealth.example")
        #expect(r.model.revision == before + 1)
        r.model.commitAddress()
        #expect(r.model.revision == before + 1)
    }

    @Test("committing the address already in use still saves it (it may come from a launch argument)")
    func commitSavesActive() {
        let r = Rig(address: "https://wealth.example/")
        r.model.commitAddress()
        #expect(r.addresses.text == "https://wealth.example")
        #expect(r.model.revision == 0)
    }

    @Test("http, no host and text without a scheme are refused with a message; the saved address is kept")
    func commitRefused() {
        let r = Rig(address: "https://wealth.example")
        for text in ["http://wealth.example", "wealth.example", "https://", ""] {
            r.model.addressText = text
            r.model.commitAddress()
            #expect(r.model.addressError != nil, "\(text)")
        }
        #expect(r.addresses.text == "https://wealth.example")
        #expect(r.model.backend?.url.absoluteString == "https://wealth.example")
        r.model.addressText = "https://wealth.example"
        r.model.commitAddress()
        #expect(r.model.addressError == nil)
    }

    @Test("import needs a picked file")
    func noFile() {
        let r = Rig(.success(identity("iphone", expires: utc(2028, 1, 1))), address: "https://h.example")
        r.model.importSelected(password: "pw")
        #expect(r.model.notice?.kind == .error)
        #expect(r.importer.passwords.isEmpty)
    }

    @Test("import needs a valid address first, and keeps the picked file")
    func noAddress() {
        let r = Rig(.success(identity("iphone", expires: utc(2028, 1, 1))))
        r.model.select(fileName: "iphone.p12", data: Data([1]))
        r.model.importSelected(password: "pw")
        #expect(r.model.addressError != nil)
        #expect(r.importer.passwords.isEmpty)
        #expect(r.model.selectedFileName == "iphone.p12")
    }

    @Test("good import: stored, success notice with CN and expiry, complete, revision bumped")
    func importOK() {
        let r = Rig(.success(identity("iphone", expires: utc(2028, 12, 6))))
        r.model.addressText = "https://h.example"
        r.model.select(fileName: "iphone.p12", data: Data([1]))
        let before = r.model.revision
        r.model.importSelected(password: "pw")
        #expect(r.importer.passwords == ["pw"])
        #expect(
            r.model.notice
                == SetupModel.Notice(kind: .success, text: "Certificate installed: iphone, valid until Dec 6, 2028."))
        #expect(r.model.certificate?.commonName == "iphone")
        #expect(r.model.selectedFileName == nil)
        #expect(r.model.isComplete)
        #expect(r.model.revision > before)
        #expect(r.counter.wipes == 0)
    }

    @Test("the notice can be dismissed (the summary shows it once after the import)")
    func dismissNotice() {
        let r = Rig(.success(identity("iphone", expires: utc(2028, 12, 6))))
        r.model.addressText = "https://h.example"
        r.model.select(fileName: "x.p12", data: Data([1]))
        r.model.importSelected(password: "pw")
        #expect(r.model.notice != nil)
        r.model.dismissNotice()
        #expect(r.model.notice == nil)
    }

    @Test("a certificate without CN is shown by a generic name")
    func noCN() {
        let r = Rig(.success(identity(nil, expires: utc(2028, 12, 6))))
        r.model.addressText = "https://h.example"
        r.model.select(fileName: "x.p12", data: Data([1]))
        r.model.importSelected(password: "pw")
        #expect(r.model.notice?.text == "Certificate installed: client certificate, valid until Dec 6, 2028.")
    }

    @Test("30 days or less: stored, with a warning")
    func expiringSoon() {
        let r = Rig(.success(identity("iphone", expires: utc(2026, 12, 19))))
        r.model.addressText = "https://h.example"
        r.model.select(fileName: "iphone.p12", data: Data([1]))
        r.model.importSelected(password: "pw")
        #expect(r.model.notice?.kind == .warning)
        #expect(r.model.notice?.text.contains("10 days") == true)
        #expect(r.model.certificate != nil)
        #expect(r.model.isComplete)
    }

    @Test("expired: refused with its date, previous certificate untouched")
    func expired() {
        let r = Rig(
            .success(identity("old", expires: utc(2026, 1, 15))), address: "https://h.example",
            installed: identity("current", expires: utc(2028, 1, 1)))
        r.model.select(fileName: "old.p12", data: Data([1]))
        r.model.importSelected(password: "pw")
        #expect(r.model.notice?.kind == .error)
        #expect(r.model.notice?.text.contains("Jan 15, 2026") == true)
        #expect(r.model.certificate?.commonName == "current")
        #expect(r.store.saved?.info.commonName == "current")
    }

    @Test(
        "each import failure has its own message; the file stays picked so the password can be retried",
        arguments: [
            (CertificateImportError.wrongPassword, "password"),
            (.notPKCS12, "PKCS#12"),
            (.noIdentity, "private key"),
            (.unreadableCertificate, "could not be read"),
            (.storeFailed, "Keychain"),
        ])
    func failures(_ error: CertificateImportError, _ word: String) {
        let r = Rig(.failure(error))
        r.model.addressText = "https://h.example"
        r.model.select(fileName: "iphone.p12", data: Data([1]))
        r.model.importSelected(password: "pw")
        #expect(r.model.notice?.kind == .error)
        #expect(r.model.notice?.text.contains(word) == true)
        #expect(r.model.certificate == nil)
        #expect(r.model.selectedFileName == "iphone.p12")
    }

    @Test("an unreadable or oversized file is reported without calling the importer")
    func unreadableFile() {
        let r = Rig(.success(identity("iphone", expires: utc(2028, 12, 6))))
        r.model.addressText = "https://h.example"
        r.model.fileUnreadable()
        #expect(r.model.notice?.kind == .error)
        r.model.select(fileName: "big.p12", data: Data(count: SetupModel.maxFileSize + 1))
        #expect(r.model.selectedFileName == nil)
        #expect(r.model.notice?.kind == .error)
        #expect(r.importer.passwords.isEmpty)
    }

    @Test("re-import replaces the certificate")
    func reimport() {
        let r = Rig(
            .success(identity("second", expires: utc(2028, 12, 6))), address: "https://h.example",
            installed: identity("first", expires: utc(2028, 1, 1)))
        r.model.select(fileName: "second.p12", data: Data([1]))
        r.model.importSelected(password: "pw")
        #expect(r.model.certificate?.commonName == "second")
        #expect(r.store.saved?.info.commonName == "second")
    }

    @Test("delete removes the certificate, wipes the bank data, bumps the revision, and is no longer complete")
    func delete() {
        let r = Rig(address: "https://h.example", installed: identity("iphone", expires: utc(2028, 1, 1)))
        let before = r.model.revision
        r.model.removeCertificate()
        #expect(r.store.saved == nil)
        #expect(r.model.certificate == nil)
        #expect(r.counter.wipes == 1)
        #expect(!r.model.isComplete)
        #expect(r.model.revision > before)
        #expect(r.model.notice == nil)
        #expect(r.addresses.text == "https://h.example")
    }

    @Test("a failed delete keeps the certificate on screen and the bank data: nothing is wiped")
    func deleteFails() {
        let r = Rig(address: "https://h.example", installed: identity("iphone", expires: utc(2028, 1, 1)))
        r.store.failDelete = true
        let before = r.model.revision
        r.model.removeCertificate()
        #expect(r.counter.wipes == 0)
        #expect(r.model.certificate?.commonName == "iphone")
        #expect(r.model.notice?.kind == .error)
        #expect(r.model.revision == before)
    }

    @Test("an import with the address already committed still bumps the revision (the summary is rebuilt)")
    func importBumpsRevisionAlone() {
        let r = Rig(.success(identity("iphone", expires: utc(2028, 12, 6))), address: "https://h.example")
        r.model.select(fileName: "iphone.p12", data: Data([1]))
        let before = r.model.revision
        r.model.importSelected(password: "pw")
        #expect(r.model.revision == before + 1)
    }

    @Test("a new address wipes what the old backend gave; the first address, or the same one, wipes nothing")
    func addressChangeWipes() {
        let r = Rig()
        r.model.addressText = "https://a.example"
        r.model.commitAddress()
        #expect(r.counter.backendWipes == 0)
        r.model.commitAddress()
        #expect(r.counter.backendWipes == 0)
        r.model.addressText = "https://b.example"
        r.model.commitAddress()
        #expect(r.counter.backendWipes == 1)
        #expect(r.counter.wipes == 0)  // the wider wipe (account order too) is for the certificate only
    }

    @Test("closing the settings forgets the picked file")
    func clearSelection() {
        let r = Rig()
        r.model.select(fileName: "iphone.p12", data: Data([1]))
        r.model.clearSelection()
        #expect(r.model.selectedFileName == nil)
        r.model.addressText = "https://h.example"
        r.model.importSelected(password: "pw")
        #expect(r.importer.passwords.isEmpty)
    }

    @Test("status of the installed certificate: warning inside 30 days")
    func installedStatus() {
        let r = Rig(address: "https://h.example", installed: identity("iphone", expires: utc(2026, 12, 19)))
        #expect(r.model.certificateStatus == .expiringSoon(daysLeft: 10))
        #expect(r.model.certificateLine == "iphone, valid until Dec 19, 2026")
    }
}

@Suite("Backend address store")
struct UserDefaultsAddressStoreTests {
    @Test("round trip and removal")
    func roundTrip() throws {
        let suite = "agent-setup5-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsAddressStore(defaults: defaults, key: "backendURL")
        #expect(store.load() == nil)
        store.save("https://h.example")
        #expect(defaults.string(forKey: "backendURL") == "https://h.example")
        #expect(store.load() == "https://h.example")
        store.save(nil)
        #expect(store.load() == nil)
    }
}
