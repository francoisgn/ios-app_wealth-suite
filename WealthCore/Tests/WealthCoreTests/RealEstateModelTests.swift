import Foundation
import Testing

@testable import WealthCore

private let en = Locale(identifier: "en_US")

@Suite("Real estate, from the form to the worth tile (#144, #168)")
@MainActor
struct RealEstateModelTests {
    private func session(
        _ transport: UserDataTransport, store: any UserDataStore = InMemoryUserDataStore(),
        queue: any EditQueueStore = InMemoryEditQueueStore()
    ) -> WealthSession {
        WealthSession(
            client: transport.client(), orderStore: MemoryOrderStore(), userDataStore: store, editQueueStore: queue,
            classificationStore: InMemoryClassificationStore(), historyStore: InMemoryBalanceHistoryStore(),
            spendingScopeStore: InMemoryAnalysisScopeStore(), locale: en,
            now: { historyInstant("2026-12-09T10:00:00+00:00") })
    }

    private func transport() -> UserDataTransport {
        UserDataTransport(
            SyntheticBackend(today: LocalDay(iso: "2026-12-09")!, months: 1, untypedCredits: true))
    }

    private func loaded(_ transport: UserDataTransport) async -> WealthSession {
        let session = session(transport)
        await session.summary.refresh()
        _ = await eventually { session.userData.lastSyncedAt != nil }
        return session
    }

    private func home(_ model: RealEstateModel, credits: Set<Int> = [108]) -> PropertyDraft {
        var draft = model.draft(nil)
        draft.label = "Home"
        draft.purchaseText = "300000"
        draft.marketText = "360000"
        draft.surfaceText = "80"
        draft.credits = credits
        return draft
    }

    @Test("saved: listed at once, the four figures on both tiles at once, then applied by the backend")
    func save() async throws {
        let session = await loaded(transport())
        let model = session.realEstate
        #expect(session.summary.presentation?.worth.first?.grossWithRealEstate == nil)
        let draft = home(model)
        #expect(draft.currency == "EUR" && model.save(draft))
        let card = try #require(model.presentation.cards.first)
        #expect(card.name == "Home" && model.isWaiting(card.id))
        let worth = try #require(session.summary.presentation?.worth.first)
        #expect(worth.grossWithRealEstate?.amount == worth.gross.amount + 360_000)
        #expect(session.accounts.presentation?.worth == session.summary.presentation?.worth)
        await session.userData.finishSync()
        #expect(!model.isWaiting(card.id) && model.refusals.isEmpty && model.unsupportedNotice == nil)
        #expect(model.presentation.cards.map(\.id) == [card.id])
    }

    @Test("a form with a problem saves nothing")
    func invalid() async {
        let session = await loaded(transport())
        #expect(!session.realEstate.save(session.realEstate.draft(nil)))
        #expect(session.userData.pendingCount == 0 && session.realEstate.presentation.cards.isEmpty)
    }

    @Test("offered: mortgages by the user's type first, else the bank's")
    func offered() async {
        let session = await loaded(transport())
        let model = session.realEstate
        #expect(model.offeredCredits(for: model.draft(nil)).map(\.id) == [108])
        session.userData.setCreditType(.mortgage, account: 109)
        #expect(model.offeredCredits(for: model.draft(nil)).map(\.id) == [108, 109])
        session.userData.setCreditType(.consumer, account: 108)
        #expect(model.offeredCredits(for: model.draft(nil)).map(\.id) == [109])
    }

    @Test("criterion 5: a credit on a property is not offered to another, and stays in its own form")
    func oneProperty() async throws {
        let session = await loaded(transport())
        let model = session.realEstate
        #expect(model.save(home(model)))
        #expect(model.offeredCredits(for: model.draft(nil)).isEmpty)
        let own = model.draft(try #require(model.presentation.cards.first).id)
        #expect(own.credits == [108] && own.label == "Home")
        session.userData.setCreditType(.consumer, account: 108)
        #expect(model.offeredCredits(for: own).map(\.id) == [108], "still there to be taken off")
        #expect(!model.save(home(model)), "a form opened before the credit was taken")
    }

    @Test("written again, a property drops the credits that vanished: the backend would refuse them")
    func dropsVanished() async throws {
        let session = await loaded(transport())
        let model = session.realEstate
        session.userData.set(
            Property(id: "old", label: "Old", currency: "EUR", purchaseValue: 1, credits: [108, 999]).json,
            for: Property.key("old"))
        var draft = model.draft("old")
        draft.label = "Older"
        #expect(model.save(draft))
        #expect(session.userData.propertyBook["old"]?.credits == [108])
        await session.userData.finishSync()
        #expect(session.userData.propertyBook["old"]?.label == "Older")
    }

    @Test("offline: kept on the phone and queued, still there after a relaunch")
    func offline() async throws {
        let transport = transport()
        let queue = InMemoryEditQueueStore()
        let first = session(transport, queue: queue)
        await first.summary.refresh()
        transport.editsError = .unreachable
        #expect(first.realEstate.save(home(first.realEstate)))
        await first.userData.finishSync()
        #expect(session(transport, queue: queue).realEstate.presentation.cards.map(\.name) == ["Home"])
    }

    @Test("refused: back to the previous state, with the reason and the name")
    func refused() async throws {
        let transport = transport()
        let session = await loaded(transport)
        let model = session.realEstate
        // Another device took the credit; this phone has not read it yet.
        let flat = Property(id: "flat", label: "Flat", currency: "EUR", purchaseValue: 100, credits: [108])
        try await transport.otherDevice([
            Edit(
                id: "x1", kind: "property", item: .string("flat"), field: "data", op: .set, value: flat.json,
                madeAt: "2026-12-01T09:00:00Z")
        ])
        #expect(model.save(home(model)))
        await session.userData.finishSync()
        #expect(model.presentation.cards.map(\.name) == ["Flat"])
        #expect(
            model.refusals == ["Home was not saved: one of its credits is already set against another property."])
        let worth = try #require(session.summary.presentation?.worth.first)
        #expect(worth.grossWithRealEstate?.amount == worth.gross.amount + 100)
        model.dismissRefusals()
        #expect(model.refusals.isEmpty)
    }

    @Test("a backend without the kind, or without the user data: said once, no crash, nothing listed")
    func unsupported() async throws {
        let notice = "Properties cannot be saved yet: your backend needs an update."
        let old = transport()
        let session = await loaded(old)
        old.refusal = "unknown kind or field"
        #expect(session.realEstate.save(home(session.realEstate)))
        await session.userData.finishSync()
        #expect(session.realEstate.unsupportedNotice == notice && session.realEstate.refusals.isEmpty)
        #expect(session.realEstate.presentation.cards.isEmpty)

        let older = transport()
        older.readStatus = 404
        let bare = self.session(older)
        await bare.summary.refresh()
        #expect(await eventually { !bare.userData.isAvailable })
        #expect(bare.realEstate.unsupportedNotice == notice)
    }

    @Test("deleted: off the list, its credit is free, two figures again")
    func delete() async throws {
        let session = await loaded(transport())
        let model = session.realEstate
        #expect(model.save(home(model)))
        model.delete(try #require(model.presentation.cards.first).id)
        #expect(model.presentation.cards.isEmpty)
        #expect(model.offeredCredits(for: model.draft(nil)).map(\.id) == [108])
        #expect(session.summary.presentation?.worth.first?.netWithRealEstate == nil)
        await session.userData.finishSync()
        #expect(model.refusals.isEmpty && model.presentation.cards.isEmpty)
    }

    @Test("history: read from the backend, every page; the equity uses the balances the phone keeps")
    func history() async throws {
        let transport = transport()
        let session = await loaded(transport)
        let model = session.realEstate
        let old = Property(
            id: "home", label: "Home", currency: "EUR", purchaseValue: 300_000, marketValue: 350_000, credits: [108])
        try await transport.otherDevice([
            Edit(
                id: "x1", kind: "property", item: .string("home"), field: "data", op: .set, value: old.json,
                madeAt: "2026-12-01T09:00:00Z")
        ])
        await session.userData.sync()
        await model.refreshHistory()
        let first = try #require(model.history(of: "home"))
        #expect(first.marketValues.map(\.amount) == [350_000])
        #expect(first.equity.first?.day.description == "2026-12-01" && first.equity.count == 9)
        var draft = model.draft("home")
        draft.marketText = "360000"
        #expect(model.save(draft))
        #expect(model.history(of: "home")?.marketValues.map(\.amount) == [350_000, 360_000], "before it is sent")
        await session.userData.finishSync()
        await model.refreshHistory()
        #expect(model.history(of: "home")?.marketValues.map(\.amount) == [350_000, 360_000])
        #expect(model.historyNotice == nil && model.history(of: "nowhere") == nil)
    }

    @Test("asked again while a reading runs, the history is read once more: the edit applied meanwhile is in it")
    func historyAgain() async throws {
        let transport = transport()
        let session = await loaded(transport)
        let model = session.realEstate
        transport.holdPath = "/api/user-data/history"
        let first = Task { await model.refreshHistory() }
        #expect(await eventually { transport.isHolding })
        #expect(model.save(home(model)))
        await session.userData.finishSync()
        let second = Task { await model.refreshHistory() }
        for _ in 0..<20 { await Task.yield() }
        transport.release()
        await first.value
        await second.value
        let id = try #require(model.presentation.cards.first).id
        #expect(session.userData.rows.allSatisfy { $0.kind != "property" || $0.madeAt == nil }, "not from the phone")
        #expect(model.history(of: id)?.marketValues.map(\.amount) == [360_000])
    }

    @Test("history not reachable: said, the current value still shows")
    func historyFails() async throws {
        let transport = transport()
        let session = await loaded(transport)
        let model = session.realEstate
        #expect(model.save(home(model)))
        await session.userData.finishSync()
        transport.historyError = .unreachable
        await model.refreshHistory()
        #expect(model.historyNotice == "The past values could not be loaded: Backend unreachable.")
        let id = try #require(model.presentation.cards.first).id
        #expect(model.history(of: id) != nil)
    }

    @Test("the switch changes the real-estate screens, never the worth tile; a backend without shares says so")
    func scope() async throws {
        let transport = transport()
        let session = await loaded(transport)
        let model = session.realEstate
        var draft = home(model)
        draft.shareText = "60"
        #expect(model.save(draft))
        await session.userData.finishSync()
        let tile = session.summary.presentation?.worth
        await model.refreshHistory()
        #expect(model.card(draft.id)?.valueText == "€216,000.00")
        #expect(model.history(of: draft.id)?.marketValues.map(\.amount) == [216_000])
        model.scope = .whole
        #expect(model.history(of: draft.id)?.marketValues.map(\.amount) == [360_000], "the curves follow the switch")
        #expect(model.card(draft.id)?.valueText == "€360,000.00")
        #expect(model.presentation.cards.first?.valueText == "€360,000.00")
        #expect(session.summary.presentation?.worth == tile)
        transport.refusal = "unknown key"
        draft.shareText = "70"
        #expect(model.save(draft))
        await session.userData.finishSync()
        #expect(model.refusals == ["Home was not saved: your backend does not know shares yet, it needs an update."])
        #expect(session.userData.propertyBook[draft.id]?.share == 60)
    }

    @Test("past balances not reachable: said too, the equity curve would be out of date")
    func balancesFail() async throws {
        let transport = transport()
        let session = await loaded(transport)
        let model = session.realEstate
        transport.balancesError = .unreachable
        await model.refreshHistory()
        #expect(model.historyNotice == "The past balances could not be loaded: Backend unreachable.")
        transport.balancesError = nil
        await model.refreshHistory()
        #expect(model.historyNotice == nil)
    }

    @Test("a reading of the balances another screen started fails after the property's own: said all the same")
    func balancesFailLater() async throws {
        let transport = transport()
        let session = await loaded(transport)
        let model = session.realEstate
        await model.refreshHistory()
        #expect(model.historyNotice == nil)
        transport.balancesError = .unreachable
        await session.history.refresh()
        #expect(model.historyNotice == "The past balances could not be loaded: Backend unreachable.")
    }

    @Test("pull to refresh on a property sends the change that waits, then reads its past")
    func pullToRefresh() async throws {
        let transport = transport()
        let session = await loaded(transport)
        let model = session.realEstate
        transport.editsError = .unreachable
        #expect(model.save(home(model)))
        await session.userData.finishSync()
        let id = try #require(model.presentation.cards.first).id
        #expect(model.isWaiting(id))
        transport.editsError = nil
        await model.refresh()
        #expect(!model.isWaiting(id) && model.history(of: id)?.marketValues.map(\.amount) == [360_000])
    }
}
