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
        _ = try tbs.read(tag: 0x02)  // serialNumber
        _ = try tbs.read(tag: 0x30)  // signature algorithm
        _ = try tbs.read(tag: 0x30)  // issuer
        var validity = try tbs.read(tag: 0x30).children
        _ = try validity.readTime()  // notBefore
        let notAfter = try validity.readTime()
        let subject = try tbs.read(tag: 0x30)
        try Self.checkName(subject.children)
        self.init(commonName: Self.subjectCommonName(in: subject.children), notAfter: notAfter)
    }

    /// The subject must be a well-formed Name even though only its CN is read.
    private static func checkName(_ name: DERReader) throws(ParseError) {
        var name = name
        while !name.isAtEnd {
            var rdn = try name.read(tag: 0x31).children
            while !rdn.isAtEnd {
                var atv = try rdn.read(tag: 0x30).children
                _ = try atv.read(tag: 0x06)
                _ = try atv.readAny()
            }
        }
    }

    /// Name ::= SEQUENCE OF RelativeDistinguishedName (SET OF AttributeTypeAndValue); the last CN wins, as most
    /// tools display it. Display-only: a CN that cannot be decoded gives nil, it never rejects the certificate.
    static func subjectCommonName(in name: DERReader) -> String? {
        var name = name
        var found: String?
        while !name.isAtEnd {
            guard var rdn = try? name.read(tag: 0x31).children else { return found }
            while !rdn.isAtEnd {
                guard var atv = try? rdn.read(tag: 0x30).children,
                    let oid = try? atv.read(tag: 0x06).value, let value = try? atv.readAny()
                else { return found }
                if oid == [0x55, 0x04, 0x03] { found = decodeString(tag: value.tag, bytes: value.value) }  // 2.5.4.3
            }
        }
        return found
    }

    /// X.520 DirectoryString types. UTF8String; PrintableString, IA5String and TeletexString read as Latin-1 (a
    /// superset of their characters); BMPString UTF-16BE; UniversalString UTF-32BE. Anything else: nil.
    static func decodeString(tag: UInt8, bytes: [UInt8]) -> String? {
        switch tag {
        case 0x0C: return String(validating: bytes, as: UTF8.self)
        case 0x13, 0x16, 0x14: return String(bytes: bytes, encoding: .isoLatin1)
        case 0x1E: return bytes.count % 2 == 0 ? String(bytes: bytes, encoding: .utf16BigEndian) : nil
        case 0x1C: return bytes.count % 4 == 0 ? String(bytes: bytes, encoding: .utf32BigEndian) : nil
        default: return nil
        }
    }
}

// MARK: - Status

public enum CertificateStatus: Equatable, Sendable {
    case valid
    /// At most 30 whole days left before notAfter (remaining time rounded down to whole days).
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
    struct Element {
        let tag: UInt8
        let value: [UInt8]
        var children: DERReader { DERReader(value) }
    }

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
            for _ in 0..<count {
                length = length << 8 | Int(bytes[index])
                index += 1
            }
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
            (c.month, c.day, c.hour, c.minute, c.second) = (
                num(2..<4), num(4..<6), num(6..<8), num(8..<10), num(10..<12)
            )
        case (0x18, 14):
            c.year = num(0..<4)
            (c.month, c.day, c.hour, c.minute, c.second) = (
                num(4..<6), num(6..<8), num(8..<10), num(10..<12), num(12..<14)
            )
        default:
            throw .malformed
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // Calendar normalises impossible values (Feb 30 → Mar 1): reject anything that does not round-trip.
        guard let date = calendar.date(from: c) else { throw .malformed }
        let back = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard back.year == c.year, back.month == c.month, back.day == c.day, back.hour == c.hour,
            back.minute == c.minute, back.second == c.second
        else { throw .malformed }
        return date
    }
}
