import Foundation

/// An asset or a liability the banks do not see (home, car, private loan, mortgage), entered on the phone: the
/// `manual.data` value of `POST /api/edits`, always written whole (ios-app_wealth-suite_backend README, row
/// `POST /api/edits`: `{type, label, currency, value, owner, share, as_of, mortgage?}`).
public struct ManualItem: Codable, Equatable, Sendable {
    /// Which side of the net worth it counts on.
    /// A value a later backend adds decodes as `unknown` (kept as sent) instead of failing the whole list; such an
    /// item is reported by `problems` and never counted as a liability.
    public enum Kind: Codable, Equatable, Sendable {
        case asset, liability
        case unknown(String)

        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self =
                switch raw {
                case "asset": .asset
                case "liability": .liability
                default: .unknown(raw)
                }
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .asset: try c.encode("asset")
            case .liability: try c.encode("liability")
            case .unknown(let raw): try c.encode(raw)
            }
        }
    }

    /// Whose it is; `share` is the user's part in percent.
    /// A value a later backend adds decodes as `unknown`, like `Kind`.
    public enum Owner: Codable, Equatable, Sendable {
        case me, partner, joint
        case unknown(String)

        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self =
                switch raw {
                case "me": .me
                case "partner": .partner
                case "joint": .joint
                default: .unknown(raw)
                }
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .me: try c.encode("me")
            case .partner: try c.encode("partner")
            case .joint: try c.encode("joint")
            case .unknown(let raw): try c.encode(raw)
            }
        }
    }

    public var type: Kind
    public var label: String
    /// ISO 4217 code, three capitals.
    public var currency: String
    /// What it is worth, or what is owed, on `asOf`; never negative, a liability is positive too.
    public var value: Decimal
    public var owner: Owner
    /// The user's part in percent: 100 for `me`, 0 for `partner`, strictly between for `joint`.
    public var share: Decimal
    /// The day `value` was true.
    public var asOf: LocalDay
    /// Only on a liability: lets the phone estimate the capital left between two values.
    public var mortgage: Mortgage?

    enum CodingKeys: String, CodingKey {
        case type, label, currency, value, owner, share, mortgage
        case asOf = "as_of"
    }

    public init(
        type: Kind, label: String, currency: String, value: Decimal, owner: Owner, share: Decimal, asOf: LocalDay,
        mortgage: Mortgage? = nil
    ) {
        self.type = type
        self.label = label
        self.currency = currency
        self.value = value
        self.owner = owner
        self.share = share
        self.asOf = asOf
        self.mortgage = mortgage
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(Kind.self, forKey: .type)
        label = try c.decode(String.self, forKey: .label)
        currency = try c.decode(String.self, forKey: .currency)
        value = try c.decode(Decimal.self, forKey: .value)
        owner = try c.decode(Owner.self, forKey: .owner)
        share = try c.decode(Decimal.self, forKey: .share)
        asOf = try c.decodeDay(forKey: .asOf)
        mortgage = try c.decodeIfPresent(Mortgage.self, forKey: .mortgage)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encode(label, forKey: .label)
        try c.encode(currency, forKey: .currency)
        try c.encode(value, forKey: .value)
        try c.encode(owner, forKey: .owner)
        try c.encode(share, forKey: .share)
        try c.encode(asOf.description, forKey: .asOf)
        // absent, never null: the backend refuses a mortgage that is not an object
        try c.encodeIfPresent(mortgage, forKey: .mortgage)
    }

    /// What the form must get fixed before the item is sent: the backend refuses the same items
    /// (`store.py` › `_manual_data`), and a refused edit is reverted on the phone.
    public enum Problem: Equatable, Sendable {
        /// A kind this app does not know (`Kind.unknown`).
        case type
        /// An owner this app does not know (`Owner.unknown`).
        case owner
        /// Not 1 to 100 characters, or nothing visible in it.
        case label
        /// Not three capitals A to Z.
        case currency
        /// Not a number from 0 to `ManualItem.maxAmount`.
        case value
        /// More than one day after the UTC day.
        case asOfInFuture
        /// Not a number from 0 to 100.
        case share
        /// Not 100 for `me`, 0 for `partner`, strictly between for `joint`.
        case shareDoesNotMatchOwner
        /// A mortgage on an asset.
        case mortgageOnAsset
        /// Not a number from 0 to 100.
        case mortgageRate
        /// Not above 0, or above `ManualItem.maxAmount`.
        case mortgagePayment
        /// The mortgage ends on or before `asOf`.
        case mortgageEndNotAfterAsOf
    }

    /// The largest amount the backend takes (`store.py` › `MAX_AMOUNT`).
    public static let maxAmount = Decimal(sign: .plus, exponent: 12, significand: 1)

    /// Longest label, in Unicode code points as the backend counts them.
    public static let maxLabelLength = 100

    /// Every rule of the backend the item breaks, in the order of the form; empty when it can be sent.
    /// - Parameter todayUTC: the current day in UTC, the backend's clock: `asOf` may be one day ahead of it (a user
    ///   east of UTC just after midnight).
    public func problems(todayUTC: LocalDay) -> [Problem] {
        var found: [Problem] = []
        if case .unknown = type { found.append(.type) }
        if case .unknown = owner { found.append(.owner) }
        if label.unicodeScalars.count > Self.maxLabelLength || !Self.isVisibleLabel(label) { found.append(.label) }
        if !Self.isCurrencyCode(currency) { found.append(.currency) }
        if !Self.isWithin(value, 0, Self.maxAmount) { found.append(.value) }
        if asOf > todayUTC.adding(days: 1) { found.append(.asOfInFuture) }
        if !Self.isWithin(share, 0, 100) {
            found.append(.share)
        } else {
            let matches =
                switch owner {
                case .me: share == 100
                case .partner: share == 0
                case .joint: share > 0 && share < 100
                case .unknown: true  // reported once, as `.owner`
                }
            if !matches { found.append(.shareDoesNotMatchOwner) }
        }
        if let mortgage {
            if type != .liability { found.append(.mortgageOnAsset) }
            if !Self.isWithin(mortgage.rate, 0, 100) { found.append(.mortgageRate) }
            if !Self.isWithin(mortgage.monthlyPayment, 0, Self.maxAmount) || mortgage.monthlyPayment == 0 {
                found.append(.mortgagePayment)
            }
            if mortgage.endDate <= asOf { found.append(.mortgageEndNotAfterAsOf) }
        }
        return found
    }

    /// True when `asOf` is more than 12 months before `today`: the value is still counted, with a "to update" badge.
    public func isToUpdate(today: LocalDay) -> Bool {
        asOf < today.adding(months: -12)
    }

    /// The value to count on `day`: for a liability with a mortgage, the capital left after the monthly payments
    /// since `asOf` (`Mortgage.remainingCapital`); otherwise `value`.
    public func estimatedValue(on day: LocalDay) -> Decimal {
        guard type == .liability, let mortgage else { return value }
        return mortgage.remainingCapital(from: value, asOf: asOf, on: day)
    }

    /// Something in it can be seen (`store.py` › `_label_ok`, without its length).
    static func isVisibleLabel(_ label: String) -> Bool { label.unicodeScalars.contains(where: isVisible) }

    /// Three capitals A to Z (`store.py` › `CURRENCY_RE`).
    static func isCurrencyCode(_ code: String) -> Bool {
        let bytes = Array(code.utf8)
        return bytes.count == 3 && bytes.allSatisfy((UInt8(ascii: "A")...UInt8(ascii: "Z")).contains)
    }

    static func isWithin(_ number: Decimal, _ low: Decimal, _ high: Decimal) -> Bool {
        !number.isNaN && number >= low && number <= high
    }

    /// Not a separator (Z*) nor a control, format, private-use or unassigned character (C*), as the backend's
    /// `_label_ok` reads Unicode categories.
    private static func isVisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format, .surrogate, .privateUse,
            .unassigned:
            false
        default: true
        }
    }
}

/// The terms of a constant-payment loan, as the user reads them on the loan offer.
public struct Mortgage: Codable, Equatable, Sendable {
    /// Nominal rate in percent per year (1.35 for 1.35 %; operator decision of 2026-12-09, the backend README does not
    /// state the unit yet); one twelfth of it applies each month.
    public var rate: Decimal
    /// Paid each month, interest and capital together.
    public var monthlyPayment: Decimal
    /// The day the loan is repaid: nothing is owed from then on.
    public var endDate: LocalDay

    enum CodingKeys: String, CodingKey {
        case rate
        case monthlyPayment = "monthly_payment"
        case endDate = "end_date"
    }

    public init(rate: Decimal, monthlyPayment: Decimal, endDate: LocalDay) {
        self.rate = rate
        self.monthlyPayment = monthlyPayment
        self.endDate = endDate
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rate = try c.decode(Decimal.self, forKey: .rate)
        monthlyPayment = try c.decode(Decimal.self, forKey: .monthlyPayment)
        endDate = try c.decodeDay(forKey: .endDate)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rate, forKey: .rate)
        try c.encode(monthlyPayment, forKey: .monthlyPayment)
        try c.encode(endDate.description, forKey: .endDate)
    }

    /// The capital left on `day`, estimated from the capital `value` known on `asOf`, rounded to 2 decimals.
    ///
    /// Constant-payment (annuity) schedule: each month the interest of the month, `rate / 12` of what is left, is
    /// added and the payment taken off, B(k+1) = B(k) × (1 + i) − c, which sums to the usual closed form
    /// B(n) = P(1 + i)^n − c((1 + i)^n − 1) / i (the standard annuity formulas; see Wikipedia, "Amortization
    /// calculator", https://en.wikipedia.org/wiki/Amortization_calculator). The tests check the recurrence against
    /// that closed form and against an independent computation: 733.76 a month repays 100,000 at 8 % over 30 years,
    /// with 99,932.91 left after month 1 and 99,865.37 after month 2. NOT YET CHECKED against a published amortisation
    /// table: no page of one could be opened from the build session (search results only), so that point of the
    /// definition of done of #40 stays open.
    ///
    /// One payment is counted at each monthly date after `asOf` (same day number, the last day of a shorter month).
    /// An estimate, not the bank's table: interest is not rounded month by month, insurance and fees are ignored.
    /// - From `endDate` on: 0. Never negative, never above `value` (a payment that does not cover the interest
    ///   would make the formula grow: the value is kept until the user updates it).
    /// - Terms the backend would refuse (rate outside 0...100, payment not above 0, negative value): `value` as is.
    public func remainingCapital(from value: Decimal, asOf: LocalDay, on day: LocalDay) -> Decimal {
        guard ManualItem.isWithin(rate, 0, 100), !monthlyPayment.isNaN, monthlyPayment > 0, !value.isNaN, value >= 0
        else { return value }
        if day >= endDate { return 0 }
        let months = Self.monthlyDates(from: asOf, through: day)
        guard months > 0 else { return value }
        let monthlyRate = rate / 1200
        var left = value
        if monthlyRate == 0 {
            left -= monthlyPayment * Decimal(months)
        } else {
            guard monthlyPayment > value * monthlyRate else { return value }
            // what is left shrinks faster every month, so the loop ends at 0 well before `months` on a long gap
            for _ in 0..<months {
                left = left * (1 + monthlyRate) - monthlyPayment
                if left <= 0 { break }
            }
        }
        guard left > 0 else { return 0 }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &left, 2, .plain)
        return rounded
    }

    /// Number of monthly dates of `start` (start + 1 month, + 2 months, …) that are on or before `day`.
    static func monthlyDates(from start: LocalDay, through day: LocalDay) -> Int {
        guard day > start else { return 0 }
        var months = (day.year - start.year) * 12 + day.month - start.month
        if start.adding(months: months) > day { months -= 1 }
        return max(months, 0)
    }
}

extension KeyedDecodingContainer {
    /// A `YYYY-MM-DD` day of the backend; anything else is a decoding error.
    fileprivate func decodeDay(forKey key: Key) throws -> LocalDay {
        let text = try decode(String.self, forKey: key)
        guard let day = LocalDay(iso: text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "not a calendar day")
        }
        return day
    }
}
