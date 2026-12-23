import Foundation

// Classification of what the user holds (#25): every account sits in a tax envelope, every position in an asset
// class. Both have a default computed from the Powens data and can be overridden by the user
// (`ClassificationOverrides`). The raw values are persisted on the phone and used by other features (#26): a case
// can be added, never renamed or removed.

/// Tax envelope of an account.
public enum Envelope: String, Codable, CaseIterable, Sendable {
    /// Day-to-day money, out of savings and investments.
    case current
    case passbookSavings
    case pea
    /// Securities account ("compte-titres ordinaire", CTO).
    case securitiesAccount
    /// Life insurance and capitalisation contracts.
    case lifeInsurance
    /// Retirement and employee savings.
    case retirement
    case realEstate
    case crowdlending
    case debts
    /// Unknown or new Powens type: the user decides.
    case toClassify

    /// Envelope of each Powens account type (`type` of `/api/accounts`), as decided in issue #25. The type names are
    /// the `name` values of https://docs.powens.com/api-reference/products/data-aggregation/bank-account-types
    /// (read 2026-12-08). `joint` (deprecated there) is not in the issue's table: like any type missing here, it
    /// is to classify.
    static let powensTypes: [String: Envelope] = [
        "checking": .current, "card": .current,
        "livret_a": .passbookSavings, "livret_b": .passbookSavings, "ldds": .passbookSavings,
        "cel": .passbookSavings, "pel": .passbookSavings, "csl": .passbookSavings, "savings": .passbookSavings,
        "cat": .passbookSavings, "deposit": .passbookSavings,
        "pea": .pea,
        "market": .securitiesAccount,
        "lifeinsurance": .lifeInsurance, "capitalisation": .lifeInsurance,
        "per": .retirement, "perp": .retirement, "perco": .retirement, "pee": .retirement, "madelin": .retirement,
        "article83": .retirement, "rsp": .retirement,
        "real_estate": .realEstate,
        "crowdlending": .crowdlending,
        "loan": .debts, "consumercredit": .debts, "revolvingcredit": .debts,
        "unknown": .toClassify,
    ]

    /// Default envelope of an account from its Powens type. Missing, empty or unknown type: to classify.
    public init(powensType: String?) {
        let key = (powensType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self = Self.powensTypes[key] ?? .toClassify
    }

    /// Asset class of what the envelope holds when the position itself says nothing, and of an account without
    /// positions. Only where the envelope leaves no doubt (issue #25); nil elsewhere: to classify.
    public var defaultAssetClass: AssetClass? {
        switch self {
        case .passbookSavings: .cash
        case .realEstate: .realEstate
        case .current, .pea, .securitiesAccount, .lifeInsurance, .retirement, .crowdlending, .debts, .toClassify: nil
        }
    }

    /// Whether the envelope is part of "savings and investments": everything but current accounts and debts. The
    /// allocation of the investments screen and the global return of #26 cover these envelopes.
    public var isSavingsOrInvestment: Bool {
        switch self {
        case .current, .debts: false
        case .passbookSavings, .pea, .securitiesAccount, .lifeInsurance, .retirement, .realEstate, .crowdlending,
            .toClassify:
            true
        }
    }

    /// Whether it holds investments, as the "Investments" group of the accounts (`AccountGroup`): left out of the
    /// spending figures by default (`docs/DECISIONS.md` › spending.accounts). Passbook savings are not, and an account
    /// to classify is not either: nothing disappears without a known reason.
    public var isInvestment: Bool {
        switch self {
        case .pea, .securitiesAccount, .lifeInsurance, .retirement, .realEstate, .crowdlending: true
        case .current, .passbookSavings, .debts, .toClassify: false
        }
    }

    public var title: String {
        switch self {
        case .current: "Current accounts"
        case .passbookSavings: "Passbook savings"
        case .pea: "PEA"
        case .securitiesAccount: "Securities account (CTO)"
        case .lifeInsurance: "Life insurance and capitalisation"
        case .retirement: "Retirement and employee savings"
        case .realEstate: "Real estate"
        case .crowdlending: "Crowdlending"
        case .debts: "Debts"
        case .toClassify: "To classify"
        }
    }
}

/// Asset class of a position (or of an account without positions).
public enum AssetClass: String, Codable, CaseIterable, Sendable {
    case equities
    case bonds
    /// Capital-guaranteed fund of a life-insurance contract ("fonds en euros").
    case euroFund
    /// SCPI, OPCI and other real-estate funds.
    case realEstate
    case moneyMarket
    case cash
    case crypto
    /// The user's choice for what fits nowhere else; never a default.
    case other
    /// No usable information: the user decides.
    case toClassify

    /// Asset class from the free text Powens gives for a position (`details.asset_category`, "Asset category of the
    /// stock (Actions, Obligations…)", https://docs.powens.com/api-reference/products/wealth-aggregation/investments,
    /// read 2026-12-08; Powens publishes no list of values).
    /// - Returns: nil when there is no category at all (the caller falls back to the envelope), `.toClassify` when
    ///   there is one and no rule of `categoryRules` matches.
    public init?(category: String?) {
        let words = Self.words(category ?? "")
        guard !words.isEmpty else { return nil }
        self = Self.categoryRules.first { $0.matches(words) }?.assetClass ?? .toClassify
    }

    public var title: String {
        switch self {
        case .equities: "Equities"
        case .bonds: "Bonds"
        case .euroFund: "Euro fund"
        case .realEstate: "Real estate"
        case .moneyMarket: "Money market"
        case .cash: "Cash"
        case .crypto: "Crypto"
        case .other: "Other"
        case .toClassify: "To classify"
        }
    }

    /// One row of the matching table: the class, and the alternatives that select it. An alternative is a list of
    /// terms that must all be found among the words of the category.
    struct CategoryRule: Sendable {
        enum Term: Sendable {
            /// The whole word.
            case word(String)
            /// The beginning of a word (a stem: "obligat" finds "obligations" and "obligataire").
            case stem(String)
            /// These whole words, one after the other ("fonds", "en", "euros").
            case phrase([String])

            func matches(_ words: [String]) -> Bool {
                switch self {
                case .word(let text): words.contains(text)
                case .stem(let text): words.contains { $0.hasPrefix(text) }
                case .phrase(let phrase):
                    phrase.count <= words.count
                        && (0...(words.count - phrase.count)).contains { start in
                            Array(words[start..<(start + phrase.count)]) == phrase
                        }
                }
            }
        }

        let assetClass: AssetClass
        let anyOf: [[Term]]

        func matches(_ words: [String]) -> Bool {
            anyOf.contains { terms in terms.allSatisfy { $0.matches(words) } }
        }
    }

    /// The matching table, French and English, first match wins. The order is the precedence: a rule sits above the
    /// more generic words its labels may contain (a euro fund is "invested in bonds", an SCPI has "parts et
    /// actions", listed real estate is sold as "actions immobilières"). A euro fund is recognised by the phrase
    /// only ("fonds en euros", "euro fund"): "euro" elsewhere in a fund's name ("fonds actions zone euro") is a
    /// currency or a region, not a capital guarantee. A "fonds eurocroissance" (or "euro-croissance") is not a euro
    /// fund either: its capital is guaranteed at the term only ("une garantie à l'échéance exprimée en euros", Code
    /// des assurances, art. L134-1, https://www.legifrance.gouv.fr/codes/article_lc/LEGIARTI000038611220), and no
    /// class of this app describes it, so the first rule leaves it to classify. These are the app's own rules, written
    /// against the two examples Powens gives; a real value that lands in "to classify" is a row to add here.
    /// Terms are compared with the words of the category in lower case, without diacritics.
    static let categoryRules: [CategoryRule] = [
        CategoryRule(
            assetClass: .toClassify,
            anyOf: [
                [.stem("eurocroissance")], [.phrase(["euro", "croissance"])], [.phrase(["euros", "croissance"])],
            ]),
        CategoryRule(
            assetClass: .euroFund,
            anyOf: ["fonds", "fond", "support", "supports"].flatMap { noun -> [[CategoryRule.Term]] in
                ["euro", "euros"].flatMap { euro in [[.phrase([noun, euro])], [.phrase([noun, "en", euro])]] }
            } + [
                [.phrase(["euro", "fund"])], [.phrase(["euro", "funds"])], [.phrase(["euros", "fund"])],
                [.phrase(["euros", "funds"])],
            ]),
        CategoryRule(
            assetClass: .moneyMarket,
            anyOf: [[.stem("monetaire")], [.word("money"), .word("market")]]),
        CategoryRule(
            assetClass: .realEstate,
            anyOf: [
                [.word("scpi")], [.word("opci")], [.word("sci")], [.stem("immobili")],
                [.word("real"), .word("estate")], [.word("pierre"), .word("papier")],
            ]),
        CategoryRule(
            assetClass: .bonds,
            anyOf: [[.stem("obligat")], [.word("bond")], [.word("bonds")], [.word("fixed"), .word("income")]]),
        CategoryRule(
            assetClass: .equities,
            anyOf: [
                [.word("action")], [.word("actions")], [.word("equity")], [.word("equities")], [.word("stock")],
                [.word("stocks")], [.word("share")], [.word("shares")],
            ]),
        CategoryRule(assetClass: .crypto, anyOf: [[.stem("crypto")], [.word("bitcoin")]]),
        CategoryRule(
            assetClass: .cash,
            anyOf: [[.word("cash")], [.stem("liquidit")], [.word("espece")], [.word("especes")]]),
    ]

    /// The words of a free text: lower case, diacritics removed, cut at anything that is not a letter or a digit.
    static func words(_ text: String) -> [String] {
        let folded = String(
            text.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars.filter {
                $0.properties.generalCategory != .nonspacingMark
            })
        return folded.split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }
}
