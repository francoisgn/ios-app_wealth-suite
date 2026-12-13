import Foundation

/// A connection state in words for the summary screen: what it means, and whether the user has to act.
public struct ConnectionStatus: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The user must act (re-authenticate, validate, fix the account at the bank).
        case userAction
        /// Temporary or on the bank's side: the sync retries on its own.
        case retry
        /// Nothing the user can do and no retry to promise: `notSupported`, or a state the app does not know.
        case other
    }

    public let kind: Kind
    /// A sentence for a person; never the raw code.
    public let text: String
    /// The raw Powens state, for the VoiceOver hint or a detail view only.
    public let code: String

    public var accessibilityHint: String { "Powens state: \(code)" }
}

/// A connection with a state to show, ready for the summary screen.
public struct ConnectionProblem: Equatable, Sendable, Identifiable {
    public let id: Int
    public let name: String
    public let status: ConnectionStatus
}

extension Connection {
    /// Powens `ConnectionState` values, lowercased (the docs write both `wrongpass` and `wrongPass`), with their
    /// kind and wording. Source: https://docs.powens.com/api-reference/user-connections/connections.md (section
    /// "ConnectionState values"); a value not listed there is unknown, as the docs ask ("a non-resolvable generic
    /// case for unknown values"). Same user-action set as `needsAttention`.
    private static let words: [String: (ConnectionStatus.Kind, String)] = [
        "scarequired": (.userAction, "Needs your action. Your bank asks you to confirm your identity again."),
        "webauthrequired": (.userAction, "Needs your action. Sign in to your bank again to resume the sync."),
        "additionalinformationneeded": (.userAction, "Needs your action. Your bank asks for an extra code or answer."),
        "decoupled": (.userAction, "Needs your action. Confirm the sync in your bank's app or on your device."),
        "actionneeded": (.userAction, "Needs your action. Your bank wants you to do something on its website."),
        "passwordexpired": (.userAction, "Needs your action. Your bank password has expired: change it at the bank."),
        "wrongpass": (.userAction, "Needs your action. Your bank refused the sign-in details: enter them again."),
        "validating": (.retry, "Your confirmation is being checked. This takes a moment."),
        "ratelimiting": (.retry, "The bank limits how often it can be synced. The sync retries on its own."),
        "websiteunavailable": (.retry, "The bank's website is unavailable. The sync retries on its own."),
        "bug": (.retry, "The sync hit an internal error."),
        "notsupported": (.other, "The sync does not support this bank source."),
    ]

    /// How to present this connection, nil when the last sync was successful (`state` and `error` null or empty), or
    /// while it is syncing (`syncStatus` says so instead).
    /// `state` and `error` (deprecated duplicate) are both read; one that needs the user wins, as in `needsAttention`.
    public var status: ConnectionStatus? {
        guard !syncing else { return nil }
        let codes = [state, error].compactMap { $0 }.filter { !$0.isEmpty }
        let statuses = codes.map { code -> ConnectionStatus in
            let entry = Self.words[code.lowercased()]
            return ConnectionStatus(
                kind: entry?.0 ?? .other, text: entry?.1 ?? "Sync problem at the bank.", code: code)
        }
        return statuses.first { $0.kind == .userAction } ?? statuses.first
    }
}

/// A connection the backend is syncing, ready for a row with a loading animation (#109, decision `banks.syncing`).
public struct SyncStatus: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// No data yet (`last_update` empty): the first sync after an add.
        case firstSync
        /// Data already shown, a refresh is running.
        case refresh
    }

    public let kind: Kind
    /// The line shown next to the animation, and read by VoiceOver.
    public let text: String
}

/// A syncing connection on the summary screen.
public struct ConnectionSyncing: Equatable, Sendable, Identifiable {
    public let id: Int
    public let name: String
    public let status: SyncStatus
}

extension Connection {
    /// nil when the connection is not syncing.
    public var syncStatus: SyncStatus? {
        guard syncing else { return nil }
        if lastUpdate?.isEmpty ?? true { return SyncStatus(kind: .firstSync, text: "First sync running…") }
        return SyncStatus(kind: .refresh, text: "Syncing…")
    }
}
