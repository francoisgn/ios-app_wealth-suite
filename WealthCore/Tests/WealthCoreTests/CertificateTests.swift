import Foundation
import Testing

@testable import WealthCore

private func der(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "der", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func utc(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Date {
    var c = DateComponents()
    (c.year, c.month, c.day, c.hour, c.minute, c.second) = (y, mo, d, h, mi, s)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    return cal.date(from: c)!
}

@Suite("X.509 summary")
struct X509Tests {
    @Test("UTCTime certificate: CN and notAfter")
    func utcTime() throws {
        let info = try CertificateInfo(der: der("cert-utctime"))
        #expect(info.commonName == "test-device")
        #expect(info.notAfter == utc(2028, 12, 6, 13, 4, 14))
    }

    @Test("GeneralizedTime certificate, CN after other attributes")
    func generalizedTime() throws {
        let info = try CertificateInfo(der: der("cert-generalizedtime"))
        #expect(info.commonName == "far-device")
        #expect(info.notAfter == utc(2052, 12, 10, 13, 4, 14))
    }

    @Test("subject without CN")
    func noCommonName() throws {
        #expect(try CertificateInfo(der: der("cert-no-cn")).commonName == nil)
    }

    @Test("garbage and truncated input are rejected, never crash")
    func malformed() throws {
        #expect(throws: CertificateInfo.ParseError.self) { try CertificateInfo(der: Data([0x30, 0x82, 0xFF])) }
        let full = try der("cert-utctime")
        for n in [0, 1, 10, full.count / 2, full.count - 1] {
            #expect(throws: CertificateInfo.ParseError.self) { try CertificateInfo(der: full.prefix(n)) }
        }
    }
}

@Suite("Certificate status")
struct StatusTests {
    let info = CertificateInfo(commonName: "iphone", notAfter: utc(2027, 1, 31))

    @Test("valid when more than 30 days remain")
    func valid() { #expect(info.status(at: utc(2026, 12, 31)) == .valid) }

    @Test("30 whole days left (rounded down) is already expiring soon")
    func roundingDown() { #expect(info.status(at: utc(2026, 12, 31, 1)) == .expiringSoon(daysLeft: 30)) }

    @Test("expiring soon at 30 days or less, with the days left")
    func expiringSoon() {
        #expect(info.status(at: utc(2027, 1, 1)) == .expiringSoon(daysLeft: 30))
        #expect(info.status(at: utc(2027, 1, 30, 12)) == .expiringSoon(daysLeft: 0))
    }

    @Test("expired at and after notAfter")
    func expired() {
        #expect(info.status(at: utc(2027, 1, 31)) == .expired)
        #expect(info.status(at: utc(2028, 1, 1)) == .expired)
    }
}

// MARK: - Manager over fakes

private final class FakeImporter: PKCS12Importer, @unchecked Sendable {
    var result: Result<ImportedIdentity, CertificateImportError>
    init(_ result: Result<ImportedIdentity, CertificateImportError>) { self.result = result }
    func importIdentity(pkcs12: Data, password: String) throws(CertificateImportError) -> ImportedIdentity {
        try result.get()
    }
}

private final class FakeStore: IdentityStore, @unchecked Sendable {
    var saved: ImportedIdentity?
    var calls: [String] = []
    var failSaveFor: String?
    var loadReturnsNil = false
    func save(_ identity: ImportedIdentity) throws(CertificateImportError) {
        calls.append("save")
        if identity.info.commonName == failSaveFor { throw .storeFailed }
        saved = identity
    }
    func load() -> ImportedIdentity? { loadReturnsNil ? nil : saved }
    func delete() throws(CertificateImportError) {
        calls.append("delete")
        saved = nil
    }
}

@Suite("Client certificate manager")
struct ManagerTests {
    let now = utc(2026, 12, 7)
    func identity(_ cn: String, expires: Date) -> ImportedIdentity {
        ImportedIdentity(info: CertificateInfo(commonName: cn, notAfter: expires))
    }

    @Test("a good import is stored and reported with its status")
    func importOK() throws {
        let store = FakeStore()
        let m = ClientCertificateManager(
            importer: FakeImporter(.success(identity("iphone", expires: utc(2028, 12, 1)))),
            store: store, now: { now })
        let r = try m.importCertificate(Data([1]), password: "pw")
        #expect(r.info.commonName == "iphone")
        #expect(r.status == .valid)
        #expect(store.saved?.info.commonName == "iphone")
    }

    @Test(
        "importer errors are passed through and nothing is stored",
        arguments: [
            CertificateImportError.wrongPassword, .notPKCS12, .noIdentity,
        ])
    func importErrors(_ error: CertificateImportError) {
        let store = FakeStore()
        let m = ClientCertificateManager(importer: FakeImporter(.failure(error)), store: store, now: { now })
        #expect(throws: error) { try m.importCertificate(Data([1]), password: "pw") }
        #expect(store.calls.isEmpty)
    }

    @Test("an already expired certificate is refused, nothing stored")
    func expiredRefused() {
        let store = FakeStore()
        let m = ClientCertificateManager(
            importer: FakeImporter(.success(identity("old", expires: utc(2026, 1, 1)))),
            store: store, now: { now })
        #expect(throws: CertificateImportError.expired(notAfter: utc(2026, 1, 1))) {
            try m.importCertificate(Data([1]), password: "pw")
        }
        #expect(store.calls.isEmpty)
    }

    @Test("an expiring certificate is stored with a warning status")
    func expiringStored() throws {
        let store = FakeStore()
        let m = ClientCertificateManager(
            importer: FakeImporter(.success(identity("soon", expires: utc(2026, 12, 17)))),
            store: store, now: { now })
        #expect(try m.importCertificate(Data([1]), password: "pw").status == .expiringSoon(daysLeft: 10))
        #expect(store.saved != nil)
    }

    @Test("re-import replaces the previous identity (delete then save)")
    func reimport() throws {
        let store = FakeStore()
        store.saved = identity("first", expires: utc(2028, 1, 1))
        let m = ClientCertificateManager(
            importer: FakeImporter(.success(identity("second", expires: utc(2028, 1, 1)))),
            store: store, now: { now })
        _ = try m.importCertificate(Data([1]), password: "pw")
        #expect(store.calls == ["delete", "save"])
        #expect(store.saved?.info.commonName == "second")
    }

    @Test("a failed save restores the previous identity and reports the failure")
    func failedSaveRestores() {
        let store = FakeStore()
        store.saved = identity("first", expires: utc(2028, 1, 1))
        store.failSaveFor = "second"
        let m = ClientCertificateManager(
            importer: FakeImporter(.success(identity("second", expires: utc(2028, 1, 1)))),
            store: store, now: { now })
        #expect(throws: CertificateImportError.storeFailed) { try m.importCertificate(Data([1]), password: "pw") }
        #expect(store.saved?.info.commonName == "first")
        #expect(store.calls == ["delete", "save", "save"])
    }

    @Test("the store is cleared even when the previous identity cannot be read (orphan, locked)")
    func deleteEvenWhenUnreadable() throws {
        let store = FakeStore()
        store.loadReturnsNil = true
        let m = ClientCertificateManager(
            importer: FakeImporter(.success(identity("new", expires: utc(2028, 1, 1)))),
            store: store, now: { now })
        _ = try m.importCertificate(Data([1]), password: "pw")
        #expect(store.calls == ["delete", "save"])
    }

    @Test("current() and remove()")
    func currentAndRemove() throws {
        let store = FakeStore()
        store.saved = identity("iphone", expires: utc(2028, 1, 1))
        let m = ClientCertificateManager(importer: FakeImporter(.failure(.noIdentity)), store: store, now: { now })
        #expect(m.current()?.info.commonName == "iphone")
        try m.remove()
        #expect(m.current() == nil)
    }
}

// MARK: - DER details, on hand-built structures

private func tlv(_ tag: UInt8, _ value: [UInt8]) -> [UInt8] {
    precondition(value.count < 128)
    return [tag, UInt8(value.count)] + value
}
private func cnName(_ values: [(UInt8, [UInt8])]) -> DERReader {
    let rdns = values.flatMap { tag, bytes in tlv(0x31, tlv(0x30, tlv(0x06, [0x55, 0x04, 0x03]) + tlv(tag, bytes))) }
    return DERReader(rdns)
}
private func time(_ tag: UInt8, _ text: String) throws(CertificateInfo.ParseError) -> Date {
    var r = DERReader(tlv(tag, Array(text.utf8)))
    return try r.readTime()
}

@Suite("DER details")
struct DERDetailTests {
    @Test("CN string types: UTF8, Printable, Latin-1 Teletex, BMP, Universal")
    func stringTypes() {
        #expect(CertificateInfo.subjectCommonName(in: cnName([(0x0C, Array("élan".utf8))])) == "élan")
        #expect(CertificateInfo.subjectCommonName(in: cnName([(0x13, Array("iphone".utf8))])) == "iphone")
        #expect(CertificateInfo.subjectCommonName(in: cnName([(0x14, [0xE9])])) == "é")
        #expect(CertificateInfo.subjectCommonName(in: cnName([(0x1E, [0x00, 0x41, 0x00, 0xE9])])) == "Aé")
        #expect(CertificateInfo.subjectCommonName(in: cnName([(0x1C, [0, 0, 0, 0x41])])) == "A")
    }

    @Test("an undecodable CN gives no name, never a failure: CN is display-only")
    func undecodable() {
        #expect(CertificateInfo.subjectCommonName(in: cnName([(0x0C, [0xFF, 0xFE])])) == nil)
        #expect(CertificateInfo.subjectCommonName(in: cnName([(0x1E, [0x00, 0x41, 0x00])])) == nil)
        #expect(CertificateInfo.subjectCommonName(in: cnName([(0x04, [0x41])])) == nil)
    }

    @Test("the last CN wins, as most tools display it")
    func lastWins() {
        #expect(
            CertificateInfo.subjectCommonName(in: cnName([(0x0C, Array("a".utf8)), (0x0C, Array("b".utf8))])) == "b")
    }

    @Test("UTCTime century: 49 → 2049, 50 → 1950 (RFC 5280 §4.1.2.5.1)")
    func century() throws {
        let cal = {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: "UTC")!
            return c
        }()
        #expect(cal.component(.year, from: try time(0x17, "491231235959Z")) == 2049)
        #expect(cal.component(.year, from: try time(0x17, "500101000000Z")) == 1950)
    }

    @Test(
        "times without Z, impossible dates and wrong lengths are rejected",
        arguments: [
            (UInt8(0x17), "281206130414"), (0x17, "281332256161Z"), (0x17, "280230000000Z"), (0x18, "20521210130414"),
            (0x18, "20520230000000Z"), (0x17, "2812061304Z"), (0x18, "2052121013041Z"),
        ])
    func rejected(_ tag: UInt8, _ text: String) {
        #expect(throws: CertificateInfo.ParseError.self) { try time(tag, text) }
    }
}
