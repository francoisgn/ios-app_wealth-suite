import Foundation

/// Outcome of reading a saved scope. A failed read is never a "nothing saved": the caller must not write over it.
public enum AnalysisScopeLoad: Equatable, Sendable {
    /// Nothing saved, or a file that is not a scope at all (the next `save` replaces it).
    case absent
    case stored(AnalysisScope)
    /// The file exists and could not be read (phone locked, I/O error).
    case unavailable
}

/// Where a screen's scope lives between launches (#37). On this phone only: the backend has no field for it yet.
public protocol AnalysisScopeStore: Sendable {
    func load() -> AnalysisScopeLoad
    /// - Returns: whether the scope is now on disk.
    func save(_ scope: AnalysisScope) -> Bool
}

/// The scope of the Spending screen: one JSON file (`AnalysisScope`'s versioned form), account ids only, written with
/// complete Data Protection and excluded from backups on iOS. It goes with the certificate, not when the address
/// changes: like the account order, it is the user's own, and an id the new backend does not have has no effect.
public struct FileAnalysisScopeStore: AnalysisScopeStore {
    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("spending-scope.json")
    }

    public func load() -> AnalysisScopeLoad {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return .absent
        } catch {
            // Not proof that there is none: a locked phone, a folder that cannot be read.
            return .unavailable
        }
        return (try? JSONDecoder().decode(AnalysisScope.self, from: data)).map { .stored($0) } ?? .absent
    }

    public func save(_ scope: AnalysisScope) -> Bool {
        if case .unavailable = load() { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(scope) else { return false }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
            guard (try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])) != nil else {
                return false
            }
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            return true
        #else
            return (try? data.write(to: fileURL, options: .atomic)) != nil
        #endif
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Kept in memory only: tests and fixtures.
public final class InMemoryAnalysisScopeStore: AnalysisScopeStore, @unchecked Sendable {
    private let lock = NSLock()
    private var scope: AnalysisScope?

    public init(_ scope: AnalysisScope? = nil) { self.scope = scope }

    public func load() -> AnalysisScopeLoad { lock.withLock { scope.map { .stored($0) } ?? .absent } }
    public func save(_ scope: AnalysisScope) -> Bool {
        lock.withLock { self.scope = scope }
        return true
    }
}
