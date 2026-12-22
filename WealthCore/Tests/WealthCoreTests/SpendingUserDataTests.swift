import Foundation
import Testing

@testable import WealthCore

/// The Spending screen on the session's own models: the feed and the user data of one synthetic backend.
@MainActor
private struct Household {
    let transport = UserDataTransport()
    let session: WealthSession
    let model: SpendingModel

    init() async throws {
        let client = APIClient(
            baseURL: try BackendURL("https://wealth.example.com"), transport: SideBySide(userData: transport),
            hasIdentity: { true })
        let now: @Sendable () -> Date = { historyInstant("2026-12-09T12:00:00+00:00") }
        let session = WealthSession(client: client, orderStore: NoOrderStore(), now: now)
        self.session = session
        let accounts = try await client.accounts()
        model = SpendingModel(
            transactions: session.transactions, accounts: { accounts }, userData: session.userData,
            locale: Locale(identifier: "en_US_POSIX"), timeZone: timeZone("UTC"), now: now)
        for (id, label) in [("groceries", "Groceries"), ("home", "Home")] {
            try await transport.otherDevice([write(id, label)])
        }
    }

    func write(_ id: String, _ label: String) -> Edit {
        CategoryEdits.write(
            UserCategory(id: id, label: label, kind: .spending), madeAt: "2026-12-09T10:00:00Z",
            newID: UserDataModel.newEditID)
    }

    var rows: [SpendingPresentation.Row] {
        guard case .content(let p) = model.state else { return [] }
        return p.rows
    }

    var firstUncategorised: Int? {
        model.detail(.uncategorised, side: .spending)?.days.first?.rows.first?.id
    }
}

/// The screen pulls the feed and the user data at the same time, and `UserDataTransport` keeps its log without a
/// lock: only the user data goes through it (`UserDataModel` sends one request at a time), the rest to the backend.
private struct SideBySide: Transport {
    let userData: UserDataTransport

    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        ["/api/user-data", "/api/edits"].contains(request.url.path)
            ? try await userData.send(request) : userData.backend.reply(to: request)
    }
}

private struct NoOrderStore: AccountOrderStore {
    func load() -> AccountOrderLoad { .absent }
    func save(_ order: AccountOrder) -> Bool { true }
}

@MainActor
@Suite("Spending screen on the user data (#38, #111)")
struct SpendingUserDataTests {
    @Test("the hint waits for the user data; the categories of the backend are there after a refresh")
    func pull() async throws {
        let h = try await Household()
        #expect(!h.session.userData.hasCategoryData)
        await h.model.refresh()
        #expect(h.session.userData.hasCategoryData && !h.model.showsFirstCategoryHint)
        #expect(Set(h.model.categoryBook.categories.keys) == ["groceries", "home"])
    }

    @Test("recategorising shows at once, is sent, and survives the next pull; taking it away too")
    func recategorise() async throws {
        let h = try await Household()
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        h.model.recategorise(id, to: "groceries")
        await h.model.settled()
        #expect(h.rows.first { $0.id == .category("groceries") }?.count == 1)
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.session.userData.pendingCount == 0 && h.model.refusal == nil)
        await h.model.refresh()
        #expect(h.model.categoryBook.transactionCategories == [id: "groceries"])
        h.model.recategorise(id, to: nil)
        await h.model.settled()
        #expect(h.model.categoryBook.transactionCategories.isEmpty)
        await h.session.userData.finishSync()
        await h.model.settled()
        await h.model.refresh()
        #expect(h.rows.map(\.id) == [.uncategorised])
    }

    @Test("offline: kept and shown, with a line that says so, then sent")
    func offline() async throws {
        let h = try await Household()
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        h.transport.editsStatus = 503
        h.model.recategorise(id, to: "home")
        await h.model.settled()
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.rows.contains { $0.id == .category("home") })
        #expect(h.model.banner?.contains("Your changes are kept and sent again at the next refresh.") == true)
        h.transport.editsStatus = nil
        await h.model.refresh()
        #expect(h.session.userData.pendingCount == 0 && h.model.banner == nil)
    }

    @Test("refused (the category was deleted on another device): the previous category is back, with the reason")
    func refused() async throws {
        let h = try await Household()
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        h.model.recategorise(id, to: "groceries")
        await h.model.settled()
        await h.session.userData.finishSync()
        await h.model.settled()
        try await h.transport.otherDevice([
            Edit(
                id: "gone", kind: "category", item: .string("home"), field: "data", op: .clear, value: nil,
                madeAt: "2026-12-09T11:00:00Z")
        ])
        h.model.recategorise(id, to: "home")
        await h.model.settled()
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.model.categoryBook.category(of: id)?.id == "groceries")
        #expect(
            h.model.refusal
                == "The backend refused a category change (unknown category). The previous category is back.")
        h.model.dismissRefusal()
        #expect(h.model.refusal == nil && h.session.userData.rejections.isEmpty)
    }

    @Test("the refusal of another kind of data is not this screen's to show or dismiss")
    func otherKinds() async throws {
        let h = try await Household()
        h.session.userData.enqueue([loanTypeEdit("l1", "mortgage", account: 101)])  // a current account
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.session.userData.rejections.count == 1)
        #expect(h.model.refusal == nil)
        h.model.dismissRefusal()
        #expect(h.session.userData.rejections.count == 1)
    }

    @Test("a new category and its first transaction are accepted in one batch")
    func create() async throws {
        let h = try await Household()
        await h.model.refresh()
        let id = try #require(h.firstUncategorised)
        let sent = h.transport.sentBatches.count
        #expect(h.model.createCategory(CategoryDraft(label: "Leisure", kind: .spending), for: id) == nil)
        await h.session.userData.finishSync()
        await h.model.settled()
        #expect(h.transport.sentBatches.count == sent + 1 && h.model.refusal == nil)
        await h.model.refresh()
        #expect(h.model.categoryBook.category(of: id)?.label == "Leisure")
    }
}
