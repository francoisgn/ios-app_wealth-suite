import Foundation
import Testing

@testable import WealthCore

private let now = "2026-12-08T12:00:00+00:00"
private let a = observation(1, at: "2026-12-01T08:00:00+00:00", 1000)
private let b = observation(2, at: "2026-12-05T08:00:00+00:00", 1500)
private let c = observation(3, at: "2026-12-08T08:00:00+00:00", 1800)
private let dollars = observation(4, account: 2, at: "2026-12-08T08:00:00+00:00", 40, currency: "USD")
private let route = "/api/balances/history"

@MainActor
private func model(_ transport: HistoryTransport, _ store: InMemoryBalanceHistoryStore) -> NetWorthHistoryModel {
    NetWorthHistoryModel(
        client: transport.client(), store: store, timeZone: timeZone("UTC"), now: { historyInstant(now) })
}

@MainActor
@Suite("Net worth history: screen state")
struct NetWorthHistoryModelTests {
    @Test("the rows kept on the phone are on screen before any request")
    func startsFromTheStore() {
        let transport = HistoryTransport([])
        let store = InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 2, rows: [a, b]))
        let m = model(transport, store)
        #expect(transport.requests.isEmpty)
        #expect(m.history?.latest?.netWorth == 1500)
        #expect(m.history?.hasChart == true)
        #expect(m.isAvailable && m.error == nil && !m.isLoading)
    }

    @Test("a refresh pulls what is new, shows it and keeps it on the phone")
    func refresh() async {
        let transport = HistoryTransport([historyPage([c], next: 3, latest: 3)])
        let store = InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 2, rows: [a, b]))
        let m = model(transport, store)
        await m.refresh()
        #expect(transport.queries == ["after=2&limit=1000"])
        #expect(m.history?.latest?.netWorth == 1800)
        #expect(store.load() == StoredBalanceHistory(cursor: 3, rows: [a, b, c]))
        #expect(m.error == nil && m.banner == nil && !m.isLoading && m.hasSynced)
    }

    @Test("backend unreachable: the chart stays, drawn from the rows on the phone, and a banner says so")
    func unreachable() async {
        let transport = HistoryTransport([.failure(.unreachable)])
        let store = InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 2, rows: [a, b]))
        let m = model(transport, store)
        await m.refresh()
        #expect(m.history?.latest?.netWorth == 1500 && m.history?.hasChart == true)
        #expect(m.error == .unreachable && m.isAvailable)
        #expect(m.banner == "Backend unreachable. Showing the history kept on this iPhone.")
        #expect(store.load() == StoredBalanceHistory(cursor: 2, rows: [a, b]))
    }

    @Test("backend unreachable and nothing on the phone: the banner does not promise a history")
    func unreachableAndEmpty() async {
        let transport = HistoryTransport([.failure(.timedOut)])
        let m = model(transport, InMemoryBalanceHistoryStore())
        await m.refresh()
        #expect(m.history == nil && !m.hasSynced)
        #expect(m.banner == "Backend unreachable. No history on this iPhone yet.")
    }

    @Test("pages pulled before a failure are kept and shown")
    func partialPull() async {
        let transport = HistoryTransport([
            historyPage([a, b], next: 2, more: true, latest: 3), .failure(.unreachable),
        ])
        let store = InMemoryBalanceHistoryStore()
        let m = model(transport, store)
        await m.refresh()
        #expect(store.load() == StoredBalanceHistory(cursor: 2, rows: [a, b]))
        #expect(m.history?.latest?.netWorth == 1500 && m.error == .unreachable)
    }

    @Test("a backend without the endpoint (404) hides the screen; the rows on the phone are not touched")
    func olderBackend() async {
        let transport = HistoryTransport([.success(HTTPReply(status: 404, body: Data()))])
        let store = InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 2, rows: [a, b]))
        let m = model(transport, store)
        await m.refresh()
        #expect(!m.isAvailable && m.banner == nil)
        #expect(store.load() == StoredBalanceHistory(cursor: 2, rows: [a, b]))
    }

    @Test("the screen comes back when the backend serves the endpoint again")
    func endpointBack() async {
        let transport = HistoryTransport([
            .success(HTTPReply(status: 404, body: Data())), historyPage([a], next: 1, latest: 1),
        ])
        let m = model(transport, InMemoryBalanceHistoryStore())
        await m.refresh()
        #expect(!m.isAvailable)
        await m.refresh()
        #expect(m.isAvailable && m.history?.latest?.netWorth == 1000)
    }

    @Test("another server error keeps the screen and says the history is not up to date")
    func serverError() async {
        let transport = HistoryTransport([.success(HTTPReply(status: 500, body: Data()))])
        let store = InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 2, rows: [a, b]))
        let m = model(transport, store)
        await m.refresh()
        #expect(m.isAvailable && m.error == .server(route: route, status: 500))
        #expect(m.banner == "The history could not be updated. Showing the one kept on this iPhone.")
    }

    @Test("a cancelled refresh changes nothing")
    func cancelled() async {
        let transport = HistoryTransport([.failure(.unreachable), .failure(.cancelled)])
        let m = model(transport, InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 2, rows: [a, b])))
        await m.refresh()
        await m.refresh()
        #expect(m.error == .unreachable && m.isAvailable && !m.isLoading)
        #expect(m.history?.latest?.netWorth == 1500)
    }

    @Test("two refreshes asked at the same time make one pull")
    func oneRefreshAtATime() async {
        let transport = HistoryTransport([historyPage([c], next: 3, latest: 3)])
        let store = InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 2, rows: [a, b]))
        let m = model(transport, store)
        async let first: Void = m.refresh()
        async let second: Void = m.refresh()
        _ = await (first, second)
        #expect(transport.requests.count == 1)
        #expect(m.error == nil && !m.isLoading)
        #expect(store.load() == StoredBalanceHistory(cursor: 3, rows: [a, b, c]))
    }

    @Test("a successful refresh clears the error")
    func errorCleared() async {
        let transport = HistoryTransport([.failure(.unreachable), historyPage([], next: 2, latest: 2)])
        let m = model(transport, InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 2, rows: [a, b])))
        await m.refresh()
        await m.refresh()
        #expect(m.error == nil && m.banner == nil)
    }

    @Test("history that starts today: current values, no chart")
    func startsToday() async {
        let transport = HistoryTransport([historyPage([c], next: 3, latest: 3)])
        let m = model(transport, InMemoryBalanceHistoryStore())
        await m.refresh()
        #expect(m.history?.hasChart == false && m.history?.latest?.netWorth == 1800)
    }

    @Test("a backend with no observation yet: synced, nothing to show")
    func emptyBackend() async {
        let transport = HistoryTransport([historyPage([], next: 0, latest: 0)])
        let m = model(transport, InMemoryBalanceHistoryStore())
        await m.refresh()
        #expect(m.history == nil && m.hasSynced && m.error == nil)
    }

    @Test("the screen opens on the currency with the largest net worth in absolute value, not the first by name")
    func defaultCurrency() {
        let euros = observation(1, account: 1, at: "2026-12-08T08:00:00+00:00", 40)
        let debt = observation(2, account: 2, at: "2026-12-08T08:00:00+00:00", -5000, currency: "USD", type: "loan")
        let francs = observation(3, account: 3, at: "2026-12-08T08:00:00+00:00", 300, currency: "CHF")
        let store = InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 3, rows: [euros, debt, francs]))
        let m = model(HistoryTransport([]), store)
        #expect(m.currencies == ["CHF", "EUR", "USD"])
        #expect(m.history?.currency == "USD")
    }

    @Test("equal net worths: the first currency in the list is shown")
    func defaultCurrencyTie() {
        let euros = observation(1, account: 1, at: "2026-12-08T08:00:00+00:00", 40)
        let dollars = observation(2, account: 2, at: "2026-12-08T08:00:00+00:00", -40, currency: "USD")
        let store = InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 2, rows: [dollars, euros]))
        #expect(model(HistoryTransport([]), store).history?.currency == "EUR")
    }

    @Test("currencies are listed with the unknown one last; the largest is shown until another is chosen")
    func currencies() {
        let unknown = observation(5, account: 3, at: "2026-12-08T08:00:00+00:00", 7, currency: nil)
        let store = InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 5, rows: [a, dollars, unknown]))
        let m = model(HistoryTransport([]), store)
        #expect(m.currencies == ["EUR", "USD", "?"])
        #expect(m.history?.currency == "EUR")
        m.currency = "USD"
        #expect(m.history?.currency == "USD" && m.history?.latest?.netWorth == 40)
    }

    @Test("a chosen currency that is no longer in the history falls back to the first one")
    func currencyGone() async {
        let restored = observation(1, at: "2026-12-08T08:00:00+00:00", 5)
        let transport = HistoryTransport([
            historyPage([], next: 4, latest: 1), historyPage([restored], next: 1, latest: 1),
        ])
        let m = model(transport, InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 4, rows: [a, dollars])))
        m.currency = "USD"
        await m.refresh()
        #expect(m.currencies == ["EUR"] && m.history?.currency == "EUR" && m.history?.latest?.netWorth == 5)
    }

    @Test("the range changes the points and the change shown")
    func range() {
        let old = observation(1, at: "2026-06-01T08:00:00+00:00", 400)
        let m = model(
            HistoryTransport([]), InMemoryBalanceHistoryStore(StoredBalanceHistory(cursor: 3, rows: [old, b, c])))
        m.range = .month
        #expect(m.history?.points.first?.day.text == "2026-11-08" && m.history?.change == 1400)
        m.range = .all
        #expect(m.history?.points.first?.day.text == "2026-06-01")
    }
}
