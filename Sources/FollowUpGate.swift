import Foundation

/// Lets one workflow's shortcut be followed by another's: "⌥⌘E, then 2".
///
/// A workflow set to wait for a second key holds back for `window` after its own shortcut is
/// let go, and does not run if another workflow's shortcut went down in that time. A press
/// just before its own also counts (`together`), so E and 2 hit at the same moment give the
/// same answer as E and then 2. The gate only follows presses; it knows nothing of what the
/// other workflow does.
struct FollowUpGate {
    /// How long a waiting workflow holds back after its shortcut is released.
    static let window: TimeInterval = 0.4
    /// How far before its own press another shortcut's press still counts as together with it.
    static let together: TimeInterval = 0.25

    private var lastPress: [UUID: Date] = [:]

    mutating func pressed(_ id: UUID, at time: Date = Date()) {
        lastPress[id] = time
    }

    /// The earliest press of another shortcut that counts as a follow-up to `id`'s latest press.
    func cutoff(for id: UUID, now: Date = Date()) -> Date {
        (lastPress[id] ?? now).addingTimeInterval(-Self.together)
    }

    /// Whether a shortcut other than `id`'s went down at or after `cutoff`.
    func followUp(after cutoff: Date, besides id: UUID) -> Bool {
        lastPress.contains { $0.key != id && $0.value >= cutoff }
    }
}
