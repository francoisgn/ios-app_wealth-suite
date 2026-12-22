import Foundation

/// A variable of a test double behind a lock. A transport is called off the main actor, by several models at once when
/// a session refreshes (the transactions, the user data…), while the test reads it: without the lock that is a data
/// race, and a crash when the value is an array or a dictionary. `x += 1` and `x.append(…)` are done under the lock.
@propertyWrapper
final class Guarded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(wrappedValue: Value) { value = wrappedValue }

    var wrappedValue: Value {
        get { lock.withLock { value } }
        _modify {
            lock.lock()
            defer { lock.unlock() }
            yield &value
        }
    }

    var projectedValue: Guarded<Value> { self }

    /// Several steps that belong together (check then change).
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.withLock { body(&value) }
    }
}
