import Foundation

/// Everything the phone keeps of the bank data, in one place (CLAUDE.md › On-device data): it goes with the
/// certificate, and with the backend address when that changes. A store added later joins this list, so no caller can
/// forget it.
public enum OnDeviceBankData {
    public static func wipe(in directory: URL) {
        FileSummaryCache(directory: directory).clear()
        FileBalanceHistoryStore(directory: directory).clear()
        FileAccountOrderStore(directory: directory).wipe()
    }
}
