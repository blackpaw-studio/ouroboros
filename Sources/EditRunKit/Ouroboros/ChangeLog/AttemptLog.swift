// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Follows the edit session and says how each attempt ended, for its entry in the change log. An attempt is one `EditID`,
/// so Retry after a failure is another one.
///
/// It ends when the session is over, not before: a failure isn't logged until the source is back, and a version is kept
/// only once it has passed its check and is saved.
public struct AttemptLog: Sendable {
    public enum Ending: Equatable, Sendable {
        /// Its version is the current one. The number is on disk.
        case kept
        case ended(ChangeLogOutcome)
    }

    public static let cancelled = "You cancelled it."
    public static let notOpened = "You chose not to open it."
    public static let undone = "You went back to the version before it while it was being checked."

    /// The edit whose new version the person left during its check. The session only knows that it is being undone.
    private var undone: EditSession.EditID?
    /// The edit whose new version the person chose not to open.
    private var notOpened: EditSession.EditID?

    public init() {}

    /// Call it for every event, with the session from before and after. Nil while nothing has ended.
    public mutating func ending(of event: EditSession.Event, from old: EditSession.Phase, to new: EditSession) -> Ending? {
        if case .swapUndone(let id) = event, id == new.editID { undone = id }
        if case .dontOpen(let id) = event, case .asking = old, id == new.editID { notOpened = id }
        guard !old.isOver, new.phase.isOver else { return nil }
        if case .failed(let failure) = new.phase { return .ended(Self.outcome(of: failure)) }
        switch event {
        case .journalCleared, .keptInstead(_, hasChange: true): return .kept
        default: return .ended(.cancelled(reason: notOpened == new.editID ? Self.notOpened : undone == new.editID ? Self.undone : Self.cancelled))
        }
    }

    /// Its new version failed, and the attempt goes on with a repair.
    public static func needsRepair(_ event: EditSession.Event, to new: EditSession) -> Bool {
        if case .swapFailed(new.editID) = event { return new.phase == .fixing }
        return false
    }

    private static func outcome(of failure: EditSession.Failure) -> ChangeLogOutcome {
        switch failure {
        case .answered: .answered
        case .interrupted: .interrupted(compile: nil)
        case .refused, .didNotBuild, .apiError, .needsKey, .buildUnavailable, .contextFull, .couldNotStart, .couldNotSwap, .swapFailed:
            .failed(reason: ChangeLogSummary.clean(EditCopy.message(for: failure)))
        }
    }
}

/// An attempt the app died in, found at boot by what its journal or its open entry says. No session knows of it, so its
/// entry is closed from what recovery made of it.
public struct RecoveredAttempt: Equatable, Sendable {
    public static let didNotLast = "It stopped while it was being checked, so the version before it is back."

    public let entryID: String
    /// The number its version gets. Nil when the journal doesn't say, or is about what was opened anyway.
    private let target: Int?
    private let compile: String?
    /// Its version had drawn, so it was opened and checked once more.
    public var wasCheckedAgain = false
    /// The person went back during that check.
    public var wasUndone = false
    /// Open anyway kept what is installed, and this change is in it.
    public var wasKept = false

    /// `openEntry` is the entry left open in the log, for when the journal can't be read. `compile` is what was being
    /// compiled when the app died, if anything was.
    public init?(journal: EditJournal?, openEntry: String?, compile: String?) {
        guard let entry = journal?.logEntryID ?? openEntry else { return nil }
        entryID = entry
        target = journal.flatMap { $0.kind == .edit ? $0.target : nil }
        self.compile = compile
    }

    /// Ask once nothing is in flight any more. `current` is the last good version.
    public func ending(current: Int?) -> AttemptLog.Ending {
        if wasKept || (target != nil && target == current) { return .kept }
        if wasUndone { return .ended(.cancelled(reason: AttemptLog.undone)) }
        return .ended(wasCheckedAgain ? .failed(reason: Self.didNotLast) : .interrupted(compile: compile))
    }
}
