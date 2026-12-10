import Foundation
import Testing

@testable import WealthCore

@Suite("Envelope from the Powens account type")
struct EnvelopeTests {
    // The table of issue #25, one row per Powens type
    // (https://docs.powens.com/api-reference/products/data-aggregation/bank-account-types, read 2026-12-08).
    @Test(
        "every listed Powens type has its envelope",
        arguments: [
            ("checking", Envelope.current), ("card", .current),
            ("livret_a", .passbookSavings), ("livret_b", .passbookSavings), ("ldds", .passbookSavings),
            ("cel", .passbookSavings), ("pel", .passbookSavings), ("csl", .passbookSavings),
            ("savings", .passbookSavings), ("cat", .passbookSavings), ("deposit", .passbookSavings),
            ("pea", .pea),
            ("market", .securitiesAccount),
            ("lifeinsurance", .lifeInsurance), ("capitalisation", .lifeInsurance),
            ("per", .retirement), ("perp", .retirement), ("perco", .retirement), ("pee", .retirement),
            ("madelin", .retirement), ("article83", .retirement), ("rsp", .retirement),
            ("real_estate", .realEstate),
            ("crowdlending", .crowdlending),
            ("loan", .debts), ("consumercredit", .debts), ("revolvingcredit", .debts),
            ("unknown", .toClassify),
        ])
    func table(_ type: String, _ envelope: Envelope) {
        #expect(Envelope(powensType: type) == envelope)
    }

    @Test("a missing, empty or new type is to classify", arguments: [nil, "", "  ", "joint", "some_new_type", "PEA2"])
    func unknown(_ type: String?) {
        #expect(Envelope(powensType: type) == .toClassify)
    }

    @Test("case and surrounding spaces do not matter")
    func normalised() {
        #expect(Envelope(powensType: " PEA ") == .pea)
        #expect(Envelope(powensType: "Livret_A") == .passbookSavings)
    }

    @Test("the table has 28 types, each once, and never maps to 'to classify' except `unknown`")
    func tableShape() {
        #expect(Envelope.powensTypes.count == 28)
        #expect(Envelope.powensTypes.filter { $0.value == .toClassify }.map(\.key) == ["unknown"])
    }

    @Test("default asset class: passbook savings are cash, real estate is real estate, nothing else is guessed")
    func defaultClass() {
        #expect(Envelope.passbookSavings.defaultAssetClass == .cash)
        #expect(Envelope.realEstate.defaultAssetClass == .realEstate)
        for envelope in Envelope.allCases where envelope != .passbookSavings && envelope != .realEstate {
            #expect(envelope.defaultAssetClass == nil, "\(envelope)")
        }
    }

    @Test("savings and investments: everything but current accounts and debts")
    func scope() {
        #expect(Envelope.allCases.filter { !$0.isSavingsOrInvestment } == [.current, .debts])
    }

    @Test("raw values are the persisted and published names: they never change")
    func rawValues() {
        #expect(
            Envelope.allCases.map(\.rawValue) == [
                "current", "passbookSavings", "pea", "securitiesAccount", "lifeInsurance", "retirement", "realEstate",
                "crowdlending", "debts", "toClassify",
            ])
        #expect(
            AssetClass.allCases.map(\.rawValue) == [
                "equities", "bonds", "euroFund", "realEstate", "moneyMarket", "cash", "crypto", "other", "toClassify",
            ])
    }

    @Test("every envelope and class has a title")
    func titles() {
        #expect(Set(Envelope.allCases.map(\.title)).count == Envelope.allCases.count)
        #expect(Set(AssetClass.allCases.map(\.title)).count == AssetClass.allCases.count)
        #expect(Envelope.toClassify.title == AssetClass.toClassify.title)
    }
}

@Suite("Asset class from the Powens asset category")
struct AssetCategoryTests {
    // `details.asset_category` is free text ("Asset category of the stock (Actions, Obligations…)",
    // https://docs.powens.com/api-reference/products/wealth-aggregation/investments): the values below are
    // plausible labels, French and English, not a Powens list.
    @Test(
        "matching table",
        arguments: [
            ("Actions", AssetClass.equities), ("US Actions", .equities), ("Actions françaises", .equities),
            ("ACTIONS EUROPE", .equities), ("Equity", .equities), ("Equities", .equities), ("Stocks", .equities),
            ("Obligations", .bonds), ("Obligations d'État", .bonds), ("Obligataire", .bonds), ("Bonds", .bonds),
            ("Fixed income", .bonds),
            ("Fonds en euros", .euroFund), ("Fonds euro", .euroFund), ("Fonds Euros", .euroFund),
            ("Euro fund", .euroFund), ("Support en euros", .euroFund),
            ("SCPI", .realEstate), ("OPCI", .realEstate), ("Immobilier", .realEstate), ("SCI", .realEstate),
            ("Real estate", .realEstate), ("Pierre papier", .realEstate),
            ("Monétaire", .moneyMarket), ("Monetaire", .moneyMarket), ("Fonds monétaires", .moneyMarket),
            ("Money market", .moneyMarket),
            ("Liquidités", .cash), ("Liquidites", .cash), ("Espèces", .cash), ("Cash", .cash),
            ("Crypto", .crypto), ("Crypto-monnaies", .crypto), ("Cryptoactifs", .crypto), ("Bitcoin", .crypto),
        ])
    func table(_ category: String, _ expected: AssetClass) {
        #expect(AssetClass(category: category) == expected)
    }

    @Test(
        "the more specific rule wins over the generic word it contains",
        arguments: [
            // "actions" appears in all of these, they are not equities.
            ("SCPI (parts et actions)", AssetClass.realEstate),
            ("Fonds monétaire actions de trésorerie", .moneyMarket),
            // "obligations" in a euro fund label.
            ("Fonds en euros (obligations)", .euroFund),
            // An equity fund invested in listed real estate stays real estate.
            ("Actions immobilières", .realEstate),
        ])
    func precedence(_ category: String, _ expected: AssetClass) {
        #expect(AssetClass(category: category) == expected)
    }

    @Test(
        "a euro fund is the phrase, not a fund that has 'euro' somewhere in its name",
        arguments: [
            ("Fonds actions zone euro", AssetClass.equities), ("Fund Euro Equity", .equities),
            ("Fonds monétaire euro", .moneyMarket), ("Fonds obligataire euro", .bonds), ("Euro bonds fund", .bonds),
            ("Fonds immobilier euro", .realEstate), ("Fonds diversifié euro", .toClassify),
            ("Fonds en euro", .euroFund), ("Supports euros", .euroFund), ("Euro funds", .euroFund),
            ("Contrat : fonds en euros garanti", .euroFund),
            // Not a euro fund: the capital is guaranteed at the term only (Code des assurances, art. L134-1).
            ("Fonds euro-croissance", .toClassify), ("Fonds eurocroissance", .toClassify),
            ("Support Euro Croissance", .toClassify), ("Fonds en euros croissance", .toClassify),
            ("Eurocroissance funds", .toClassify), ("Fonds croissance", .toClassify),
            ("Fonds eurocroissance actions", .toClassify),
        ])
    func euroFundPhrase(_ category: String, _ expected: AssetClass) {
        #expect(AssetClass(category: category) == expected)
    }

    @Test(
        "a word that only contains a keyword does not match",
        arguments: ["Transactions", "Fractions", "Scientifique", "Vagabonds", "Cashmere", "Eurofins"])
    func wholeWords(_ category: String) {
        #expect(AssetClass(category: category) == .toClassify)
    }

    @Test("an unknown category is to classify", arguments: ["Diversifié", "Fonds", "Divers", "N/A", "42"])
    func unknown(_ category: String) {
        #expect(AssetClass(category: category) == .toClassify)
    }

    @Test("no category at all, or no word in it, is not a category", arguments: [nil, "", "   ", "\n", "-", "🚀"])
    func absent(_ category: String?) {
        #expect(AssetClass(category: category) == nil)
    }
}
