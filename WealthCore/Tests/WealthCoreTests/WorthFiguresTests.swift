import Foundation
import Testing

@testable import WealthCore

private struct List: Decodable { let accounts: [Account] }

private func accounts(_ rows: String) throws -> [Account] {
    try JSONDecoder().decode(List.self, from: Data(#"{"accounts": [\#(rows)]}"#.utf8)).accounts
}

private let en = Locale(identifier: "en_US")

private let household = """
    {"id": 1, "type": "checking", "balance": 300000, "currency": "EUR"},
    {"id": 3, "type": "loan", "balance": -180000, "currency": "EUR", "loan": {"type": "mortgage"}},
    {"id": 4, "type": "consumercredit", "balance": -10000, "currency": "EUR", "loan": {"type": "consumercredit"}}
    """

private func home(
    _ id: String = "home", market: Decimal? = 360_000, currency: String = "EUR", credits: [Int] = [3],
    share: Decimal = 100, creditsShare: Decimal? = nil
) -> Property {
    Property(
        id: id, label: "Home", currency: currency, purchaseValue: 300_000, marketValue: market, credits: credits,
        share: share, creditsShare: creditsShare)
}

private func worth(_ rows: String, _ book: PropertyBook) throws -> [SummaryPresentation.Worth] {
    SummaryPresentation.worth(AccountTotals(try accounts(rows), properties: book), en)
}

@Suite("Worth figures with and without real estate (#168)")
struct WorthFiguresTests {
    @Test("criterion 1: 300 000 / 290 000 without real estate, 660 000 / 470 000 with it")
    func household168() throws {
        let one = try #require(try worth(household, PropertyBook([home()])).first)
        #expect(WorthFigure.allCases.map { one[$0]?.amount } == [300_000, 290_000, 660_000, 470_000])
    }

    @Test("every mortgage is deducted, set against a property or not; the figures without real estate do not move")
    func unlinkedMortgage() throws {
        let linked = try worth(household, PropertyBook([home()]))
        let unlinked = try worth(household, PropertyBook([home(credits: [])]))
        #expect(linked == unlinked)
    }

    @Test("shared (#174): my part of the property and of its credits, any other credit whole")
    func shared() throws {
        func figures(_ property: Property) throws -> [Decimal?] {
            let one = try #require(try worth(household, PropertyBook([property])).first)
            return WorthFigure.allCases.map { one[$0]?.amount }
        }
        #expect(try figures(home(share: 60)) == [300_000, 290_000, 516_000, 398_000])
        #expect(try figures(home(share: 60, creditsShare: 50)) == [300_000, 290_000, 516_000, 416_000])
        #expect(try figures(home(credits: [], share: 60)) == [300_000, 290_000, 516_000, 326_000])
    }

    @Test("a property without a market value counts its purchase value")
    func purchaseValue() throws {
        let one = try #require(try worth(household, PropertyBook([home(market: nil)])).first)
        #expect(one.grossWithRealEstate?.amount == 600_000 && one.netWithRealEstate?.amount == 410_000)
    }

    @Test("a credit reported above zero is deducted too, a closed one is not")
    func signs() throws {
        let rows = """
            {"id": 1, "type": "checking", "balance": 100, "currency": "EUR"},
            {"id": 2, "type": "loan", "balance": 40, "currency": "EUR", "loan": {"type": "mortgage"}},
            {"id": 3, "type": "loan", "balance": -7, "currency": "EUR", "disabled": true}
            """
        let one = try #require(try worth(rows, PropertyBook([home(market: 1000, credits: [])])).first)
        #expect(one.netWithRealEstate?.amount == 1060)
    }

    @Test("a mortgage without a balance: no net including real estate that looks complete, the others stand")
    func unknownBalance() throws {
        let rows = household.replacingOccurrences(of: "-180000", with: "null")
        let all = try worth(rows, PropertyBook([home()]))
        let one = try #require(all.first)
        #expect(WorthFigure.allCases.map { one[$0]?.amount } == [300_000, 290_000, 660_000, nil])
        let tile = try #require(WorthTileContent(worth: all, chosen: .netWithRealEstate))
        #expect(tile.large.figure == .net && tile.others.count == 2)
    }

    @Test("no property, or one this version cannot read: today's two figures, never an incomplete one")
    func fallback() throws {
        for book in [PropertyBook.empty, PropertyBook([home()], hasUnreadable: true)] {
            let all = try worth(household, book)
            let one = try #require(all.first)
            #expect(one.gross.amount == 300_000 && one.net.amount == 290_000)
            #expect(one.grossWithRealEstate == nil && one.netWithRealEstate == nil)
            let tile = try #require(WorthTileContent(worth: all, chosen: .netWithRealEstate))
            #expect(tile.large.label == "Net worth excl. mortgage" && tile.others.map(\.label) == ["Gross worth"])
        }
    }

    @Test("currencies stay apart: a property in a currency with no account has its own line, the other keeps four")
    func currencies() throws {
        let all = try worth(household, PropertyBook([home(currency: "CHF", credits: [])]))
        #expect(all.map(\.id) == ["CHF", "EUR"])
        #expect(WorthFigure.allCases.map { all[0][$0]?.amount } == [0, 0, 360_000, 360_000])
        #expect(WorthFigure.allCases.map { all[1][$0]?.amount } == [300_000, 290_000, 300_000, 110_000])
    }

    @Test("criterion 2: a tap goes through the four figures and back to the first, the others staying in order")
    func cycle() throws {
        let all = try worth(household, PropertyBook([home()]))
        var chosen = WorthFigure.gross
        var seen: [WorthFigure] = []
        for _ in 0..<4 {
            let tile = try #require(WorthTileContent(worth: all, chosen: chosen))
            seen.append(tile.large.figure)
            #expect(tile.others.map(\.figure) == WorthFigure.allCases.filter { $0 != chosen })
            chosen = tile.next
        }
        #expect(seen == WorthFigure.allCases && chosen == .gross)
    }

    @Test("two figures: the tap still swaps them")
    func swap() throws {
        let all = try worth(household, .empty)
        #expect(WorthTileContent(worth: all, chosen: .gross)?.next == .net)
        #expect(WorthTileContent(worth: all, chosen: .net)?.next == .gross)
    }

    @Test("a tap moves every currency together")
    func allCurrencies() throws {
        let rows = household + #", {"id": 9, "type": "checking", "balance": 5, "currency": "USD"}"#
        let tile = try #require(
            WorthTileContent(worth: try worth(rows, PropertyBook([home()])), chosen: .netWithRealEstate))
        #expect(tile.large.totals.map(\.currency) == ["EUR", "USD"])
        #expect(tile.large.totals.map(\.amount) == [470_000, 5])
    }

    @Test("only the backend's total: no tile to swap")
    func none() {
        #expect(WorthTileContent(worth: [], chosen: .gross) == nil)
    }

    @Test("criterion 3: the choice of the two-figure tile is carried over until a new one is stored")
    func carriedOver() {
        #expect(
            WorthTilePreference.legacyKey == "summary.worthNetFirst" && WorthTilePreference.key == "summary.worthFigure"
        )
        #expect(WorthTilePreference.figure(stored: "", legacyNetFirst: true) == .net)
        #expect(WorthTilePreference.figure(stored: "", legacyNetFirst: false) == .gross)
        #expect(WorthTilePreference.figure(stored: "gross", legacyNetFirst: true) == .gross)
        #expect(WorthTilePreference.figure(stored: "grossWithRealEstate", legacyNetFirst: true) == .grossWithRealEstate)
        #expect(WorthTilePreference.figure(stored: "later", legacyNetFirst: true) == .net)
        #expect(WorthFigure.allCases.map(\.rawValue) == ["gross", "net", "grossWithRealEstate", "netWithRealEstate"])
    }

    @Test("criterion 4: VoiceOver reads each figure with its label, the large one first")
    func spoken() throws {
        let tile = try #require(
            WorthTileContent(worth: try worth(household, PropertyBook([home()])), chosen: .grossWithRealEstate))
        #expect(
            tile.accessibilityLabel
                == "Gross incl. real estate: €660,000.00. Gross excl. real estate: €300,000.00. "
                + "Net excl. real estate: €290,000.00. Net incl. real estate: €470,000.00")
    }

    @Test("the amount borrowed is read leniently and kept by the summary cache")
    func borrowed() throws {
        let rows = try accounts(
            """
            {"id": 1, "type": "loan", "loan": {"type": "mortgage", "total_amount": 200000.5}},
            {"id": 2, "type": "loan", "loan": {"type": "mortgage", "total_amount": null}},
            {"id": 3, "type": "loan", "loan": {"total_amount": "many"}},
            {"id": 4, "type": "loan", "loan": {"total_amount": 10}}
            """)
        #expect(rows.map(\.loanTotalAmount) == [200_000.5, nil, nil, 10])
        #expect(try JSONDecoder().decode([Account].self, from: JSONEncoder().encode(rows)) == rows)
    }
}
