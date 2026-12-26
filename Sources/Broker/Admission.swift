import Foundation

/// The agents the person has connected, by name. Any other is turned away, whoever signed it.
public final class Admission {
    private let lock = NSLock()
    private var names: Set<String>

    public init(_ names: [String]) { self.names = Set(names) }

    public func admits(_ agent: String) -> Bool { lock.withLock { names.contains(agent) } }
    public func admit(_ agent: String) { lock.withLock { _ = names.insert(agent) } }
    public func remove(_ agent: String) { lock.withLock { _ = names.remove(agent) } }
}
