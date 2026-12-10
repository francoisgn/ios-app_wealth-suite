import Foundation
import Testing

@testable import WealthCore

func decodeAccounts(_ json: String) throws -> [Account] {
    try JSONDecoder().decode([Account].self, from: Data(json.utf8))
}

func decodeInvestments(_ json: String) throws -> [Investment] {
    try JSONDecoder().decode([Investment].self, from: Data(json.utf8))
}

/// Synthetic household: one account per situation the portfolio must handle. Invented values.
let portfolioAccountsJSON = #"""
    [
      {"id": 1, "name": "Compte courant", "type": "checking", "balance": 1500, "currency": "EUR"},
      {"id": 2, "name": "Livret A", "type": "livret_a", "balance": 10000, "currency": "EUR"},
      {"id": 3, "name": "PEA", "type": "pea", "balance": 5200, "currency": "EUR", "connector": "Courtier Test"},
      {"id": 4, "name": "Assurance vie", "type": "lifeinsurance", "balance": 8000, "currency": "EUR"},
      {"id": 5, "name": "Prêt immobilier", "type": "loan", "balance": -120000, "currency": "EUR"},
      {"id": 6, "name": "Compte mystère", "type": "weird_new_type", "balance": 700, "currency": "EUR"},
      {"id": 7, "name": "US broker", "type": "market", "balance": 1000, "currency": "USD"},
      {"id": 8, "name": "Ancien PEA", "type": "pea", "balance": 900, "currency": "EUR", "disabled": true}
    ]
    """#

let portfolioInvestmentsJSON = #"""
    [
      {"id": 31, "id_account": 3, "label": "ETF Monde", "code": "FR0000000031", "quantity": 30, "unitvalue": 100,
       "valuation": 3000, "diff": 200, "asset_category": "Actions"},
      {"id": 32, "id_account": 3, "label": "Fonds Mystère", "code": "FR0000000032", "quantity": 20,
       "unitvalue": 100, "valuation": 2000, "diff": -50},
      {"id": 33, "id_account": 3, "label": "Vendu", "code": "FR0000000033", "quantity": 4, "unitvalue": 100,
       "valuation": 400, "asset_category": "Actions", "deleted": true, "deleted_at": "2026-11-30T08:00:00+00:00"},
      {"id": 35, "id_account": 3, "label": "Vendu, sans drapeau", "valuation": 600,
       "deleted_at": "2026-12-02T08:00:00+00:00"},
      {"id": 34, "id_account": 3, "label": "Sans valeur", "code": null, "valuation": null},
      {"id": 41, "id_account": 4, "label": "Fonds Euro Test", "valuation": 5000, "asset_category": "Fonds en euros"},
      {"id": 42, "id_account": 4, "label": "Oblig Test", "code": "FR0000000042", "valuation": 3000,
       "asset_category": "Obligations"},
      {"id": 71, "id_account": 7, "label": "US Stock", "valuation": 1000, "asset_category": "US Actions"},
      {"id": 81, "id_account": 8, "label": "Ligne désactivée", "valuation": 900, "asset_category": "Actions"},
      {"id": 91, "id_account": 99, "label": "Orpheline", "valuation": 50},
      {"id": 92, "id_account": 98, "label": "Vendue, compte disparu", "valuation": 700, "asset_category": "Actions",
       "deleted": true, "deleted_at": "2026-12-01T08:00:00+00:00"}
    ]
    """#

private func portfolio(_ overrides: ClassificationOverrides = ClassificationOverrides()) throws -> Portfolio {
    Portfolio(
        accounts: try decodeAccounts(portfolioAccountsJSON),
        investments: try decodeInvestments(portfolioInvestmentsJSON), overrides: overrides)
}

private func amount(_ text: String) -> Decimal { Decimal(string: text)! }

@Suite("Investment decoding")
struct InvestmentDecodingTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private struct List: Decodable { let investments: [Investment] }

    @Test("today's payload, without the fields of backend #18, decodes with them absent")
    func olderPayload() throws {
        let rows = try JSONDecoder().decode(List.self, from: try fixture("investments")).investments
        #expect(rows.map(\.id) == [501, 502])
        #expect(rows[0].valuation == amount("354.31") && rows[0].unitValue == amount("101.23"))
        for row in rows {
            #expect(row.assetCategory == nil && row.unitPrice == nil && row.valueDate == nil && !row.isDeleted)
        }
    }

    @Test("the fields backend #18 adds are read when present")
    func newFields() throws {
        let rows = try JSONDecoder().decode(List.self, from: try fixture("investments-with-details")).investments
        #expect(rows[0].assetCategory == "Actions" && rows[0].unitPrice == amount("95.5"))
        #expect(rows[0].valueDate == "2026-12-05" && !rows[0].isDeleted && rows[0].deletedAt == nil)
        // Gone: served with its last known values.
        #expect(rows[1].isDeleted && rows[1].deletedAt == "2026-11-30T08:00:00+00:00")
        #expect(rows[1].valuation == 120 && rows[1].assetCategory == nil)
        // Null in every new column.
        #expect(rows[2].assetCategory == nil && rows[2].unitPrice == nil && rows[2].valueDate == nil)
        #expect(!rows[2].isDeleted && rows[2].deletedAt == nil)
    }

    @Test(
        "`deleted_at` is optional: absent, null, empty or of another type gives nil and keeps the row",
        arguments: [
            ("", nil), (#", "deleted_at": null"#, nil), (#", "deleted_at": """#, nil), (#", "deleted_at": 0"#, nil),
            (#", "deleted_at": {}"#, nil), (#", "deleted_at": "  ""#, nil),
            (#", "deleted_at": "2026-12-01T08:00:00+00:00""#, "2026-12-01T08:00:00+00:00"),
        ] as [(String, String?)])
    func deletedAtShapes(_ field: String, _ expected: String?) throws {
        let rows = try decodeInvestments(#"[{"id": 1, "valuation": 5, "deleted": true\#(field)}]"#)
        #expect(rows[0].deletedAt == expected && rows[0].isDeleted && rows[0].valuation == 5)
    }

    @Test(
        "`deleted` decides; without a readable flag, a deletion time alone means gone",
        arguments: [
            (#""deleted": false, "deleted_at": "2026-12-01T08:00:00+00:00""#, false),
            (#""deleted": true, "deleted_at": null"#, true),
            (#""deleted_at": "2026-12-01T08:00:00+00:00""#, true),
            (#""deleted": null, "deleted_at": "2026-12-01T08:00:00+00:00""#, true),
            (#""deleted": {}, "deleted_at": "2026-12-01T08:00:00+00:00""#, true),
            (#""deleted_at": null"#, false), (#""deleted_at": """#, false), (#""deleted_at": 12"#, false),
        ])
    func deletedFlagAndTime(_ fields: String, _ expected: Bool) throws {
        let rows = try decodeInvestments(#"[{"id": 1, \#(fields)}]"#)
        #expect(rows[0].isDeleted == expected)
    }

    @Test(
        "`deleted` in any shape the backend may choose: a date, a flag, a number",
        arguments: [
            ("null", false), ("\"2026-11-30\"", true), ("\"2026-11-30 10:00:00\"", true), ("\"\"", false),
            ("true", true), ("false", false), ("1", true), ("0", false), ("{}", false), ("[]", false),
        ])
    func deletedShapes(_ json: String, _ expected: Bool) throws {
        let rows = try decodeInvestments(#"[{"id": 1, "deleted": \#(json)}]"#)
        #expect(rows[0].isDeleted == expected)
    }

    @Test("a new field of an unexpected type does not lose the row")
    func wrongTypes() throws {
        let rows = try decodeInvestments(
            #"[{"id": 1, "valuation": 12.5, "asset_category": 7, "unitprice": "n/a", "vdate": 20261205}]"#)
        #expect(rows[0].valuation == amount("12.5"))
        #expect(rows[0].assetCategory == nil && rows[0].unitPrice == nil && rows[0].valueDate == nil)
    }
}

@Suite("Transaction decoding")
struct TransactionTypeDecodingTests {
    private func decode(_ json: String) throws -> [BankTransaction] {
        try JSONDecoder().decode([BankTransaction].self, from: Data(json.utf8))
    }

    @Test("`type` (backend #18) is read as received; absent, null or of another type, it is nil and the row stays")
    func type() throws {
        let rows = try decode(
            #"""
            [{"id": 1, "id_account": 11, "date": "2026-12-05", "value": -42.1, "wording": "CB", "type": "card"},
             {"id": 2, "type": "some_new_powens_type"}, {"id": 3, "type": null}, {"id": 4}, {"id": 5, "type": 7}]
            """#)
        #expect(rows.map(\.type) == ["card", "some_new_powens_type", nil, nil, nil])
        #expect(rows[0].value == amount("-42.1") && rows[0].date == "2026-12-05" && rows[0].idAccount == 11)
        #expect(rows[0].wording == "CB" && rows[4].id == 5)
    }
}

@Suite("Classifier: override, then Powens data, then envelope")
struct ClassifierTests {
    private let account = try! decodeAccounts(#"[{"id": 3, "type": "pea"}, {"id": 2, "type": "livret_a"}]"#)

    private func position(_ category: String?) throws -> Investment {
        let field = category.map { #""\#($0)""# } ?? "null"
        return try decodeInvestments(#"[{"id": 31, "id_account": 3, "asset_category": \#(field)}]"#)[0]
    }

    @Test("envelope: the override wins over the Powens type")
    func envelope() {
        var overrides = ClassificationOverrides()
        #expect(Classifier(overrides: overrides).envelope(of: account[0]) == .pea)
        overrides.setEnvelope(.securitiesAccount, forAccount: 3)
        let classifier = Classifier(overrides: overrides)
        #expect(classifier.envelope(of: account[0]) == .securitiesAccount)
        #expect(classifier.defaultEnvelope(of: account[0]) == .pea)
        #expect(classifier.envelope(of: account[1]) == .passbookSavings)
    }

    @Test("asset class precedence: override, category, envelope default, to classify")
    func assetClass() throws {
        var overrides = ClassificationOverrides()
        // Nothing known: to classify.
        #expect(Classifier(overrides: overrides).assetClass(of: try position(nil), in: .pea) == .toClassify)
        // Envelope default.
        #expect(Classifier(overrides: overrides).assetClass(of: try position(nil), in: .realEstate) == .realEstate)
        #expect(Classifier(overrides: overrides).assetClass(of: try position("  "), in: .passbookSavings) == .cash)
        // The category wins over the envelope default.
        #expect(
            Classifier(overrides: overrides).assetClass(of: try position("Obligations"), in: .realEstate) == .bonds)
        // An unknown category is to classify, whatever the envelope: the envelope is not a better guess.
        #expect(
            Classifier(overrides: overrides).assetClass(of: try position("Diversifié"), in: .realEstate)
                == .toClassify)
        // The override wins over everything.
        overrides.setAssetClass(.crypto, forInvestment: 31)
        #expect(
            Classifier(overrides: overrides).assetClass(of: try position("Obligations"), in: .realEstate) == .crypto)
        #expect(
            Classifier(overrides: overrides).defaultAssetClass(of: try position("Obligations"), in: .realEstate)
                == .bonds)
    }

    @Test("an account without positions: override, then the envelope default, then to classify")
    func accountLine() {
        var overrides = ClassificationOverrides()
        #expect(
            Classifier(overrides: overrides).assetClass(ofAccountWithoutPositions: 2, in: .passbookSavings) == .cash)
        #expect(
            Classifier(overrides: overrides).assetClass(ofAccountWithoutPositions: 2, in: .crowdlending) == .toClassify)
        overrides.setAssetClass(.other, forAccount: 2)
        #expect(
            Classifier(overrides: overrides).assetClass(ofAccountWithoutPositions: 2, in: .passbookSavings) == .other)
    }

    @Test("an override set to 'to classify' is an override like another; nil removes it")
    func removal() throws {
        var overrides = ClassificationOverrides()
        overrides.setAssetClass(.toClassify, forInvestment: 31)
        #expect(Classifier(overrides: overrides).assetClass(of: try position("Actions"), in: .pea) == .toClassify)
        overrides.setAssetClass(nil, forInvestment: 31)
        #expect(Classifier(overrides: overrides).assetClass(of: try position("Actions"), in: .pea) == .equities)
        #expect(overrides == ClassificationOverrides())
    }
}

@Suite("Portfolio")
struct PortfolioTests {
    @Test("positions per envelope: savings and investments only, in the order of the envelopes")
    func envelopes() throws {
        let p = try portfolio()
        #expect(
            p.envelopes.map(\.envelope) == [.passbookSavings, .pea, .securitiesAccount, .lifeInsurance, .toClassify])
        #expect(
            p.envelopes.map { $0.accounts.map(\.name) } == [
                ["Livret A"], ["PEA"], ["US broker"], ["Assurance vie"], ["Compte mystère", "Unknown account"],
            ])
        // Positions: largest valuation first, no valuation last; deleted positions are gone.
        let pea = try #require(p.envelopes.first { $0.envelope == .pea }?.accounts.first)
        #expect(pea.lines.map(\.label) == ["ETF Monde", "Fonds Mystère", "Sans valeur"])
        #expect(pea.lines.map(\.id) == ["i31", "i32", "i34"])
        #expect(pea.hasPositions && pea.connector == "Courtier Test" && pea.currency == "EUR")
        let etf = pea.lines[0]
        #expect(etf.code == "FR0000000031" && etf.quantity == 30 && etf.unitValue == 100)
        #expect(etf.valuation == 3000 && etf.gain == 200 && etf.assetClass == .equities && etf.envelope == .pea)
        #expect(etf.source == .position(31) && !etf.isOverridden)
    }

    @Test("an account without positions is one line of its envelope's default class, worth its balance")
    func accountLines() throws {
        let p = try portfolio()
        let livret = try #require(p.envelopes.first?.accounts.first)
        #expect(!livret.hasPositions)
        #expect(livret.lines.map(\.id) == ["a2"])
        let line = livret.lines[0]
        #expect(line.source == .account(2) && line.label == "Livret A" && line.valuation == 10000)
        #expect(line.assetClass == .cash && line.quantity == nil && line.gain == nil && line.code == nil)
    }

    @Test("the total of an account with positions is the sum of their valuations, not its balance")
    func totals() throws {
        let p = try portfolio()
        let pea = try #require(p.envelopes.first { $0.envelope == .pea })
        #expect(pea.accounts[0].total == 5000)
        #expect(pea.totals == [CurrencyAmount(currency: "EUR", value: 5000)])
        let toClassify = try #require(p.envelopes.last)
        // One total per currency; the positions of an unknown account have no currency.
        #expect(
            toClassify.totals == [
                CurrencyAmount(currency: "EUR", value: 700), CurrencyAmount(currency: nil, value: 50),
            ])
    }

    @Test("disabled accounts and their positions are left out, as in the backend's net worth")
    func disabled() throws {
        let p = try portfolio()
        #expect(!p.accounts.contains { $0.accountID == 8 })
        #expect(!p.envelopes.flatMap(\.accounts).flatMap(\.lines).contains { $0.id == "i81" })
    }

    // Backend contract (ios-app_wealth-suite_backend, draft PR #20 at 8ed9add, README › Endpoints and › Investments):
    // "A position that was sold or vanished **stays in the list** with `deleted: true` and `deleted_at` […]: the app
    // filters, a deleted position is never a live one. Its `id_account` may name an account that is disabled or no
    // longer listed". The row keeps "its last known values", so it would count if it were not left out.
    @Test("a position served as gone is in no line, total, allocation or list to classify")
    func gonePositions() throws {
        let gone: Set<Int> = [33, 35, 92]
        let rows = try decodeInvestments(portfolioInvestmentsJSON)
        #expect(Set(rows.filter(\.isDeleted).map(\.id)) == gone)
        let p = try portfolio()
        let without = Portfolio(
            accounts: try decodeAccounts(portfolioAccountsJSON), investments: rows.filter { !gone.contains($0.id) },
            overrides: ClassificationOverrides())
        #expect(p == without)
        let ids = Set(p.accounts.flatMap(\.lines).map(\.id))
        #expect(ids.isDisjoint(with: ["i33", "i35", "i92"]))
        let pea = try #require(p.envelopes.first { $0.envelope == .pea })
        #expect(pea.totals == [CurrencyAmount(currency: "EUR", value: 5000)])
        // The gone position of a vanished account does not bring an unknown account by itself.
        let alone = Portfolio(
            accounts: [], investments: rows.filter { $0.id == 92 }, overrides: ClassificationOverrides())
        #expect(alone.accounts.isEmpty && alone.allocations.isEmpty && alone.toClassifyCount == 0)
    }

    @Test("positions of an account the backend does not list are kept under an unknown account, to classify")
    func orphans() throws {
        let p = try portfolio()
        let unknown = try #require(p.accounts.last)
        #expect(unknown.accountID == nil && unknown.name == "Unknown account" && unknown.envelope == .toClassify)
        #expect(unknown.currency == nil && unknown.lines.map(\.id) == ["i91"])
    }

    @Test("every enabled account is listed for the editor, current accounts and debts included")
    func editorAccounts() throws {
        let p = try portfolio()
        #expect(p.accounts.map(\.accountID) == [1, 2, 3, 4, 5, 6, 7, nil])
        #expect(
            p.accounts.map(\.envelope) == [
                .current, .passbookSavings, .pea, .lifeInsurance, .debts, .toClassify, .securitiesAccount, .toClassify,
            ])
    }

    @Test("allocation by asset class and by envelope, per currency, shares of the total")
    func allocation() throws {
        let p = try portfolio()
        #expect(p.allocations.map(\.currency) == ["EUR", "USD", nil])
        let eur = p.allocations[0]
        #expect(eur.total == 23700)
        #expect(eur.byAssetClass.map(\.key) == [.equities, .bonds, .euroFund, .cash, .toClassify])
        #expect(eur.byAssetClass.map(\.value) == [3000, 3000, 5000, 10000, 2700])
        #expect(eur.byEnvelope.map(\.key) == [.passbookSavings, .pea, .lifeInsurance, .toClassify])
        #expect(eur.byEnvelope.map(\.value) == [10000, 5000, 8000, 700])
        #expect(abs(eur.byAssetClass[3].share - 10000.0 / 23700.0) < 1e-12)
        let usd = p.allocations[1]
        #expect(usd.total == 1000 && usd.byAssetClass.map(\.key) == [.equities] && usd.byAssetClass[0].share == 1)
        #expect(usd.byEnvelope.map(\.key) == [.securitiesAccount])
    }

    @Test("both allocations add up to the same total, and their shares to 1")
    func allocationTotals() throws {
        var overrides = ClassificationOverrides()
        overrides.setEnvelope(.passbookSavings, forAccount: 1)
        overrides.setAssetClass(.realEstate, forInvestment: 42)
        for p in [try portfolio(), try portfolio(overrides)] {
            for allocation in p.allocations {
                #expect(allocation.byAssetClass.map(\.value).reduce(0, +) == allocation.total)
                #expect(allocation.byEnvelope.map(\.value).reduce(0, +) == allocation.total)
                #expect(abs(allocation.byAssetClass.map(\.share).reduce(0, +) - 1) < 1e-9)
                #expect(abs(allocation.byEnvelope.map(\.share).reduce(0, +) - 1) < 1e-9)
            }
            let listed = p.envelopes.flatMap(\.totals).filter { $0.currency == "EUR" }.map(\.value).reduce(0, +)
            #expect(listed == p.allocations[0].total)
        }
    }

    @Test("current accounts and debts are out of the allocation; lines worth nothing or less are not shared out")
    func allocationScope() throws {
        let accounts = try decodeAccounts(
            #"""
            [{"id": 1, "type": "checking", "balance": 500, "currency": "EUR"},
             {"id": 2, "type": "loan", "balance": -900, "currency": "EUR"},
             {"id": 3, "type": "livret_a", "balance": -20, "currency": "EUR"},
             {"id": 4, "type": "ldds", "balance": 0, "currency": "EUR"},
             {"id": 5, "type": "pel", "balance": null, "currency": "EUR"},
             {"id": 6, "type": "cel", "balance": 80, "currency": "EUR"}]
            """#)
        let p = Portfolio(accounts: accounts, investments: [], overrides: ClassificationOverrides())
        #expect(p.allocations.count == 1)
        #expect(p.allocations[0].total == 80)
        #expect(p.allocations[0].byAssetClass == [AllocationSlice(key: AssetClass.cash, value: 80, share: 1)])
        // They stay in the list.
        #expect(p.envelopes.map(\.envelope) == [.passbookSavings])
        #expect(p.envelopes[0].accounts.count == 4)
    }

    @Test("nothing to show: no envelope, no allocation, nothing to classify")
    func empty() {
        let p = Portfolio(accounts: [], investments: [], overrides: ClassificationOverrides())
        #expect(p.accounts.isEmpty && p.envelopes.isEmpty && p.allocations.isEmpty && p.toClassifyCount == 0)
    }

    @Test("to classify: accounts without an envelope, then lines without a class")
    func toClassify() throws {
        let p = try portfolio()
        #expect(p.accountsToClassify.map(\.accountID) == [6])
        // The line of account 6 is not counted: choosing its envelope may settle its class.
        #expect(p.linesToClassify.map(\.id) == ["i32", "i34", "i91"])
        #expect(p.toClassifyCount == 4)
    }

    @Test("overrides move accounts and lines, and the count follows")
    func overrides() throws {
        var overrides = ClassificationOverrides()
        overrides.setEnvelope(.crowdlending, forAccount: 6)
        overrides.setAssetClass(.equities, forInvestment: 32)
        overrides.setEnvelope(.passbookSavings, forAccount: 1)
        var p = try portfolio(overrides)
        #expect(p.accountsToClassify.isEmpty)
        // Crowdlending has no default class: the line of account 6 is now to classify.
        #expect(p.linesToClassify.map(\.id) == ["i34", "a6", "i91"])
        #expect(p.envelopes.first?.accounts.map(\.name) == ["Compte courant", "Livret A"])
        let eur = p.allocations[0]
        #expect(eur.total == 25200)
        #expect(eur.byAssetClass.first { $0.key == .equities }?.value == 5000)
        #expect(eur.byAssetClass.first { $0.key == .cash }?.value == 11500)
        #expect(eur.byEnvelope.map(\.key) == [.passbookSavings, .pea, .lifeInsurance, .crowdlending])
        let moved = try #require(p.accounts.first { $0.accountID == 6 })
        #expect(moved.isEnvelopeOverridden && moved.defaultEnvelope == .toClassify)
        let line = try #require(p.envelopes.flatMap(\.accounts).flatMap(\.lines).first { $0.id == "i32" })
        #expect(line.isOverridden && line.defaultAssetClass == .toClassify && line.assetClass == .equities)

        overrides.setAssetClass(.other, forAccount: 6)
        p = try portfolio(overrides)
        #expect(p.linesToClassify.map(\.id) == ["i34", "i91"])
        #expect(p.allocations[0].byAssetClass.first { $0.key == .other }?.value == 700)
    }

    @Test("an account moved to a real-estate envelope takes its default class")
    func envelopeOverrideDrivesClass() throws {
        var overrides = ClassificationOverrides()
        overrides.setEnvelope(.realEstate, forAccount: 6)
        let p = try portfolio(overrides)
        #expect(p.allocations[0].byAssetClass.first { $0.key == .realEstate }?.value == 700)
        #expect(p.toClassifyCount == 3)
    }

    @Test("an override for a vanished account or position changes nothing")
    func vanished() throws {
        var overrides = ClassificationOverrides()
        overrides.setEnvelope(.pea, forAccount: 4242)
        overrides.setAssetClass(.crypto, forInvestment: 4243)
        overrides.setAssetClass(.crypto, forAccount: 4244)
        #expect(try portfolio(overrides) == (try portfolio()))
    }

    @Test("missing names: the code, then a numbered label")
    func labels() throws {
        let accounts = try decodeAccounts(#"[{"id": 3, "type": "pea"}]"#)
        let investments = try decodeInvestments(
            #"[{"id": 1, "id_account": 3, "code": "FR0000000001", "valuation": 2}, {"id": 2, "id_account": 3, "label": " ", "valuation": 1}]"#
        )
        let p = Portfolio(accounts: accounts, investments: investments, overrides: ClassificationOverrides())
        #expect(p.accounts[0].name == "Account #3")
        #expect(p.accounts[0].lines.map(\.label) == ["FR0000000001", "Position #2"])
    }
}

@Suite("Portfolio formatting")
struct PortfolioFormatTests {
    private let format = PortfolioFormat(locale: Locale(identifier: "en_US"))

    @Test("amounts in the account's currency; no currency: a plain number")
    func amounts() {
        #expect(format.amount(amount("1234.5"), currency: "EUR") == "€1,234.50")
        #expect(format.amount(amount("-12"), currency: "USD") == "-$12.00")
        #expect(format.amount(amount("50"), currency: nil) == "50.00")
        #expect(format.amount(nil, currency: "EUR") == "—")
    }

    @Test("gains carry their sign")
    func gains() {
        #expect(format.gain(amount("200"), currency: "EUR") == "+€200.00")
        #expect(format.gain(amount("-50.5"), currency: "EUR") == "-€50.50")
        #expect(format.gain(0, currency: "EUR") == "€0.00")
        #expect(format.gain(nil, currency: "EUR") == nil)
    }

    @Test("quantities keep up to four decimals, shares one")
    func quantitiesAndShares() {
        #expect(format.quantity(amount("30")) == "30")
        #expect(format.quantity(amount("3.50")) == "3.5")
        #expect(format.quantity(amount("1234.56789")) == "1,234.5679")
        #expect(format.share(0.4219) == "42.2%")
        #expect(format.share(1) == "100%")
        #expect(format.share(0.0004) == "<0.1%")
    }
}
