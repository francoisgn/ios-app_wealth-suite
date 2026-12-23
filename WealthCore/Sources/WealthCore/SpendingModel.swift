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

    /// What the screen of one category shows.
    public enum DetailState: Equatable {
        case loading
        /// Nothing can be computed; what to do about it.
        case unavailable(String)
        /// Nothing is left behind the row in this period.
        case gone
        case content(SpendingDetail)
    }

    public var period = SpendingPeriod.currentMonth
    public var side = SpendingSide.spending
    /// The currency the user chose; nil, or one no account has any more, shows the main one (`SpendingAnalysis`).
    public var currency: String?
    /// The accounts counted (#37): all but the investment accounts, with the user's exceptions.
    private var scope = AnalysisScope(accounts: .withoutInvestments())
    /// Whether the last choice of accounts is on disk.
    private var scopeIsSaved = true

    private let transactions: TransactionsModel
    private let accounts: @MainActor () -> [Account]?
    private let userData: any CategoryUserData
    private let locale: Locale
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date
    private let newID: () -> String
    private let isCurrent: @MainActor () -> Bool
    private let envelope: @MainActor (Account) -> Envelope
    private let scopeStore: any AnalysisScopeStore
    private let readEnvelopes: @MainActor () -> Void
    /// False until the stored choice has been read: it is then never written over.
    @ObservationIgnored private var scopeWasRead = false
    /// The choices made meanwhile, made again on the stored one once it can be read.
    @ObservationIgnored private var unsaved: [(inout AnalysisScope) -> Void] = []
    /// Whether a first load ended, whatever its result: before that, no data means "loading".
    private var hasTried = false

    /// - Parameters:
    ///   - accounts: the last accounts the phone knows; nil when it never had them.
    ///   - isCurrent: false once the setup changed (certificate removed, other backend): figures that land later are
    ///     dropped.
    ///   - envelope: the envelope of an account, the user's own classification included: it decides the default.
    ///   - readEnvelopes: reads the user's classification again if it could not be read yet; called by `refresh`.
    ///   - scopeStore: where the choice of accounts is kept.
    ///   - newID: gives a new id at each call, for edits and categories (1 to 64 of `A-Z a-z 0-9 _ -`).
    public convenience init(
        transactions: TransactionsModel, accounts: @escaping @MainActor () -> [Account]?,
        userData: any CategoryUserData, locale: Locale = .current, timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = Date.init, isCurrent: @escaping @MainActor () -> Bool = { true },
        envelope: @escaping @MainActor (Account) -> Envelope = { Envelope(powensType: $0.type) },
        readEnvelopes: @escaping @MainActor () -> Void = {},
        scopeStore: any AnalysisScopeStore = InMemoryAnalysisScopeStore(),
        newID: @escaping () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.init(
            transactions: transactions, accounts: accounts, userData: userData, locale: locale, timeZone: timeZone,
            now: now, isCurrent: isCurrent, envelope: envelope, readEnvelopes: readEnvelopes,
            scopeStore: scopeStore, newID: newID,
            compute: Self.analyse)
    }

    /// - Parameter compute: the computation, for tests that hold it.
    init(
        transactions: TransactionsModel, accounts: @escaping @MainActor () -> [Account]?,
        userData: any CategoryUserData, locale: Locale, timeZone: TimeZone, now: @escaping @Sendable () -> Date,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        envelope: @escaping @MainActor (Account) -> Envelope = { Envelope(powensType: $0.type) },
        readEnvelopes: @escaping @MainActor () -> Void = {},
        scopeStore: any AnalysisScopeStore = InMemoryAnalysisScopeStore(), newID: @escaping () -> String,
        compute: @escaping @Sendable (Inputs) async -> SpendingAnalysis
    ) {
        self.compute = compute
        self.transactions = transactions
        self.accounts = accounts
        self.userData = userData
        self.locale = locale
        self.timeZone = timeZone
        self.now = now
        self.newID = newID
        self.isCurrent = isCurrent
        self.envelope = envelope
        self.readEnvelopes = readEnvelopes
        self.scopeStore = scopeStore
        readScopeIfNeeded()
    }

    // MARK: What is shown

    /// Whether the summary shows the entry to this screen (#38): once something is known of the user data (some on the
    /// phone, or an answer), and not on a backend that answered it has none. So on a new phone the entry never appears
    /// to vanish; with user data kept from before, it shows at launch and goes if the backend no longer has the route
    /// (an older version put back). Any other error shows it: the screen explains the error.
    public var isOffered: Bool { userData.isAvailable && (userData.hasCategoryData || userData.error != nil) }

    public var state: State {
        guard !transactions.mirror.isEmpty || transactions.lastSyncedAt != nil else {
            return transactions.isLoading || !hasTried ? .loading : .unavailable("Pull down to try again.")
        }
        guard accounts() != nil else {
            return .unavailable("Your accounts are not loaded yet. Refresh the Summary first.")
        }
        guard counted?.isEmpty != true else {
            return .unavailable("No account is counted: choose at least one.")
        }
        // The first figures are on their way; later ones replace those on screen when they are ready.
        guard let analysis = computed?.analysis else { return .loading }
        return .content(analysis.presentation(side: side, locale: locale))
    }

    /// The currencies to choose from, and the one shown; a choice is worth offering from two on.
    public var currencies: [String] { computed?.analysis.currencies ?? [] }
    public var shownCurrency: String { computed?.analysis.currency ?? NetWorthSeries.unknownCurrency }

    /// What a row of `side` opens; nil when nothing is left behind it.
    public func detail(_ row: SpendingRowID, side: SpendingSide) -> SpendingDetail? {
        guard let computed else { return nil }
        if let last = lastDetail, last.version == computed.version, last.row == row, last.side == side {
            return last.detail
        }
        let detail = computed.analysis.detail(row, side: side, locale: locale)
        lastDetail = (computed.version, row, side, detail)
        return detail
    }

    /// What the screen of one category shows: the reason nothing can be computed comes before "nothing left".
    public func detailState(_ row: SpendingRowID, side: SpendingSide) -> DetailState {
        switch state {
        case .loading: .loading
        case .unavailable(let text): .unavailable(text)
        case .content: detail(row, side: side).map { .content($0) } ?? .gone
        }
    }

    /// Why the transactions may be old and, if changes wait, that they are kept; else why the categories may be old or
    /// why changes still wait. Nil after a successful refresh.
    public var banner: String? {
        guard let old = transactions.banner else { return userData.banner }
        // The certificate is what to act on: another error of the transactions does not hide it.
        if !Self.isCertificate(transactions.error), Self.isCertificate(userData.error), let own = userData.banner {
            return "\(old) \(own)"
        }
        guard let error = userData.error, userData.hasPendingCategoryEdits, userData.queueIsSaved else { return old }
        switch error {
        case .certificateRequired, .certificateRefused:
            return old + " Your changes are kept and sent once the certificate is accepted."
        default:
            return old + " Your changes are kept and sent again at the next refresh."
        }
    }

    /// Said while changes made here could not be written on the phone (disk full); nil otherwise.
    public var unsavedNotice: String? {
        userData.hasPendingCategoryEdits && !userData.queueIsSaved
            ? "Your changes could not be kept on this iPhone: they are lost if the app closes before they sync." : nil
    }

    /// The backend answered that the certificate is missing or refused: the fix is in the settings (#38).
    public var needsCertificate: Bool {
        Self.isCertificate(transactions.error) || Self.isCertificate(userData.error)
    }

    private static func isCertificate(_ error: APIError?) -> Bool {
        switch error {
        case .certificateRequired?, .certificateRefused?: true
        default: false
        }
    }

    /// When the transactions were last brought up to date.
    public var lastSyncedAt: Date? { transactions.lastSyncedAt }

    /// The user data is known and holds no category: everything is "Uncategorised", and the screen says what to do.
    public var showsFirstCategoryHint: Bool {
        userData.hasCategoryData && userData.categoryBook.categories.isEmpty
    }

    public var categoryBook: CategoryBook { userData.categoryBook }

    /// Pulls the transactions and the user data. The accounts are the Summary's: it refreshes them.
    public func refresh() async {
        // What the phone holds first: the answers may take as long as their timeout.
        readEnvelopes()
        readScopeIfNeeded()
        follow()
        // Side by side: neither waits for the other.
        let feed = Task { await transactions.refresh() }
        await userData.refresh()
        await feed.value
        hasTried = true
        await settled()
    }

    // MARK: Accounts counted (#37)

    /// The ids of the accounts in the figures; nil while the accounts are not known.
    private var counted: Set<Int>? {
        accounts().map { scope.accountIDs(among: $0, category: envelope) }
    }

    /// The accounts and their switches; nil while they are not known.
    public var accountChoice: SpendingAccounts? {
        accounts().map { SpendingAccounts(accounts: $0, scope: scope, envelope: envelope) }
    }

    /// Counts an account or leaves it out: applied at once and kept on this phone.
    /// - Returns: false when nothing changed: the last account counted stays, or the setup changed meanwhile.
    @discardableResult
    public func setAccount(_ id: Int, counted isCounted: Bool) -> Bool {
        guard isCurrent(), let all = accounts() else { return false }
        if !isCounted, counted == [id] { return false }
        let envelopes = Dictionary(all.map { ($0.id, envelope($0)) }, uniquingKeysWith: { $1 })
        change { scope in
            scope.setAccount(id, included: isCounted, among: all) { envelopes[$0.id] ?? .toClassify }
        }
        return true
    }

    /// Back to every account but the investment accounts.
    public func resetAccounts() {
        guard isCurrent() else { return }
        change { $0.accounts = .withoutInvestments() }
    }

    /// Said while the last choice of accounts is not on disk; nil otherwise.
    public var accountsNotice: String? {
        scopeIsSaved
            ? nil : "Your choice of accounts could not be kept on this iPhone: it is lost when the app closes."
    }

    private func change(_ change: @escaping (inout AnalysisScope) -> Void) {
        readScopeIfNeeded()
        change(&scope)
        if !scopeWasRead { unsaved.append(change) }
        scopeIsSaved = scopeWasRead && scopeStore.save(scope)
    }

    /// The file may be locked at launch (complete Data Protection): read again until it answers, then the choices made
    /// meanwhile are made on it.
    private func readScopeIfNeeded() {
        guard !scopeWasRead else {
            if !scopeIsSaved, isCurrent() { scopeIsSaved = scopeStore.save(scope) }
            return
        }
        var stored = AnalysisScope(accounts: .withoutInvestments())
        switch scopeStore.load() {
        case .unavailable: return
        case .absent: break
        // This screen never stores "all": it is what an unreadable part gives.
        case .stored(let kept): if kept.accounts != .all { stored = kept }
        }
        scopeWasRead = true
        scope = replayed(on: stored)
        if !unsaved.isEmpty, isCurrent() { scopeIsSaved = scopeStore.save(scope) }
        unsaved = []
    }

    /// The choices made while the file was locked, made on what it holds. They were checked against other accounts: if
    /// together they leave none counted, those that would take the last one are skipped.
    private func replayed(on stored: AnalysisScope) -> AnalysisScope {
        func isEmpty(_ scope: AnalysisScope) -> Bool {
            accounts().map { scope.accountIDs(among: $0, category: envelope).isEmpty } ?? false
        }
        var all = stored
        for change in unsaved { change(&all) }
        guard isEmpty(all), !isEmpty(stored) else { return all }
        var kept = stored
        for change in unsaved {
            var next = kept
            change(&next)
            if !isEmpty(next) { kept = next }
        }
        return kept
    }

    // MARK: Categories

    /// Whether to offer the starter categories: the user data is known and holds none of them.
    public var offersStarterCategories: Bool {
        userData.hasCategoryData
            && StarterCategories.missing(in: userData.categoryBook).count == StarterCategories.all.count
    }

    /// Adds the starter categories that are not there, as edits like any other. Again: nothing.
    public func addStarterCategories() {
        let made = madeAt
        let edits = StarterCategories.missing(in: userData.categoryBook)
            .map { CategoryEdits.write($0, madeAt: made, newID: newID) }
        if !edits.isEmpty { userData.enqueue(edits) }
    }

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
        if refused.count > 1 {
            // A category refused takes along what was put in it: only the cause is said.
            let gone = refused.filter { $0.edit.kind == "category" }.map(\.edit.item)
            let causes = refused.filter { one in !gone.contains { $0 == one.edit.value } }
            let reasons = Set((causes.isEmpty ? refused : causes).map { Self.words($0.reason, many: true) })
            return "\(refused.count) category changes were not saved: \(reasons.sorted().joined(separator: "; ")). "
                + "The previous values are back."
        }
        return first.edit.kind == "transaction"
            ? "A category change was not saved: \(Self.words(first.reason)). The previous category is back."
            : "The category was not saved: \(Self.words(first.reason)). It is as it was before."
    }

    /// The backend's reasons in words (backend README › Categories and budgets), and those of `EditQueue.flush`.
    private static func words(_ reason: String, many: Bool = false) -> String {
        let it = many ? "them" : "it"
        return switch reason {
        case "unknown item": "the backend does not have this transaction any more"
        case "unknown category": "the backend does not have this category any more"
        case "unknown parent": "the backend does not have the parent category any more"
        case "unknown kind or field": "the backend does not know this setting; it may need an update"
        case "bad made_at": "the date of this iPhone looks wrong"
        case EditFlushReport.noClearAnswer: "the backend gave no clear answer"
        case "rejected": "the backend refused \(it)"
        case _ where reason.hasPrefix("HTTP "): "the backend could not take the request (\(reason))"
        default: "the backend refused \(it) (\(reason))"
        }
    }

    public func dismissRefusal() { userData.dismissRefusedCategoryEdits() }

    /// ISO 8601 with the user's offset (backend README, `POST /api/edits`).
    private var madeAt: String {
        now().formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone))
    }

    // MARK: The figures

    /// Everything the figures depend on.
    struct Inputs: Equatable, Sendable {
        let mirror: TransactionMirror
        let accounts: [Account]
        let counted: Set<Int>
        let period: SpendingPeriod
        let currency: String?
        let book: CategoryBook
        let today: LocalDay
    }

    /// The figures on screen: the last ones computed, kept until the next are ready.
    private var computed: (version: Int, analysis: SpendingAnalysis)?
    /// What `computed` was computed from.
    @ObservationIgnored private var computedInputs: Inputs?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var isFollowing = false
    /// The detail shown last: a redraw does not lay out hundreds of transactions again.
    @ObservationIgnored private var lastDetail:
        (version: Int, row: SpendingRowID, side: SpendingSide, detail: SpendingDetail?)?
    @ObservationIgnored private let compute: @Sendable (Inputs) async -> SpendingAnalysis

    /// Off the main actor: reading a year of transactions and pairing the transfers takes several frames.
    nonisolated static func analyse(_ inputs: Inputs) async -> SpendingAnalysis {
        await Task.detached(priority: .userInitiated) {
            SpendingAnalysis(
                transactions: inputs.mirror.transactions, accounts: inputs.accounts, counted: inputs.counted,
                period: inputs.period,
                book: inputs.book, currency: inputs.currency, today: inputs.today)
        }.value
    }

    /// nil while the accounts are not known, or no transaction was ever loaded: the figures of an empty phone would
    /// show as an empty month between the first answer and the first real figures.
    private var inputs: Inputs? {
        guard !transactions.mirror.isEmpty || transactions.lastSyncedAt != nil, let accounts = accounts() else {
            return nil
        }
        return Inputs(
            mirror: transactions.mirror, accounts: accounts,
            counted: scope.accountIDs(among: accounts, category: envelope), period: period, currency: currency,
            book: userData.categoryBook, today: LocalDay(now(), in: timeZone))
    }

    /// Computes what changed, and again at every later change of the inputs: the period, an edit, a pull.
    private func follow() {
        update()
        guard !isFollowing else { return }
        isFollowing = true
        withObservationTracking {
            _ = inputs
        } onChange: { [weak self] in
            // Called before the change is made: read it afterwards.
            Task { @MainActor in
                self?.isFollowing = false
                self?.follow()
            }
        }
    }

    /// One computation at a time. A result that is out of date when it lands is dropped and the current one computed.
    private func update() {
        guard worker == nil, isCurrent(), inputs != computedInputs else { return }
        let compute = compute
        worker = Task { [weak self] in
            while let wanted = self?.inputs, wanted != self?.computedInputs {
                let analysis = await compute(wanted)
                guard let self, self.isCurrent() else { break }
                guard wanted == self.inputs else { continue }
                self.computedInputs = wanted
                self.computed = ((self.computed?.version ?? 0) + 1, analysis)
            }
            self?.worker = nil
        }
    }

    /// Waits until the figures are those of the current inputs.
    func settled() async {
        follow()
        while let worker { await worker.value }
    }
}
