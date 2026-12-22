import Foundation

/// Everything the phone keeps of the bank data, in one place (CLAUDE.md › On-device data). A store added later joins
/// one of the two lists, so no caller can forget it. The classification (`FileClassificationStore`) is in neither, on
/// purpose: it is the user's input, not bank data, and it is still there when a certificate is imported again (#32).
public enum OnDeviceBankData {
    /// What the backend gave: goes with the certificate and when the backend address changes.
    public static func wipeBackendData(in directory: URL) {
        FileSummaryCache(directory: directory).clear()
        FileBalanceHistoryStore(directory: directory).clear()
        FileTransactionMirrorStore(directory: directory).clear()
        FileUserDataStore(directory: directory).clear()
    }

    /// Everything: the certificate is gone. The account order, the accounts counted in the spending and the edits not
    /// sent yet are the user's own, so they go only here. After an address change `EditQueue` holds the edits until the user says where they go.
    public static func wipe(in directory: URL) {
        wipeBackendData(in: directory)
        FileAccountOrderStore(directory: directory).wipe()
        FileAnalysisScopeStore(directory: directory).clear()
        FileEditQueueStore(directory: directory).clear()
    }
}
