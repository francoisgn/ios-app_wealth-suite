import Foundation
import Testing

@testable import WealthCore

private struct List: Decodable { let accounts: [Account] }

private func accounts(_ rows: String) throws -> [Account] {
    try JSONDecoder().decode(List.self, from: Data(#"{"accounts": [\#(rows)]}"#.utf8)).accounts
}

private let en = Locale(identifier: "en_US")
private let fr = Locale(identifier: "fr_FR")

private func home(
    market: Decimal? = 360_000, surface: Decimal? = 80, currency: String = "EUR", credits: [Int] = [],
    share: Decimal = 100, creditsShare: Decimal? = nil
) -> Property {
    Property(
        id: "home", label: "Home", currency: currency, purchaseValue: 300_000, marketValue: market, surface: surface,
        credits: credits, share: share, creditsShare: creditsShare)
}

private func row(_ value: EditJSONValue?, id: String = "home", madeAt: String? = nil) -> UserDataRow {
    UserDataRow(kind: "property", item: .string(id), field: "data", value: value, madeAt: madeAt)
}

private let mortgage =
    #"{"id": 3, "name": "Pret", "type": "loan", "balance": -180000, "currency": "EUR", "loan": {"type": "mortgage", "total_amount": 200000}}"#

private func card(_ property: Property, _ rows: String, types: [Int: CreditType] = [:], locale: Locale = en) throws
    -> PropertyCard
{
    let presentation = RealEstatePresentation(
        PropertyBook([property]), accounts: try accounts(rows), creditTypes: types, locale: locale)
    return try #require(presentation.cards.first)
}

@Suite("A property and its figures (#144)")
struct PropertyTests {
    @Test("the value goes to the backend and back whole; an unknown optional is absent, never null")
    func roundTrip() throws {
        for property in [home(credits: [3, 5]), home(market: nil, surface: nil)] {
            #expect(PropertyBook(rows: [row(property.json)]) == PropertyBook([property]))
        }
        guard case .object(let fields) = home(market: nil, surface: nil).json else { throw CancellationError() }
        #expect(Set(fields.keys) == ["label", "currency", "purchase_value", "credits"])
    }

    @Test(
        "decoding: unknown keys ignored; a part that enters a figure and cannot be read makes the property unreadable")
    func tolerant() throws {
        guard case .object(var fields) = home().json else { throw CancellationError() }
        fields["later"] = .bool(true)
        #expect(PropertyBook(rows: [row(.object(fields))]).properties == [home()])
        for (key, bad) in [
            ("purchase_value", EditJSONValue.string("x")), ("market_value", .string("x")), ("label", .null),
            ("credits", .array([.string("3")])),
        ] {
            var broken = fields
            broken[key] = bad
            let book = PropertyBook(rows: [row(.object(broken))])
            #expect(book.properties.isEmpty && book.hasUnreadable, "\(key)")
        }
        #expect(PropertyBook(rows: [row(nil)]) == .empty, "a deleted property is no property")
    }

    @Test("criterion 1: 4 500 a square metre, +60 000 (+20 %), +750 a square metre")
    func criterion1() throws {
        #expect(home().pricePerSquareMetre == 4500 && home().unrealisedGain == 60_000)
        #expect(home().unrealisedGainFraction == 0.2 && home().unrealisedGainPerSquareMetre == 750)
        let card = try card(home(), "")
        #expect(card.name == "Home" && card.valueText == "€360,000.00" && card.valueLabel == "Market value")
        #expect(card.pricePerSquareMetreText == "€4,500/m²" && card.surfaceText == "80\u{A0}m²")
        #expect(card.gainText == "+€60,000.00 (+20.0%)" && card.gainPerSquareMetreText == "+€750/m²")
        #expect(card.gainSign == .positive)
    }

    @Test("criterion 2: without a market value the purchase value counts and the gain reads —")
    func criterion2() throws {
        let card = try card(home(market: nil), "")
        #expect(card.valueText == "€300,000.00" && card.valueLabel == "Purchase value" && card.marketText == "—")
        #expect(card.gainText == "—" && card.gainPerSquareMetreText == "—" && card.gainSign == .zero)
        #expect(card.pricePerSquareMetreText == "€3,750/m²")
    }

    @Test("no surface: nothing per square metre")
    func noSurface() throws {
        let card = try card(home(surface: nil), "")
        #expect(card.pricePerSquareMetreText == "—" && card.gainPerSquareMetreText == "—" && card.surfaceText == "—")
        #expect(card.gainText == "+€60,000.00 (+20.0%)")
    }

    @Test("criterion 3: a mortgage of 180 000 on Home: equity 180 000, 10 % repaid, worth 360 000 and 180 000")
    func criterion3() throws {
        let book = PropertyBook([home(credits: [3])])
        let presentation = RealEstatePresentation(
            book, accounts: try accounts(mortgage), creditTypes: [:], locale: en)
        #expect(presentation.worth.map(\.grossText) == ["€360,000.00"])
        #expect(presentation.worth.map(\.netText) == ["€180,000.00"])
        let card = try #require(presentation.cards.first)
        #expect(card.equityText == "€180,000.00" && card.outstandingText == "€180,000.00")
        #expect(card.repaidText == "€20,000.00 of €200,000.00 (10.0%)" && card.repaidFraction == 0.1)
        #expect(card.credits.map(\.row.name) == ["Pret"])
        #expect(card.credits.map(\.repaidText) == ["€20,000.00 of €200,000.00 (10.0%)"])
        #expect(card.notes.isEmpty && presentation.notes.isEmpty)
    }

    @Test("two credits add up; one without a borrowed amount: progress reads —, the equity stays")
    func severalCredits() throws {
        let second =
            #"{"id": 5, "type": "loan", "balance": 20000, "currency": "EUR", "loan": {"type": "mortgage", "total_amount": 50000}}"#
        let both = try card(home(credits: [3, 5]), "\(mortgage), \(second)")
        #expect(both.equityText == "€160,000.00" && both.repaidText == "€50,000.00 of €250,000.00 (20.0%)")
        let untold = second.replacingOccurrences(of: "50000", with: "null")
        let partial = try card(home(credits: [3, 5]), "\(mortgage), \(untold)")
        #expect(partial.equityText == "€160,000.00" && partial.repaidText == "—" && partial.repaidFraction == nil)
        #expect(partial.credits.map(\.repaidText) == ["€20,000.00 of €200,000.00 (10.0%)", nil])
    }

    @Test("a loan not fully released: what is not drawn yet is not repaid, so no progress; the equity stands")
    func partlyReleased() throws {
        let partly = mortgage.replacingOccurrences(of: "200000", with: #"200000, "available_amount": 20000"#)
        let one = try card(home(credits: [3]), partly)
        #expect(one.repaidText == "—" && one.repaidFraction == nil && one.equityText == "€180,000.00")
        let released = mortgage.replacingOccurrences(of: "200000", with: #"200000, "available_amount": 0"#)
        #expect(try card(home(credits: [3]), released).repaidText == "€20,000.00 of €200,000.00 (10.0%)")
        // Kept by the cache of the accounts.
        let cached = try JSONDecoder().decode([Account].self, from: JSONEncoder().encode(try accounts(partly)))
        #expect(cached == (try accounts(partly)))
    }

    @Test("more owed than borrowed: no progress is made up")
    func owesMore() throws {
        let card = try card(home(credits: [3]), mortgage.replacingOccurrences(of: "200000", with: "1000"))
        #expect(card.repaidText == "—" && card.equityText == "€180,000.00")
    }

    @Test("a credit that vanished, has no balance or another currency: equity and net worth read —, with the reason")
    func unknownCredit() throws {
        let cases: [(String, String)] = [
            ("", "1 credit set against it is no longer among your accounts: edit the property to drop it."),
            (
                mortgage.replacingOccurrences(of: "-180000", with: "null"),
                "The balance of a credit is unknown."
            ),
            (
                mortgage.replacingOccurrences(of: "EUR", with: "CHF"),
                "A credit is not in EUR: it cannot be compared with the property."
            ),
        ]
        for (rows, note) in cases {
            let presentation = RealEstatePresentation(
                PropertyBook([home(credits: [3])]), accounts: try accounts(rows), creditTypes: [:], locale: en)
            let card = try #require(presentation.cards.first)
            #expect(card.equityText == "—" && card.outstandingText == "—" && card.repaidText == "—")
            #expect(card.notes == [note])
            #expect(presentation.worth.map(\.netText) == ["—"])
        }
    }

    @Test("accounts not known yet: no equity and no false alarm about the credits")
    func accountsUnknown() throws {
        let presentation = RealEstatePresentation(
            PropertyBook([home(credits: [3])]), accounts: nil, creditTypes: [:], locale: en)
        let card = try #require(presentation.cards.first)
        #expect(card.equityText == "—" && card.valueText == "€360,000.00")
        #expect(card.notes == ["Your accounts are not loaded yet."])
    }

    @Test("a closed credit counts for nothing, as in every total")
    func closed() throws {
        let rows = mortgage.replacingOccurrences(of: #""type": "loan""#, with: #""type": "loan", "disabled": true"#)
        let card = try card(home(credits: [3]), rows)
        #expect(card.equityText == "€360,000.00" && card.repaidText == "—" && card.credits.first?.row.isGreyed == true)
        #expect(card.notes == ["A closed credit is not counted."])
    }

    @Test("mortgages set against no property are said on the list; an unreadable property too")
    func notes() throws {
        let other = mortgage.replacingOccurrences(of: #""id": 3"#, with: #""id": 7"#)
        let one = RealEstatePresentation(
            PropertyBook([home(credits: [3])], hasUnreadable: true), accounts: try accounts("\(mortgage), \(other)"),
            creditTypes: [:], locale: en)
        #expect(one.worth.isEmpty && one.cards.count == 1, "no total that looks complete")
        #expect(
            one.notes == [
                "A property could not be read: the app may need an update. The worth including real estate is not shown.",
                "1 mortgage is not set against a property: it is not in these figures.",
            ])
    }

    @Test("French amounts")
    func french() throws {
        let card = try card(home(), "", locale: fr)
        let plain = card.pricePerSquareMetreText.map { $0.isWhitespace ? " " : $0 }
        #expect(String(plain) == "4 500 €/m²")
    }
}

@Suite("A property owned in part (#174)")
struct PropertyShareTests {
    private func shown(_ property: Property, _ scope: PropertyScope) throws -> RealEstatePresentation {
        RealEstatePresentation(
            PropertyBook([property]), accounts: try accounts(mortgage), creditTypes: [:], locale: en, scope: scope)
    }

    @Test("written and read back; a share of 100, or credits like the property, is not written")
    func roundTrip() throws {
        for property in [home(share: 60), home(share: 60, creditsShare: 50), home(creditsShare: 50)] {
            #expect(PropertyBook(rows: [row(property.json)]).properties == [property])
        }
        guard case .object(let fields) = home(share: 60, creditsShare: 60).json else { throw CancellationError() }
        #expect(fields["share"] == .number(60) && fields["credits_share"] == nil)
        guard case .object(let whole) = home(creditsShare: 100).json else { throw CancellationError() }
        #expect(whole["share"] == nil && whole["credits_share"] == nil)
    }

    @Test("a share out of 1 to 100, or not a number: unreadable, never a figure on a guess")
    func unreadable() throws {
        guard case .object(let fields) = home().json else { throw CancellationError() }
        for key in ["share", "credits_share"] {
            for bad in [EditJSONValue.number(0), .number(101), .string("60")] {
                let book = PropertyBook(rows: [row(.object(fields.merging([key: bad]) { $1 }))])
                #expect(book.properties.isEmpty && book.hasUnreadable)
            }
        }
    }

    @Test("criterion 1: my share of every amount, or the whole; the price per m² and the percentages do not move")
    func scopes() throws {
        let property = home(credits: [3], share: 60)
        let mine = try shown(property, .mine)
        let whole = try shown(property, .whole)
        let (my, all) = (try #require(mine.cards.first), try #require(whole.cards.first))
        #expect(mine.hasShared && my.shareText == "Your share: 60%" && all.shareText == my.shareText)
        #expect([my.equityText, all.equityText] == ["€108,000.00", "€180,000.00"])
        #expect([my.valueText, my.purchaseText, my.marketText] == ["€216,000.00", "€180,000.00", "€216,000.00"])
        #expect(my.outstandingText == "€108,000.00" && my.gainText == "+€36,000.00 (+20.0%)")
        #expect(my.repaidText == "€12,000.00 of €120,000.00 (10.0%)" && my.repaidFraction == all.repaidFraction)
        #expect(my.pricePerSquareMetreText == all.pricePerSquareMetreText)
        #expect(my.credits.map(\.ownText) == ["€108,000.00"] && all.credits.map(\.ownText) == [nil])
        #expect(mine.worth.map(\.grossText) == ["€216,000.00"] && mine.worth.map(\.netText) == ["€108,000.00"])
        #expect(whole.worth.map(\.grossText) == ["€360,000.00"] && whole.worth.map(\.netText) == ["€180,000.00"])
    }

    @Test("criterion 3: another share of the credits")
    func credits() throws {
        let card = try #require(try shown(home(credits: [3], share: 60, creditsShare: 50), .mine).cards.first)
        #expect(card.equityText == "€126,000.00")
        #expect(card.shareText == "Your share: 60% of the property, 50% of its credits")
    }

    @Test("a shared credit without a known balance: no line for my part of it")
    func unknownBalance() throws {
        let rows = mortgage.replacingOccurrences(of: "-180000", with: "null")
        let card = PropertyCard(home(credits: [3], share: 60), accounts: try accounts(rows), locale: en)
        #expect(card.credits.map(\.ownText) == [nil] && card.equityText == "—")
    }

    @Test("criterion 4: not shared, both views are the same and there is no switch")
    func notShared() throws {
        let mine = try shown(home(credits: [3]), .mine)
        #expect(mine == (try shown(home(credits: [3]), .whole)))
        #expect(!mine.hasShared && mine.cards.first?.shareText == nil)
    }
}

@Suite("The property form (#144)")
struct PropertyDraftTests {
    @Test(
        "numbers as typed",
        arguments: [
            ("300000", 300_000), ("300 000", 300_000), ("300\u{202F}000,50", 300_000.5), ("80,5", 80.5), ("80.5", 80.5),
            ("0", 0), (" 12 ", 12), ("300.000", nil), ("-5", nil), ("abc", nil), ("1,2,3", nil), ("12 34", nil),
            ("", nil), (",", nil), ("1e3", nil),
        ] as [(String, Decimal?)])
    func french(text: String, expected: Decimal?) {
        #expect(DecimalInput.parse(text, locale: fr) == expected)
    }

    @Test(
        "numbers as typed, US",
        arguments: [
            ("300,000", 300_000), ("300,000.50", 300_000.5), ("1,234,567", 1_234_567), ("80.5", 80.5), ("80,5", nil),
            ("300 000", 300_000), ("12,34.5", nil),
        ] as [(String, Decimal?)])
    func american(text: String, expected: Decimal?) {
        #expect(DecimalInput.parse(text, locale: en) == expected)
    }

    @Test("a property fills the form and comes back the same", arguments: [fr, en])
    func fill(locale: Locale) {
        let property = Property(
            id: "home", label: "Home", currency: "CHF", purchaseValue: 1_234_567.25, marketValue: 1_300_000,
            surface: 80.55, credits: [3, 5], share: 33.33, creditsShare: 50)
        #expect(PropertyDraft(property, locale: locale).property == property)
        var precise = property
        precise.purchaseValue = Decimal(string: "1.123456789")!
        #expect(PropertyDraft(precise, locale: locale).property == precise, "no decimal lost")
        let bare = Property(id: "a", label: "A", currency: "EUR", purchaseValue: 0)
        #expect(PropertyDraft(bare, locale: locale).property == bare)
    }

    private func draft(_ change: (inout PropertyDraft) -> Void) -> PropertyDraft {
        var draft = PropertyDraft(id: "home", currency: "EUR", locale: en)
        draft.label = " Home "
        draft.purchaseText = "300000"
        change(&draft)
        return draft
    }

    @Test("name and purchase value are enough; the name is trimmed")
    func minimal() {
        #expect(
            draft { _ in }.property == Property(id: "home", label: "Home", currency: "EUR", purchaseValue: 300_000))
    }

    @Test("one reason per wrong field, and nothing to save")
    func problems() {
        let cases: [(PropertyDraft.Field, (inout PropertyDraft) -> Void)] = [
            (.label, { $0.label = "  " }), (.label, { $0.label = String(repeating: "x", count: 101) }),
            (.currency, { $0.currency = "eu" }),
            (.purchaseValue, { $0.purchaseText = "" }), (.purchaseValue, { $0.purchaseText = "-1" }),
            (.purchaseValue, { $0.purchaseText = "1000000000001" }),
            (.marketValue, { $0.marketText = "-1" }), (.marketValue, { $0.marketText = "x" }),
            (.surface, { $0.surfaceText = "0" }), (.surface, { $0.surfaceText = "-3" }),
            (.surface, { $0.surfaceText = "1000001" }),
            (.share, { $0.shareText = "0" }), (.share, { $0.shareText = "101" }), (.share, { $0.shareText = "x" }),
            (.creditsShare, { $0.creditsShareText = "0.5" }),
        ]
        for (field, change) in cases {
            let draft = draft(change)
            #expect(Array(draft.problems.keys) == [field])
            #expect(draft.property == nil)
        }
        let all = PropertyDraft(id: "a", currency: "EUR", locale: en)
        #expect(Set(all.problems.keys) == [.label, .purchaseValue])
    }
}

@Suite("A property over time (#144)")
struct PropertyHistoryTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let now = historyInstant("2026-12-12T10:00:00+00:00")

    private func change(_ day: String, _ property: Property) -> UserDataRow {
        row(property.json, madeAt: "\(day)T09:00:00+01:00")
    }

    private func loan(_ seq: Int, _ day: String, _ balance: Decimal?, account: Int = 3, disabled: Bool = false)
        -> BalanceObservation
    {
        observation(seq, account: account, at: "\(day)T08:00:00+00:00", balance, type: "loan", disabled: disabled)
    }

    private func history(_ property: Property, _ changes: [UserDataRow], _ observations: [BalanceObservation])
        -> PropertyHistory
    {
        PropertyHistory(property, changes: changes, observations: observations, now: now, timeZone: utc)
    }

    @Test("criterion 4: one point per day a market value was entered, the last of the day; the edit not sent yet too")
    func marketValues() {
        let current = home(market: 370_000)
        let got = history(
            current,
            [
                change("2026-06-01", home(market: nil)), change("2026-07-01", home(market: 340_000)),
                change("2026-07-01", home(market: 350_000)),
                UserDataRow(kind: "category", item: .string("home"), field: "data", value: .string("x")),
                row(home(market: 1).json, id: "flat", madeAt: "2026-07-02T09:00:00Z"),
                change("2026-12-10", current),
            ], [])
        #expect(got.marketValues.map(\.day.description) == ["2026-07-01", "2026-12-10"])
        #expect(got.marketValues.map(\.amount) == [350_000, 370_000])
    }

    @Test("a name changed without a new value adds no point")
    func sameValue() {
        var renamed = home()
        renamed.label = "House"
        let got = history(renamed, [change("2026-07-01", home()), change("2026-08-01", renamed)], [])
        #expect(got.marketValues.map(\.day.description) == ["2026-07-01"])
    }

    @Test("equity starts when both the value and a balance are known, never before, and follows both")
    func equity() {
        let property = home(credits: [3])
        let got = history(
            property, [change("2026-12-08", home(market: nil, credits: [])), change("2026-12-11", property)],
            [loan(1, "2026-12-01", -200_000), loan(2, "2026-12-10", -180_000)])
        #expect(got.equity.map(\.day.description).first == "2026-12-08")
        #expect(got.equity.map(\.amount) == [100_000, 100_000, 120_000, 180_000, 180_000])
        #expect(got.equity.allSatisfy { !$0.isEstimated })
        let late = history(property, [change("2026-12-01", property)], [loan(1, "2026-12-11", -180_000)])
        #expect(late.equity.map(\.day.description) == ["2026-12-11", "2026-12-12"], "nothing before the balance")
    }

    @Test("a loan first seen later makes no false step: its first balance is carried back, marked as estimated")
    func lateLoan() {
        let property = home(credits: [3, 5])
        let got = history(
            property, [change("2026-12-01", property)],
            [loan(1, "2026-12-09", -100_000), loan(2, "2026-12-11", -50_000, account: 5)])
        #expect(got.equity.map(\.amount) == Array(repeating: 210_000, count: 4))
        #expect(got.equity.map(\.isEstimated) == [true, true, false, false])
    }

    @Test("shared: today's shares on every day, or the whole")
    func shares() {
        let property = home(credits: [3], share: 60, creditsShare: 50)
        func curves(_ scope: PropertyScope) -> PropertyHistory {
            PropertyHistory(
                property, changes: [change("2026-12-10", home(credits: [3])), change("2026-12-11", property)],
                observations: [loan(1, "2026-12-10", -180_000)], now: now, timeZone: utc, scope: scope)
        }
        #expect(curves(.mine).equity.map(\.amount) == [126_000, 126_000, 126_000])
        #expect(curves(.whole).equity.map(\.amount) == [180_000, 180_000, 180_000])
        #expect(curves(.mine).marketValues.map(\.amount) == [216_000])
    }

    @Test("no credit, or one never observed: no equity curve")
    func noEquity() {
        #expect(history(home(), [change("2026-12-01", home())], [loan(1, "2026-12-01", -1)]).equity.isEmpty)
        let property = home(credits: [3, 5])
        #expect(
            history(property, [change("2026-12-01", property)], [loan(1, "2026-12-01", -1)]).equity.isEmpty)
    }
}
