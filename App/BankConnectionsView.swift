import AuthenticationServices
import SwiftUI
import WealthCore

/// Bank connections (#34): the list with the ones that need attention, and the Powens webview flows to add a bank,
/// repair a connection and manage them all. The flow logic is `BankConnectionsModel` (WealthCore, tested on Linux).
///
/// The webview opens in SwiftUI's web authentication session (ASWebAuthenticationSession), not in
/// SFSafariViewController: the session watches for the callback scheme itself, "the browser detects that redirect,
/// dismisses itself, and returns the complete URL to the awaiting caller"
/// (https://developer.apple.com/documentation/authenticationservices/webauthenticationsession), and "only the
/// calling app's session receives the authentication callback, even when more than one app registers the same
/// callback URL scheme" (https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession),
/// so the app declares no `patrimoine` URL type and no `onOpenURL`. The callback is matched with
/// `.customScheme(_:)`, which "matches against URLs with the given custom scheme"
/// (https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession/callback/customscheme(_:)).
/// The session is ephemeral: it "doesn't share cookies or other browsing data with a person's normal browser session"
/// (https://developer.apple.com/documentation/authenticationservices/webauthenticationsession/browsersession/ephemeral);
/// the webview URL carries a single-use code, so nothing is lost by not keeping cookies.
/// The caller owns the `NavigationStack` (the summary pushes this screen, #47).
struct BankConnectionsView: View {
    let model: BankConnectionsModel
    /// Replaces the browser (fixtures only): returns a result at once, for screenshots of the states after a flow.
    var simulatedSession: ((URL) async -> WebSessionResult)?

    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    var body: some View {
        List {
            if let notice = model.notice {
                Section {
                    Label(notice.text, systemImage: notice.isError ? "exclamationmark.triangle" : "arrow.clockwise")
                        .foregroundStyle(notice.isError ? Theme.negative : Theme.text)
                    if let flow = model.retry {
                        Button("Retry") { start(flow) }
                            .disabled(model.phase != .idle)
                    }
                }
            }
            Section {
                if model.connections.isEmpty && model.pending.entry == nil {
                    Text(model.isLoading ? "Loading…" : "No bank connected yet.")
                        .foregroundStyle(Theme.textSecondary)
                }
                if model.pending.entry != nil {
                    // The add completed but the backend does not list the bank yet (#109).
                    HStack(spacing: 12) {
                        Text("Adding your bank…")
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 8)
                        ProgressView()
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                    .listRowBackground(Theme.surface)
                }
                ForEach(model.connections) { connection in
                    ConnectionRow(connection: connection, isBusy: model.phase != .idle) {
                        start(.reconnect(connectionID: connection.id))
                    }
                }
            } header: {
                Text("Connections")
            }
            Section {
                Button {
                    start(.connect)
                } label: {
                    Label("Add a bank", systemImage: "plus.circle")
                }
                Button {
                    start(.manage)
                } label: {
                    Label("Manage connections", systemImage: "slider.horizontal.3")
                }
            }
            .disabled(model.phase != .idle)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .tint(Theme.brass)
        .navigationTitle("Banks")
        .overlay {
            if model.phase != .idle {
                ProgressView(progressText)
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .refreshable { await model.refresh() }
        // The model owns the lifecycle: it loads and polls while the screen is on show, and nothing after it (#109).
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
    }

    private var progressText: String {
        switch model.phase {
        case .idle, .inWebview: ""
        case .preparing: "Preparing the bank page…"
        case .syncing: "Starting the refresh…"
        }
    }

    private func start(_ flow: WebviewFlow) {
        Task {
            await model.run(flow) { url in
                if let simulatedSession { return await simulatedSession(url) }
                do {
                    let callback = try await webAuthenticationSession.authenticate(
                        using: url, callback: .customScheme(PowensCallback.scheme), preferredBrowserSession: .ephemeral,
                        additionalHeaderFields: [:])
                    return .callback(callback)
                } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                    return .cancelled
                } catch {
                    // Not logged: the error may describe the URL, which holds the single-use code.
                    return .failed
                }
            }
        }
    }
}

/// One connection: bank name, last update, and a Repair button when it needs the user (`Connection.needsAttention`);
/// a tap on the row opens that bank's accounts (#123).
/// While the backend syncs it (`Connection.syncStatus`, #109) the row shows a loading animation and says "First sync
/// running…" or "Syncing…"; VoiceOver reads the bank name and that sentence as one element.
private struct ConnectionRow: View {
    let connection: Connection
    let isBusy: Bool
    let repair: () -> Void

    var body: some View {
        // The row opens the bank's accounts (#123, `BankAccountsView`). The Repair button inside it is an explicitly
        // styled (`.bordered`) button, so a tap on it repairs and does not navigate; the row's own tap navigates.
        NavigationLink(value: BankAccountsDestination(connectionID: connection.id)) {
            rowContent
        }
        .frame(minHeight: 44)
        .listRowBackground(Theme.surface)
        // VoiceOver reads the row as one link; Repair stays reachable in the actions rotor.
        .accessibilityActions {
            if connection.needsAttention && !isBusy { Button("Repair", action: repair) }
        }
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            // Name and status read as one VoiceOver element ("Bank name, First sync running…"); the Repair button
            // stays a separate one.
            VStack(alignment: .leading, spacing: 2) {
                Text(connection.connector ?? "Bank \(connection.id)")
                    .foregroundStyle(Theme.text)
                if let sync = connection.syncStatus {
                    Text(sync.text)
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.textSecondary)
                }
                if connection.needsAttention {
                    Text("Needs your action to sync again.")
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.warning)
                } else if connection.syncStatus == nil, let lastUpdate = connection.lastUpdate {
                    Text("Updated \(lastUpdate)")
                        .font(Theme.secondary)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if connection.syncStatus != nil {
                // The sentence next to the bank name carries the meaning; the spinner is decoration. A connection
                // that needs the user keeps its Repair button beside it.
                ProgressView()
                    .accessibilityHidden(true)
            }
            if connection.needsAttention {
                Button("Repair", action: repair)
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                    .accessibilityLabel("Repair \(connection.connector ?? "bank \(connection.id)")")
            }
        }
    }
}

extension Notice {
    fileprivate var isError: Bool {
        if case .error = self { return true }
        return false
    }
}
