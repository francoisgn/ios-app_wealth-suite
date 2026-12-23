import Foundation
import Testing

@testable import WealthCore

private struct List: Decodable { let accounts: [Account] }

private func accounts(_ rows: String) throws -> [Account] {
    try JSONDecoder().decode(List.self, from: Data(#"{"accounts": [\#(rows)]}"#.utf8)).accounts
}

private let en = Locale(identifier: "en_US")

private let assets = #"{"id": 1, "type": "checking", "balance": 100000, "currency": "EUR"}"#
private let untyped =
    #"{"id": 5, "name": "Pret", "connector": "Bank", "type": "loan", "balance": -5000, "currency": "EUR", "loan": null}"#
private let mortgage =
    #"{"id": 3, "type": "loan", "balance": -80000, "currency": "EUR", "loan": {"type": "mortgage"}}"#

@Suite("Credit type set by hand (#143): it wins over the bank's in gross / net")
struct CreditTypeTotalsTests {
    private func net(_ rows: String, _ types: [Int: CreditType]) throws -> (net: Decimal?, unknown: [Int]) {
        let totals = AccountTotals(try accounts(rows), creditTypes: types)
        #expect(totals.gross == ["EUR": 100_000], "the gross worth never moves")
        #expect(totals.hasCreditOfUnknownType == !totals.creditsOfUnknownType.isEmpty)
        return (totals.netExcludingMortgage["EUR"], totals.creditsOfUnknownType.map(\.id))
    }

    @Test("criterion 1: an untyped credit set to Mortgage is no longer deducted, and the line goes")
    func untypedToMortgage() throws {
        #expect(try net("\(assets), \(untyped)", [:]) == (95_000, [5]))
        #expect(try net("\(assets), \(untyped)", [5: .mortgage]) == (100_000, []))
    }

    @Test("criterion 2: the bank's mortgage set to Consumer credit is deducted, without the line")
    func mortgageToConsumer() throws {
        #expect(try net("\(assets), \(mortgage)", [:]) == (100_000, []))
        #expect(try net("\(assets), \(mortgage)", [3: .consumer]) == (20_000, []))
    }

    @Test("criterion 3: Other, and the two other types, are deducted without the line", arguments: CreditType.allCases)
    func every(type: CreditType) throws {
        for loan in ["null", #"{"type": "loan"}"#, #"{"type": "bridgeloan"}"#, #"{"type": "mortgage"}"#] {
            let credit = #"{"id": 5, "type": "loan", "balance": 5000, "currency": "EUR", "loan": \#(loan)}"#
            let expected: Decimal = type == .mortgage ? 100_000 : 95_000
            #expect(try net("\(assets), \(credit)", [5: type]) == (expected, []), "\(loan)")
        }
    }

    @Test("criterion 1: with two untyped credits, the line stays for the other one")
    func oneOfTwo() throws {
        let second = #"{"id": 6, "type": "loan", "balance": -10, "currency": "EUR"}"#
        #expect(try net("\(assets), \(untyped), \(second)", [5: .other]) == (94_990, [6]))
    }

    @Test("a type set on an account that is not a credit (retyped by the bank) counts for nothing")
    func notACredit() throws {
        #expect(try net(assets, [1: .consumer]) == (100_000, []))
    }

    @Test("the bank's own type, read as the totals read it; its `other` stays unknown, only the user can say Other")
    func bankType() throws {
        let rows = try accounts(
            """
            {"id": 1, "type": "loan", "loan": {"type": "mortgage"}},
            {"id": 2, "type": "loan", "loan": {"type": "consumercredit"}},
            {"id": 3, "type": "loan", "loan": {"type": "loan"}},
            {"id": 4, "type": "loan"},
            {"id": 5, "type": "revolvingcredit"},
            {"id": 6, "type": "consumercredit", "loan": {"type": "other"}}
            """)
        #expect(rows.map(\.bankCreditType) == [.mortgage, .consumer, nil, nil, .revolving, nil])
        #expect(CreditType.allCases.map(\.rawValue) == ["mortgage", "consumercredit", "revolvingcredit", "other"])
        #expect(
            CreditType.allCases.map(\.title) == ["Mortgage", "Consumer credit", "Revolving credit", "Other"])
        #expect(CreditType.bankOption(.mortgage) == "Bank's type (Mortgage)")
        #expect(CreditType.bankOption(nil) == "Bank's type (unknown)")
    }

    @Test("a row says whether it is a credit and the bank's type, for the picker of its screen")
    func rows() throws {
        let list = AccountsPresentation(
            accounts: try accounts("\(assets), \(untyped), \(mortgage)"), order: AccountOrder(), locale: en,
            creditTypes: [3: .consumer])
        let rows = Dictionary(uniqueKeysWithValues: list.rows(for: .all).map { ($0.id, $0) })
        #expect(rows[1]?.isCredit == false)
        #expect(rows[5]?.isCredit == true && rows[5]?.bankCreditType == nil)
        #expect(rows[3]?.isCredit == true && rows[3]?.bankCreditType == .mortgage, "the bank's, not the user's")
        #expect(list.unknownCredits.map(\.id) == [5] && list.unknownCredits.first?.bank == "Bank")
    }
}

@MainActor
@Suite("Credit type set by hand (#143): from the picker to every figure")
struct CreditTypeSessionTests {

    private func session(
        _ transport: UserDataTransport, store: any UserDataStore = InMemoryUserDataStore(),
        queue: any EditQueueStore = InMemoryEditQueueStore(), cache: (any SummaryCache)? = nil
    ) -> WealthSession {
        WealthSession(
            client: transport.client(), orderStore: MemoryOrderStore(), cache: cache, userDataStore: store,
            editQueueStore: queue, classificationStore: InMemoryClassificationStore(),
            historyStore: InMemoryBalanceHistoryStore(), spendingScopeStore: InMemoryAnalysisScopeStore(), locale: en)
    }

    private func transport() -> UserDataTransport {
        UserDataTransport(
            SyntheticBackend(today: LocalDay(iso: "2026-12-09")!, months: 1, untypedCredits: true))
    }

    /// The summary and the All tab say the same, always.
    private func net(_ session: WealthSession) throws -> Decimal {
        let summary = try #require(session.summary.presentation)
        let all = try #require(session.accounts.presentation)
        #expect(summary.worth == all.worth && summary.unknownCreditNotice == all.unknownCreditNotice)
        #expect(summary.unknownCredits == all.unknownCredits)
        return try #require(summary.worth.first).net.amount
    }

    @Test("criteria 1, 5: typed from the picker, both tiles move at once and the credit leaves the list")
    func pick() async throws {
        let session = session(transport())
        await session.summary.refresh()
        let before = try net(session)
        #expect(session.summary.presentation?.unknownCredits.map(\.id) == [110, 109], "by name")
        session.userData.setCreditType(.mortgage, account: 109)
        #expect(try net(session) == before + 12_000)
        #expect(session.summary.presentation?.unknownCredits.map(\.id) == [110])
        #expect(session.userData.creditTypeState(account: 109).selected == .mortgage)
        #expect(session.userData.creditTypeState(account: 109).isWaiting)
        session.userData.setCreditType(.other, account: 110)
        #expect(try net(session) == before + 12_000)
        #expect(session.summary.presentation?.unknownCreditNotice == nil)
        await session.userData.finishSync()
        #expect(!session.userData.creditTypeState(account: 109).isWaiting)
        #expect(try net(session) == before + 12_000)
    }

    @Test("criterion 4: the user's type wins until cleared, then the bank's applies again")
    func clear() async throws {
        let session = session(transport())
        await session.summary.refresh()
        let before = try net(session)
        session.userData.setCreditType(.consumer, account: 108)
        await session.userData.finishSync()
        await session.summary.refresh()
        #expect(try net(session) < before)
        session.userData.setCreditType(nil, account: 108)
        #expect(try net(session) == before)
        await session.userData.finishSync()
        #expect(try net(session) == before && session.userData.creditTypeState(account: 108).selected == nil)
    }

    @Test("criterion 6: read back at a relaunch without network, and on another device")
    func relaunch() async throws {
        let transport = transport()
        let store = InMemoryUserDataStore()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("credit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileSummaryCache(directory: directory)
        let first = session(transport, store: store, cache: cache)
        await first.summary.refresh()
        first.userData.setCreditType(.mortgage, account: 109)
        await first.userData.finishSync()
        let worth = try #require(first.summary.presentation?.worth)
        let offline = session(transport, store: store, cache: cache)
        #expect(offline.summary.presentation?.worth == worth, "from the phone alone")
        #expect(offline.summary.presentation?.unknownCredits.map(\.id) == [110])
        let device = session(transport)
        await device.summary.refresh()
        #expect(await eventually { device.userData.lastSyncedAt != nil })
        #expect(device.summary.presentation?.worth == worth)
    }

    @Test("offline: applied at once and waiting; back online: sent")
    func offline() async throws {
        let transport = transport()
        let session = session(transport)
        await session.summary.refresh()
        #expect(await eventually { session.userData.lastSyncedAt != nil })
        let before = try net(session)
        transport.editsError = .unreachable
        session.userData.setCreditType(.mortgage, account: 109)
        await session.userData.finishSync()
        let state = session.userData.creditTypeState(account: 109)
        #expect(state.isWaiting && state.selected == .mortgage && state.refusal == nil)
        #expect(try net(session) == before + 12_000)
        transport.editsError = nil
        await session.userData.sync()
        #expect(!session.userData.creditTypeState(account: 109).isWaiting)
    }

    @Test("refused: the previous type and figures come back, with a message in words")
    func refused() async throws {
        let transport = transport()
        let session = session(transport)
        await session.summary.refresh()
        let before = try net(session)
        // An account the backend does not take for a credit any more.
        session.userData.setCreditType(.mortgage, account: 101)
        await session.userData.finishSync()
        let state = session.userData.creditTypeState(account: 101)
        #expect(state.selected == nil && !state.isWaiting)
        #expect(
            state.refusal
                == "The type was not saved: the backend does not take this account for a credit. The previous type is back."
        )
        #expect(try net(session) == before)
        #expect(
            session.userData.refusalNotice
                == "1 change was not saved: the backend refused it. The previous value is back.")
        session.userData.dismissRejections()
        #expect(session.userData.refusalNotice == nil)
        #expect(session.userData.creditTypeState(account: 101).refusal == nil)
    }

    /// Review of #156: the two tiles can hold different accounts, when only one of them could be refreshed.
    @Test("the line opens the credits of the tile it is on")
    func listOfItsOwnTile() async throws {
        let transport = transport()
        let session = session(transport)
        await session.summary.refresh()
        // Accounts alone gets a newer list, where the bank types every credit.
        session.accounts.apply(.success([]), summary: try await transport.client().summary())
        func ids(_ source: UnknownCreditsSource) -> [Int] {
            source.credits(summary: session.summary, accounts: session.accounts).map(\.id)
        }
        #expect(session.summary.presentation?.unknownCreditNotice != nil)
        #expect(ids(.summary) == [110, 109] && ids(.accounts).isEmpty)
        await session.userData.finishSync()
    }

    @Test("choosing what is already chosen sends nothing")
    func noChange() async throws {
        let transport = transport()
        let session = session(transport)
        session.userData.setCreditType(nil, account: 109)
        #expect(session.userData.pendingCount == 0)
        session.userData.setCreditType(.other, account: 109)
        session.userData.setCreditType(.other, account: 109)
        #expect(session.userData.pendingCount == 1)
        await session.userData.finishSync()
    }

    @Test("a type of a later version is not understood: the bank's type applies")
    func laterType() async throws {
        let row = UserDataRow(
            seq: 1, kind: "account", item: .number(108), field: "loan_type", value: .string("leasing"))
        let session = session(
            transport(), store: InMemoryUserDataStore(UserDataMirror(cursor: 1, rows: [row])))
        #expect(session.userData.creditTypes.isEmpty)
        #expect(session.userData.creditTypeState(account: 108).selected == nil)
    }
}
