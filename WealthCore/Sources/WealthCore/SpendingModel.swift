import Foundation
import Observation

/// State of the Spending screen (#38) and of recategorising from it (#9): the phone's copy of the transactions, the
/// accounts and the user's categories, computed on the phone (`docs/DECISIONS.md` › budget.compute).
@MainActor
@Observable
public final class SpendingModel {
    public enum State: Equatable {
        case loading
        /// Nothing can be computed; what to do about it. `banner` says why when the backend is the reason.
        case unavailable(String)
        case content(SpendingPresentation)
    }

    public var period = SpendingPeriod.currentMonth
    public var side = SpendingSide.spending

    private let transactions: TransactionsModel
    private let accounts: @MainActor () -> [Account]?
    private let userData: any CategoryUserData
    private let locale: Locale
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date
    private let newID: () -> String
    /// Whether a first load ended, whatever its result: before that, no data means "loading".
    private var hasTried = false

    /// - Parameters:
    ///   - accounts: the last accounts the phone knows; nil when it never had them.
    ///   - newID: gives a new id at each call, for edits and categories (1 to 64 of `A-Z a-z 0-9 _ -`).
    public init(
        transactions: TransactionsModel, accounts: @escaping @MainActor () -> [Account]?,
        userData: any CategoryUserData, locale: Locale = .current, timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = Date.init,
        newID: @escaping () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.transactions = transactions
        self.accounts = accounts
        self.userData = userData
        self.locale = locale
        self.timeZone = timeZone
        self.now = now
        self.newID = newID
    }

    // MARK: What is shown

    public var state: State {
        guard !transactions.mirror.isEmpty || transactions.lastSyncedAt != nil else {
            return transactions.isLoading || !hasTried ? .loading : .unavailable("Pull down to try again.")
        }
        guard let analysis else {
            return .unavailable("Your accounts are not loaded yet. Refresh the Summary first.")
        }
        return .content(analysis.presentation(side: side, locale: locale))
    }

    /// What a row of `side` opens; nil when nothing is left behind it.
    public func detail(_ row: SpendingRowID, side: SpendingSide) -> SpendingDetail? {
        analysis?.detail(row, side: side, locale: locale)
    }

    /// Why the transactions may be old, else why the categories may be or why edits still wait; nil after a successful
    /// refresh.
    public var banner: String? { transactions.banner ?? userData.banner }

    /// When the transactions were last brought up to date.
    public var lastSyncedAt: Date? { transactions.lastSyncedAt }

    /// The user data is known and holds no category: everything is "Uncategorised", and the screen says what to do.
    public var showsFirstCategoryHint: Bool {
        userData.hasCategoryData && userData.categoryBook.categories.isEmpty
    }

    public var categoryBook: CategoryBook { userData.categoryBook }

    /// Pulls the transactions and the user data. The accounts are the Summary's: it refreshes them.
    public func refresh() async {
        // Side by side: neither waits for the other.
        let feed = Task { await transactions.refresh() }
        await userData.refresh()
        await feed.value
        hasTried = true
    }

    // MARK: Categories

    /// Puts a transaction in a category by hand; nil takes the choice away. Shown at once, sent when possible.
    public func recategorise(_ transaction: Int, to category: String?) {
        let book = userData.categoryBook
        guard book.transactionCategories[transaction] != category,
            let edits = CategoryEdits.recategorise([transaction], to: category, in: book, madeAt: madeAt, newID: newID)
        else { return }
        userData.enqueue(edits)
    }

    /// Creates a category and, with a transaction, puts it in there. Queues nothing when the draft has a problem.
    @discardableResult
    public func createCategory(_ draft: CategoryDraft, for transaction: Int?) -> CategoryDraft.Problem? {
        var book = userData.categoryBook
        if let problem = draft.problem(in: book) { return problem }
        let siblings = book.categories.values.filter { $0.parent == nil && $0.kind == draft.kind }.map(\.id)
        let category = UserCategory(
            id: CategoryColor.newID(besides: siblings, make: newID), label: draft.trimmedLabel, kind: draft.kind,
            parent: draft.parent)
        var edits = [CategoryEdits.write(category, madeAt: madeAt, newID: newID)]
        book.apply(edits)
        if let transaction {
            // the backend applies a batch in order: the category exists when the choice arrives
            edits +=
                CategoryEdits.recategorise([transaction], to: category.id, in: book, madeAt: madeAt, newID: newID)
                ?? []
        }
        userData.enqueue(edits)
        return nil
    }

    /// One sentence for the edits the backend refused, already undone on the phone; nil without any.
    public var refusal: String? {
        let refused = userData.refusedCategoryEdits
        guard let first = refused.first else { return nil }
        let reasons = Set(refused.map(\.reason)).sorted().joined(separator: ", ")
        if refused.count > 1 {
            return "The backend refused \(refused.count) category changes (\(reasons)). The previous values are back."
        }
        return first.edit.kind == "transaction"
            ? "The backend refused a category change (\(reasons)). The previous category is back."
            : "The backend refused the category (\(reasons)). It is as it was before."
    }

    public func dismissRefusal() { userData.dismissRefusedCategoryEdits() }

    /// ISO 8601 with the user's offset (backend README, `POST /api/edits`).
    private var madeAt: String {
        now().formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone))
    }

    // MARK: The figures

    private struct Inputs: Equatable {
        let mirror: TransactionMirror
        let accounts: [Account]
        let period: SpendingPeriod
        let book: CategoryBook
        let today: LocalDay
    }

    /// The last figures and what they were computed from: a redraw, the other side or a detail computes nothing.
    @ObservationIgnored private var computed: (inputs: Inputs, analysis: SpendingAnalysis)?

    /// nil while the accounts are not known.
    private var analysis: SpendingAnalysis? {
        guard let accounts = accounts() else { return nil }
        let inputs = Inputs(
            mirror: transactions.mirror, accounts: accounts, period: period, book: userData.categoryBook,
            today: LocalDay(now(), in: timeZone))
        if let computed, computed.inputs == inputs { return computed.analysis }
        let analysis = SpendingAnalysis(
            transactions: inputs.mirror.transactions, accounts: accounts, period: period, book: inputs.book,
            today: inputs.today)
        computed = (inputs, analysis)
        return analysis
    }
}
