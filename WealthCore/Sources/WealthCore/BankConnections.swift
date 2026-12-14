import Foundation
import Observation

/// The redirect URI the Powens webview returns to, `patrimoine://powens-callback` (registered in the Powens console;
/// backend README › "Run your own", step 5), and what its query means.
///
/// Callback parameters, Powens "Webview" reference (https://docs.powens.com/api-reference/overview/webview, read
/// 2026-12-09): `connect` adds `connection_id` on success; `reconnect` and `manage` add no parameter on success (only
/// `state`, which the backend does not send); an error adds `error`, "a lowercase string error code", and
/// `error_description`, "not intended for user display"; `access_denied` means "the user explicitly cancelled the
/// flow"; integrators must "always fallback to a generic case for unknown codes".
public enum PowensCallback {
    public static let scheme = "patrimoine"
    public static let host = "powens-callback"

    public enum Outcome: Equatable, Sendable {
        /// The flow ended normally; `connectionID` only after `connect`, and only if it is an integer.
        case completed(connectionID: Int?)
        /// The user cancelled in the webview (`access_denied`).
        case cancelled
        /// Powens reported an error. `code` is nil when the callback is not ours or the code does not look like a
        /// Powens code: it is shown to the user, so nothing else (a description, a name) may get through.
        case failed(code: String?)
    }

    public static func parse(_ url: URL) -> Outcome {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == scheme, parts.host?.lowercased() == host,
            parts.path.isEmpty || parts.path == "/",
            // Exactly `patrimoine://powens-callback`: no user, password or port in front of the host.
            parts.user == nil, parts.password == nil, parts.port == nil
        else { return .failed(code: nil) }
        let items = parts.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" }) {
            let code = (error.value ?? "").lowercased()
            if code == "access_denied" { return .cancelled }
            return .failed(code: isPowensCode(code) ? code : nil)
        }
        // Powens ids are positive integers written with digits only ("+3", "0", "-5" are not ids). `isNumber` only
        // refuses a sign: `Int(String)` already refuses non-ASCII digits.
        let id = items.first(where: { $0.name == "connection_id" })?.value
            .flatMap { value in value.allSatisfy(\.isNumber) ? Int(value) : nil }
            .flatMap { $0 > 0 ? $0 : nil }
        return .completed(connectionID: id)
    }

    /// Lowercase letters, digits and `_`, 1 to 64 characters: the shape of every documented code.
    private static func isPowensCode(_ code: String) -> Bool {
        !code.isEmpty && code.count <= 64
            && code.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }
    }
}

/// How the web authentication session ended, as the app reports it to `BankConnectionsModel`.
public enum WebSessionResult: Sendable {
    /// The browser was redirected to the callback scheme; the full URL, for `PowensCallback.parse`.
    case callback(URL)
    /// The user closed the browser sheet.
    case cancelled
    /// The session could not start or broke.
    case failed
}

/// One message for the user under the connection list.
public enum Notice: Equatable, Sendable {
    case info(String)
    case error(String)

    public var text: String {
        switch self {
        case .info(let text), .error(let text): text
        }
    }
}

/// State of the bank connections screen (#34): the connections from `GET /api/summary`, and the Powens webview flows
/// (add, repair, manage). A flow is: webview URL from the backend → web session → callback → `POST /api/sync` →
/// reload of the connection states. The data itself arrives later by webhook.
///
/// The webview URL holds a single-use code: it goes only to the session, never into a notice, a log or the state.
@MainActor
@Observable
public final class BankConnectionsModel {
    /// Where the running flow is; anything but `idle` blocks a new flow.
    public enum Phase: Equatable, Sendable {
        case idle
        /// Asking the backend for the webview URL.
        case preparing(WebviewFlow)
        /// The browser sheet is open.
        case inWebview(WebviewFlow)
        /// Asking the backend to sync, then reloading the states.
        case syncing
    }

    /// Connections in backend order, with their Powens state (`Connection.needsAttention`).
    public private(set) var connections: [Connection] = []
    public private(set) var phase: Phase = .idle
    /// A connection reload is in flight.
    public var isLoading: Bool { loadsInFlight > 0 }
    /// Outcome of the last flow or load; nil when there is nothing to say (user cancel, a load that recovered).
    /// Written only through `show(_:fromLoad:)`.
    public private(set) var notice: Notice?
    /// The notice is a load error: the only kind a later successful load may clear. A flow outcome (a backend
    /// error, a Powens code, "Syncing") stays until the next flow, whatever loads run meanwhile.
    private var noticeIsLoadError = false
    /// The add that completed but is not in the list yet, shared with the summary and outliving this screen (#109).
    public let pending: PendingBankAdd

    /// Set only together with the "The bank was not added." notice (an add that ended without a completed callback):
    /// the flow to offer again with a Retry button (#109). Any other notice, a load error included, clears it.
    public private(set) var retry: WebviewFlow?

    /// Called after every successful load of the connections (a screen's own, or a poll tick), on the main actor. The
    /// screen of one bank watches its connection's sync with it (#123). One slot: the screen that sets it clears it.
    public var didLoad: (@MainActor () -> Void)?

    private let client: APIClient
    private let pollInterval: Duration
    private let maxPolls: Int
    private let pause: @Sendable (Duration) async -> Void
    /// The only task that loads on its own or polls; starting another cancels this one.
    private var pollTask: Task<Void, Never>?
    /// How many screens show this model (Banks, and the screen of one bank pushed over it, #123). The model owns this,
    /// so no path (a load started by the view, a flow ending, a poll tick) can start or continue polling once the last
    /// screen is left. A count, not a flag: on a push SwiftUI may call the new screen's `appear()` before the old
    /// one's `disappear()`. A model starts with one viewer: its screen is the only thing that runs it.
    private var viewers = 1
    /// Whether any screen has called `appear()` or `disappear()` yet: the first call takes over the implicit viewer
    /// the model starts with, so the first `appear()` makes one viewer, not two.
    private var lifecycleStarted = false
    private var isVisible: Bool { viewers > 0 }
    /// Each load takes the next number and is applied only if it is still the latest when its answer lands.
    private var generation = 0
    /// A list was loaded at least once: before that, `connections` is empty because nothing was asked, not because
    /// the user has no bank.
    private var hasLoaded = false
    private var loadsInFlight = 0

    /// - Parameters:
    ///   - pollInterval: wait between two summary reloads while a connection is syncing (#109).
    ///   - maxPolls: reloads after which the polling gives up, so a flag that never drops cannot poll forever. At 5 s
    ///     and 36 tries, three minutes: the backend's own flag is bounded by a timeout (backend #53).
    ///   - pause: the wait itself; tests inject one that returns at once.
    ///   - pending: the pending add, shared with the summary model.
    public init(
        client: APIClient, pollInterval: Duration = .seconds(5), maxPolls: Int = 36,
        pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        pending: PendingBankAdd = PendingBankAdd()
    ) {
        self.client = client
        self.pollInterval = pollInterval
        self.maxPolls = maxPolls
        self.pause = pause
        self.pending = pending
    }

    // MARK: Screen lifecycle

    /// The screen appeared: reload, then watch the syncing connections.
    public func appear() {
        if lifecycleStarted { viewers += 1 }
        lifecycleStarted = true
        pollTask?.cancel()
        pollTask = Task { [weak self] in await self?.refresh() }
    }

    /// A screen was left. Once the last one is, no load result starts or continues a poll from here on. The pending
    /// add stays. Never below zero.
    public func disappear() {
        lifecycleStarted = true
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        pollTask?.cancel()
        pollTask = nil
    }

    /// Reloads the connections. On failure the last list stays and the notice says why.
    public func load() async {
        applyLoad(await reload())
    }

    /// `load()`, then polling if a connection is syncing and the screen is still on show.
    public func refresh() async {
        await load()
        startPollingIfSyncing()
    }

    private func applyLoad(_ result: ReloadResult) {
        switch result {
        case .failed(let error): show(.error(Self.message(for: error)), fromLoad: true)
        // A load error describes a list that is now fresh; any other notice is not the load's to clear.
        case .loaded:
            if noticeIsLoadError { show(nil) }
            settlePending()
            didLoad?()
        // Nothing was reloaded (cancelled, or an older load that a newer one replaced): whatever the notice says holds.
        case .cancelled: break
        }
    }

    private func settlePending() {
        switch pending.settle(listed: connections.map(\.id)) {
        case .expired: show(.info(Self.notVisibleYet))
        // The expired add's bank is listed now: the notice that said it was not is no longer true.
        case .listed: if notice == .info(Self.notVisibleYet) { show(nil) }
        case .none: break
        }
    }

    static let notVisibleYet = "The bank is not visible yet. Pull down to refresh in a few minutes."

    /// True while the backend reports a connection as syncing (`Connection.syncing`).
    public var isAnySyncing: Bool { connections.contains(where: \.syncing) }

    private var needsWatching: Bool { isAnySyncing || pending.entry != nil }

    /// Starts reloading the summary every `pollInterval` while a connection is syncing or an added bank is not listed
    /// yet, at most `maxPolls` times. Does nothing when the screen is not on show or nothing needs watching. The task
    /// holds the model weakly between two reloads.
    public func startPollingIfSyncing() {
        pollTask?.cancel()
        pollTask = nil
        guard isVisible, needsWatching else { return }
        let (interval, bound, pause) = (pollInterval, maxPolls, pause)
        pollTask = Task { [weak self] in
            for _ in 0..<bound {
                guard let model = self, model.isVisible, model.needsWatching else { return }
                await pause(interval)
                guard !Task.isCancelled, let model = self, model.isVisible else { return }
                let result = await model.reload()
                guard !Task.isCancelled, model.isVisible else { return }
                model.applyLoad(result)
            }
            guard !Task.isCancelled, let model = self, model.isVisible, model.pending.entry != nil else { return }
            // Gave up: the bank never showed up in the list.
            model.pending.clear()
            model.show(.info(Self.notVisibleYet))
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Waits for the polling, and for the one a load started after it, to end; for tests.
    public func finishPolling() async {
        var last: Task<Void, Never>?
        while let task = pollTask, task != last {
            last = task
            await task.value
        }
    }

    private func show(_ value: Notice?, fromLoad: Bool = false) {
        notice = value
        noticeIsLoadError = fromLoad
        retry = nil
    }

    /// Runs one webview flow. Ignored while another flow runs, so two sessions never overlap.
    /// - Parameter session: opens the URL in a web authentication session and waits for its end.
    public func run(_ flow: WebviewFlow, session: (URL) async -> WebSessionResult) async {
        guard phase == .idle else { return }
        show(nil)
        stopPolling()
        // nil when no list ever loaded: an id in the first reload could then be an old bank (#125).
        let knownIDs = hasLoaded ? Set(connections.map(\.id)) : nil
        phase = .preparing(flow)
        defer { phase = .idle }

        let url: URL
        do throws(APIError) {
            url = try await client.webviewURL(flow)
        } catch .cancelled {
            return
        } catch {
            show(.error(Self.message(for: error)))
            return
        }

        phase = .inWebview(flow)
        let callback: URL
        switch await session(url) {
        case .cancelled:
            notAdded(flow)
            return
        case .failed:
            show(.error("The bank page could not be opened. Try again."))
            return
        case .callback(let value): callback = value
        }

        switch PowensCallback.parse(callback) {
        case .cancelled:
            notAdded(flow)
            return
        case .failed(let code):
            show(.error(Self.message(forPowensCode: code)))
            // A failed reconnect may still have changed the connection state.
            await reload()
        case .completed(let connectionID):
            switch flow {
            case .connect:
                // No sync call: the backend lists the new connection as syncing by itself (decision banks.syncing).
                show(.info("Syncing: the data will appear in a few minutes."))
            case .reconnect:
                // Asks the backend to sync, so the repaired connection is listed as syncing (backend review #62).
                // A failed sync call alone stays silent; the reload below says if the backend is down.
                phase = .syncing
                do throws(APIError) {
                    _ = try await client.sync()
                    show(.info("Syncing: the data will appear in a few minutes."))
                } catch {}
            case .manage:
                break
            }
            applyLoad(await reload())
            if case .connect = flow {
                pending.begin(connectionID: connectionID, knownIDs: knownIDs)
                settlePending()
            }
            startPollingIfSyncing()
        }
    }

    /// The user left the bank page without finishing. Only an add says so (#109): a repair or a manage that is
    /// cancelled changes nothing the user is waiting for.
    private func notAdded(_ flow: WebviewFlow) {
        guard flow == .connect else { return }
        show(.info("The bank was not added."))
        retry = flow
    }

    private enum ReloadResult {
        case loaded
        case cancelled
        case failed(APIError)
    }

    /// Fetches the connections; returns the outcome instead of showing it, so a flow keeps its own notice. An answer
    /// that lands after a newer load started is dropped.
    @discardableResult
    private func reload() async -> ReloadResult {
        generation += 1
        let mine = generation
        loadsInFlight += 1
        defer { loadsInFlight -= 1 }
        do throws(APIError) {
            let loaded = try await client.summary().connections
            guard mine == generation else { return .cancelled }
            connections = loaded
            hasLoaded = true
            return .loaded
        } catch .cancelled {
            return .cancelled
        } catch {
            guard mine == generation else { return .cancelled }
            return .failed(error)
        }
    }

    /// The wording is `APIError.userMessage`, shared with the summary (one sentence per error, never a body, a URL or a
    /// host). Only the webview and sync routes add what 502 and 503 mean there: they call Powens.
    static func message(for error: APIError) -> String {
        guard case .server(let route, let status) = error, route.hasPrefix("/api/webview/") || route == "/api/sync"
        else { return error.userMessage }
        switch status {
        case 502:
            // The backend answers 502 when its Powens call fails (ios-app_wealth-suite_backend
            // `app/powens_webhook/server.py` › `api_webview`, `api_sync`, at 88fa113).
            return "The backend could not reach Powens (HTTP 502). Try again later."
        case 503:
            // Issue #34 › error behaviours: 503 is "Powens not configured" on the backend. These routes do not send it
            // at 5be1333; a later backend may.
            return "Powens is not configured on the backend yet (HTTP 503)."
        default: return error.userMessage
        }
    }

    /// The code is shown as is (it passed `PowensCallback`'s check); unknown codes fall back to a generic sentence.
    static func message(forPowensCode code: String?) -> String {
        switch code {
        case nil: "The bank page returned an answer the app cannot read. Try again."
        case "tos_declined": "The terms of service were not accepted, so no bank was added (tos_declined)."
        case let code?: "Powens reported an error (\(code)). Try again later."
        }
    }
}
