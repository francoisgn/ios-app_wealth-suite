import Foundation

/// What the app shows about its client certificate: subject CN and expiry.
/// Read from the DER certificate with a minimal ASN.1 reader (RFC 5280 §4.1), so it runs and is tested on Linux;
/// no signature or chain check here: the backend (Caddy) verifies the certificate against its CA.
public struct CertificateInfo: Equatable, Sendable {
    public enum ParseError: Error, Equatable { case malformed }

    public let commonName: String?
    public let notAfter: Date

    public init(commonName: String?, notAfter: Date) {
        self.commonName = commonName
        self.notAfter = notAfter
    }

    /// Certificate ::= SEQUENCE { tbsCertificate, signatureAlgorithm, signature }
    /// TBSCertificate ::= SEQUENCE { [0] version OPTIONAL, serialNumber, signature, issuer, validity, subject, … }
    public init(der: Data) throws(ParseError) {
        var top = DERReader(Array(der))
        var cert = try top.read(tag: 0x30).children
        var tbs = try cert.read(tag: 0x30).children
        if tbs.peekTag == 0xA0 { _ = try tbs.read(tag: 0xA0) }  // version
        _ = try tbs.read(tag: 0x02)                              // serialNumber
        _ = try tbs.read(tag: 0x30)                              // signature algorithm
        _ = try tbs.read(tag: 0x30)                              // issuer
        var validity = try tbs.read(tag: 0x30).children
        _ = try validity.readTime()                              // notBefore
        let notAfter = try validity.readTime()
        let subject = try tbs.read(tag: 0x30)
        self.init(commonName: try Self.commonName(in: subject.children), notAfter: notAfter)
    }

    /// Name ::= SEQUENCE OF RelativeDistinguishedName (SET OF AttributeTypeAndValue); last CN wins, as displayed.
    private static func commonName(in name: DERReader) throws(ParseError) -> String? {
        var name = name
        var found: String?
        while !name.isAtEnd {
            var rdn = try name.read(tag: 0x31).children
            while !rdn.isAtEnd {
                var atv = try rdn.read(tag: 0x30).children
                let oid = try atv.read(tag: 0x06).value
                let value = try atv.readAny()
                if oid == [0x55, 0x04, 0x03] { found = try decodeString(tag: value.tag, bytes: value.value) }  // 2.5.4.3
            }
        }
        return found
    }

    private static func decodeString(tag: UInt8, bytes: [UInt8]) throws(ParseError) -> String {
        let s: String?
        switch tag {
        case 0x0C, 0x13, 0x16, 0x14: s = String(bytes: bytes, encoding: tag == 0x0C ? .utf8 : .isoLatin1)
        case 0x1E: s = String(bytes: bytes, encoding: .utf16BigEndian)
        default: s = nil
        }
        guard let s else { throw .malformed }
        return s
    }
}

// MARK: - Status

public enum CertificateStatus: Equatable, Sendable {
    case valid
    /// 30 days or less before notAfter; whole days left, rounded down.
    case expiringSoon(daysLeft: Int)
    case expired
}

extension CertificateInfo {
    public static let warningDays = 30

    public func status(at now: Date) -> CertificateStatus {
        let remaining = notAfter.timeIntervalSince(now)
        if remaining <= 0 { return .expired }
        let days = Int((remaining / 86_400).rounded(.down))
        return days <= Self.warningDays ? .expiringSoon(daysLeft: days) : .valid
    }
}

// MARK: - Minimal DER reader (definite lengths only, which DER requires)

struct DERReader {
    struct Element { let tag: UInt8; let value: [UInt8]; var children: DERReader { DERReader(value) } }

    private let bytes: [UInt8]
    private var index = 0
    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { index >= bytes.count }
    var peekTag: UInt8? { isAtEnd ? nil : bytes[index] }

    mutating func readAny() throws(CertificateInfo.ParseError) -> Element {
        guard index < bytes.count else { throw .malformed }
        let tag = bytes[index]
        index += 1
        guard index < bytes.count else { throw .malformed }
        var length = Int(bytes[index])
        index += 1
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard (1...4).contains(count), index + count <= bytes.count else { throw .malformed }
            length = 0
            for _ in 0..<count { length = length << 8 | Int(bytes[index]); index += 1 }
        }
        guard length <= bytes.count - index else { throw .malformed }
        let value = Array(bytes[index..<index + length])
        index += length
        return Element(tag: tag, value: value)
    }

    mutating func read(tag: UInt8) throws(CertificateInfo.ParseError) -> Element {
        let e = try readAny()
        guard e.tag == tag else { throw .malformed }
        return e
    }

    /// UTCTime (YYMMDDHHMMSSZ, YY < 50 → 20YY, RFC 5280 §4.1.2.5.1) or GeneralizedTime (YYYYMMDDHHMMSSZ).
    mutating func readTime() throws(CertificateInfo.ParseError) -> Date {
        let e = try readAny()
        guard let text = String(bytes: e.value, encoding: .ascii), text.hasSuffix("Z") else { throw .malformed }
        let digits = Array(text.dropLast())
        guard digits.allSatisfy(\.isNumber) else { throw .malformed }
        func num(_ r: Range<Int>) -> Int { Int(String(digits[r]))! }
        var c = DateComponents()
        switch (e.tag, digits.count) {
        case (0x17, 12):
            let yy = num(0..<2)
            c.year = yy < 50 ? 2000 + yy : 1900 + yy
            (c.month, c.day, c.hour, c.minute, c.second) = (num(2..<4), num(4..<6), num(6..<8), num(8..<10), num(10..<12))
        case (0x18, 14):
            c.year = num(0..<4)
            (c.month, c.day, c.hour, c.minute, c.second) = (num(4..<6), num(6..<8), num(8..<10), num(10..<12), num(12..<14))
        default:
            throw .malformed
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: c) else { throw .malformed }
        return date
    }
}
