import Foundation
import Observation

/// State of the real-estate screens (#144): the user's properties (`UserDataModel`) with the accounts of the summary,
/// the form, and the past of a property. Nothing is stored here: an edit goes through the queue of the user data, so it
/// shows at once, offline included, and a refused one gives the previous state back.
@MainActor
@Observable
public final class RealEstateModel {
    /// Why the past values are missing or old; nil once they are read.
    public var historyNotice: String? {
        if let changesNotice { return changesNotice }
        guard balances.isAvailable else {
            return "Your backend does not serve the past balances: it may need an update."
        }
        // Read live: the balances are also refreshed by the net worth history, before or after this model's reading.
        return balances.error.map { "The past balances could not be loaded: \($0.userMessage)" }
    }
    private var changesNotice: String?
    /// What the list and every property show; the worth tile counts the user's own part whatever it is (#174).
    public var scope = PropertyScope.mine

    private var changes = PropertyChanges()
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var loadsAgain = false
    private let client: APIClient
    private let userData: UserDataModel
    private let accounts: @MainActor () -> [Account]?
    private let balances: NetWorthHistoryModel
    private let locale: Locale
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date
    private let isCurrent: @MainActor () -> Bool

    /// - Parameters:
    ///   - accounts: the summary's, nil while the phone does not know them.
    ///   - history: for the balances it keeps.
    public init(
        client: APIClient, userData: UserDataModel, accounts: @escaping @MainActor () -> [Account]?,
        history: NetWorthHistoryModel, locale: Locale = .current, timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = Date.init, isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        self.client = client
        self.userData = userData
        self.accounts = accounts
        balances = history
        self.locale = locale
        self.timeZone = timeZone
        self.now = now
        self.isCurrent = isCurrent
    }

    // MARK: Reading

    public var presentation: RealEstatePresentation {
        RealEstatePresentation(
            userData.propertyBook, accounts: accounts(), creditTypes: userData.creditTypes, locale: locale,
            scope: scope)
    }

    /// nil once the property is deleted, or refused by the backend.
    public func card(_ id: String) -> PropertyCard? {
        userData.propertyBook[id].map { PropertyCard($0, accounts: accounts(), locale: locale, scope: scope) }
    }

    /// The last change of this property is on this phone and not yet on the backend.
    public func isWaiting(_ id: String) -> Bool { userData.isPending(Property.key(id)) }

    private var rejected: [UserDataModel.Rejection] { userData.rejections.filter { $0.edit.kind == "property" } }

    private static let unknownKind = "unknown kind or field"

    /// The backend is from before the properties (its #72): said in place of the list's own text; no property can be
    /// added until it is updated, or the message dismissed to try again.
    public var unsupportedNotice: String? {
        !userData.isAvailable || rejected.contains { $0.reason == Self.unknownKind }
            ? "Properties cannot be saved yet: your backend needs an update." : nil
    }

    /// One sentence per change the backend refused, naming the property.
    public var refusals: [String] {
        rejected.filter { $0.reason != Self.unknownKind }.map { rejection in
            var name = "A property"
            if case .string(let id) = rejection.edit.item {
                name =
                    Property(id: id, value: rejection.edit.value)?.label ?? userData.propertyBook[id]?.label ?? name
            }
            return "\(name) was not saved: \(Self.words(rejection.reason))."
        }
    }

    /// Whether `dismissRefusals` has something to take away.
    public var canDismiss: Bool { !rejected.isEmpty }

    public func dismissRefusals() {
        for rejection in rejected { userData.dismissRejection(for: rejection.key) }
    }

    /// The backend's reasons in words (backend README › Properties).
    private static func words(_ reason: String) -> String {
        switch reason {
        case "credit already on another property": "one of its credits is already set against another property"
        case "unknown account": "the backend does not have one of its credits any more"
        case "not a credit": "the backend does not take one of its accounts for a credit"
        case "unknown key": "your backend does not know shares yet, it needs an update"
        case "bad made_at": "the date of this iPhone looks wrong"
        case EditFlushReport.noClearAnswer: "the backend gave no clear answer"
        default: "the backend refused it (\(reason))"
        }
    }

    // MARK: The form

    /// A new property (nil), or this one as it is now.
    public func draft(_ id: String?) -> PropertyDraft {
        if let property = id.flatMap({ userData.propertyBook[$0] }) { return PropertyDraft(property, locale: locale) }
        return PropertyDraft(id: UUID().uuidString, currency: currencies.first ?? "EUR", locale: locale)
    }

    /// The currencies to choose from: those of the accounts, the most used first, then the locale's own.
    public var currencies: [String] {
        let counts = Dictionary(grouping: (accounts() ?? []).compactMap(\.currency), by: { $0 }).mapValues(\.count)
        let used = counts.keys.filter(ManualItem.isCurrencyCode)
            .sorted { (-(counts[$0] ?? 0), $0) < (-(counts[$1] ?? 0), $1) }
        let own = locale.currency?.identifier
        return used + [own].compactMap { $0 }.filter { ManualItem.isCurrencyCode($0) && !used.contains($0) }
    }

    /// The credits the form lists: the mortgages (the user's type first, else the bank's) on no other property, and
    /// those already chosen in the form, whatever their type, so that they can be taken off.
    public func offeredCredits(for draft: PropertyDraft) -> [AccountsPresentation.Row] {
        let book = userData.propertyBook
        let types = userData.creditTypes
        let stored = Set(book[draft.id]?.credits ?? [])
        return (accounts() ?? []).filter { account in
            if draft.credits.contains(account.id) || stored.contains(account.id) { return true }
            return !account.disabled && account.isMortgage(types) && book.holder(of: account.id) == nil
        }
        .sorted { $0.id < $1.id }
        .map { AccountsPresentation.row($0, locale) }
    }

    /// Saves the form: shown at once, sent when possible. False, and nothing queued, when a field has a problem or a
    /// credit has been set against another property meanwhile.
    @discardableResult
    public func save(_ draft: PropertyDraft) -> Bool {
        guard isCurrent(), var property = draft.property else { return false }
        let book = userData.propertyBook
        guard property.credits.allSatisfy({ [nil, property.id].contains(book.holder(of: $0)?.id) }) else {
            return false
        }
        if let known = accounts().map({ Set($0.map(\.id)) }) {
            // The backend refuses a property that names a credit it does not hold any more.
            property.credits.removeAll { !known.contains($0) }
        }
        if book[property.id] != property { userData.set(property.json, for: Property.key(property.id)) }
        return true
    }

    /// Deletes the property; its credits are free again.
    public func delete(_ id: String) { userData.clear(Property.key(id)) }

    // MARK: The past

    /// The curves of a property: what the backend traced, then the edits still on this phone; nil once it is deleted.
    public func history(of id: String) -> PropertyHistory? {
        guard let property = userData.propertyBook[id] else { return nil }
        // Only a value of this phone has its `made_at` here (`UserDataRow.madeAt`).
        let local = userData.rows.filter { $0.kind == "property" && $0.madeAt != nil }
        return PropertyHistory(
            property, changes: changes.rows + local, observations: balances.observations, now: now(),
            timeZone: timeZone, scope: scope)
    }

    private nonisolated static func pull(_ client: APIClient, into changes: inout PropertyChanges)
        async throws(APIError)
    {
        try await changes.pull { cursor throws(APIError) in try await client.userDataHistory(after: cursor) }
    }

    /// Pull to refresh: sends the changes that wait, then reads the past.
    public func refresh() async {
        await userData.sync()
        await refreshHistory()
    }

    /// Reads the changes and the balances the phone does not have yet. Called while a reading runs, it waits for it and
    /// for one more: an edit applied meanwhile is in the second.
    public func refreshHistory() async {
        if let loading {
            loadsAgain = true
            await loading.value
            return
        }
        // Its own task: the screen's is cancelled when the edit it shows is applied, just when there is more to read.
        let task = Task {
            repeat {
                loadsAgain = false
                await loadHistory()
            } while loadsAgain && isCurrent()
            loading = nil
        }
        loading = task
        await task.value
    }

    private func loadHistory() async {
        await balances.refresh()
        var state = changes
        var failure: APIError?
        do throws(APIError) {
            try await Self.pull(client, into: &state)
        } catch {
            failure = error
        }
        guard isCurrent() else { return }
        changes = state
        switch failure {
        case nil: changesNotice = nil
        case .cancelled: break
        case .server(PropertyChanges.route, 404):
            changesNotice = "Your backend does not serve the past values: it may need an update."
        case .some(let failure): changesNotice = "The past values could not be loaded: \(failure.userMessage)"
        }
    }
}
