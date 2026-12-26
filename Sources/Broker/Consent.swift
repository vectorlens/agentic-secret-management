import Foundation

public enum Breadth: CaseIterable { case items, vaults, everything }

public enum Period: Equatable {
    case once
    case session
    case hours(Int)

    /// Everything at once is offered for an hour at most.
    public static func choices(for breadth: Breadth) -> [Period] { breadth == .everything ? [.once, .hours(1)] : [.once, .session, .hours(8)] }
}

/// Given to one session. Kept in memory only.
struct Consent: Equatable {
    enum Scope: Equatable {
        case items(Set<String>)
        case vaults(Set<String>)
        case everything
    }
    var scope: Scope
    /// Nil until the session ends.
    var until: Date?

    func isValid(at now: Date) -> Bool { until.map { $0 > now } ?? true }

    func covers(_ item: ItemName, at now: Date) -> Bool {
        guard isValid(at: now) else { return false }
        return switch scope {
        case .items(let ids): ids.contains(item.id)
        case .vaults(let ids): ids.contains(item.vault.id)
        case .everything: true
        }
    }
}
