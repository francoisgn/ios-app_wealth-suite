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
        // Powens ids are positive integers written with digits only ("+3", "0", "-5" are not ids).
        let id = items.first(where: { $0.name == "connection_id" })?.value
            .flatMap { value in value.allSatisfy(\.isASCII) && value.allSatisfy(\.isNumber) ? Int(value) : nil }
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
    public private(set) var isLoading = false
    /// Outcome of the last flow or load; nil when there is nothing to say (success of a load, user cancel).
    public private(set) var notice: Notice?

    private let client: APIClient

    public init(client: APIClient) { self.client = client }

    /// Reloads the connections. On failure the last list stays and the notice says why.
    public func load() async {
        // A load that succeeds leaves nothing to say: an earlier load error would describe a list that is gone.
        if let error = await reload() { notice = .error(Self.message(for: error)) } else { notice = nil }
    }

    /// Runs one webview flow. Ignored while another flow runs, so two sessions never overlap.
    /// - Parameter session: opens the URL in a web authentication session and waits for its end.
    public func run(_ flow: WebviewFlow, session: (URL) async -> WebSessionResult) async {
        guard phase == .idle else { return }
        notice = nil
        phase = .preparing(flow)
        defer { phase = .idle }

        let url: URL
        do throws(APIError) {
            url = try await client.webviewURL(flow)
        } catch .cancelled {
            return
        } catch {
            notice = .error(Self.message(for: error))
            return
        }

        phase = .inWebview(flow)
        let callback: URL
        switch await session(url) {
        case .cancelled: return
        case .failed:
            notice = .error("The bank page could not be opened. Try again.")
            return
        case .callback(let value): callback = value
        }

        switch PowensCallback.parse(callback) {
        case .cancelled:
            return
        case .failed(let code):
            notice = .error(Self.message(forPowensCode: code))
            // A failed reconnect may still have changed the connection state.
            _ = await reload()
        case .completed:
            phase = .syncing
            do throws(APIError) {
                _ = try await client.sync()
                notice = .info("Syncing: the data will appear in a few minutes.")
            } catch .cancelled {
            } catch {
                let reason = Self.message(for: error)
                notice = .error(
                    "The bank page is done, but the refresh could not start: \(reason.prefix(1).lowercased())\(reason.dropFirst())"
                )
            }
            _ = await reload()
        }
    }

    /// Fetches the connections; returns the error instead of showing it, so a flow keeps its own notice.
    private func reload() async -> APIError? {
        isLoading = true
        defer { isLoading = false }
        do throws(APIError) {
            connections = try await client.summary().connections
            return nil
        } catch .cancelled {
            return nil
        } catch {
            return error
        }
    }

    /// One sentence per error: what happened and what to do. Never a body, a URL or a host.
    static func message(for error: APIError) -> String {
        switch error {
        case .certificateRequired: "No client certificate on this iPhone. Import your .p12 first."
        case .certificateRefused: "The backend refused this iPhone's certificate. Import a valid .p12."
        case .unreachable: "Backend unreachable. Check the network and try again."
        case .timedOut: "The backend did not answer in time. Try again."
        case .serverCertificateInvalid: "The backend's certificate is not trusted. Check its domain and certificate."
        case .secureConnectionFailed: "Secure connection to the backend failed."
        case .cancelled: "Cancelled."
        case .protocolFailure: "The backend answered in a way the app does not understand."
        case .server(_, 502):
            // The backend answers 502 when its Powens call fails (ios-app_wealth-suite_backend
            // `app/powens_webhook/server.py` › `api_webview`, `api_sync`, at 88fa113).
            "The backend could not reach Powens (HTTP 502). Try again later."
        case .server(_, 503):
            // Issue #34 › error behaviours: 503 is "Powens not configured" on the backend. These routes do not send it
            // at 5be1333; a later backend may.
            "Powens is not configured on the backend yet (HTTP 503)."
        case .server(_, let status): "The backend returned an error (HTTP \(status))."
        case .badResponse: "The backend's answer could not be read. Is the app up to date?"
        case .invalidBaseURL: "The backend address must start with https://."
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
