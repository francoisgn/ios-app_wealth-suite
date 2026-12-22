import Foundation

/// Everything the phone keeps of the bank data, in one place (CLAUDE.md › On-device data). A store added later joins
/// one of the two lists, so no caller can forget it.
public enum OnDeviceBankData {
    /// What the backend gave: goes with the certificate and when the backend address changes.
    public static func wipeBackendData(in directory: URL) {
        FileSummaryCache(directory: directory).clear()
        FileBalanceHistoryStore(directory: directory).clear()
        FileTransactionMirrorStore(directory: directory).clear()
        FileUserDataStore(directory: directory).clear()
    }

    /// Everything: the certificate is gone. The account order and the edits not sent yet are the user's own, so they
    /// go only here: a backend that moved to another address still gets the edits.
    public static func wipe(in directory: URL) {
        wipeBackendData(in: directory)
        FileAccountOrderStore(directory: directory).wipe()
        FileEditQueueStore(directory: directory).clear()
    }
}
