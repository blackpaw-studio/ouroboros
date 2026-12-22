// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Where holding the ring leads, and what keeps the person from going to another version. `SwapDriver.go` checks for
/// itself as well; this is what the controls show beforehand.
public enum GoBackRule {
    public static let editRunning = "A change is running. You can go back when it ends, or cancel it first."
    public static let waitingForAnswer = "A new version is waiting for your answer. Open it or don't, then try again."
    public static let recoveryDue = "The last change still has to be undone. Try that again first."
    public static let switching = "The calculator is switching versions."
    public static let checking = "This version is still being checked. Try again in a few seconds."
    public static let notSaved = "This version isn't saved yet. Tap Retry first."
    public static let nothingOlder = "There is no version to go back to."

    /// One version back: the one the current version was made from. While a version is being checked it isn't current yet,
    /// so going back undoes it. Nil when there is nothing whole to go to.
    ///
    /// `checked` is the version the journal names during a check. It is the current one when that runs on other data.
    public static func target(current: Int?, checked: Int?, usable: [Version]) -> Int? {
        guard let current else { return nil }
        guard let checked, checked != current else { return VersionRules.previous(of: current, in: usable) }
        return usable.contains { $0.number == current } ? current : nil
    }

    /// Why the ring's sheet can't open now, or nil. The cover can't go up over a sheet.
    public static func sheetRefusal(activity: SwapCover.Activity?) -> String? {
        switch activity {
        case .switching: switching
        case .checking: checking
        case nil: nil
        }
    }

    /// The note for a version that wasn't opened. A refusal is in plain words already; an undo that failed isn't.
    public static func note(for reason: String) -> String { PlainReason.words(for: reason) ?? PlainReason.unknown }

    /// Why nothing can be opened now, or nil. `isUnsaved`: what is still due is only to save the running version. A version that is being checked can be left, whoever asked for it.
    public static func refusal(phase: EditSession.Phase, activity: SwapCover.Activity?, isRecoveryPending: Bool, isUnsaved: Bool = false) -> String? {
        if isRecoveryPending { return isUnsaved ? notSaved : recoveryDue }
        switch activity {
        case .switching: return switching
        case .checking: return nil
        case nil: break
        }
        if case .finishing(_?) = phase { return notSaved }   // no Cancel is offered then
        if case .asking = phase { return waitingForAnswer }
        return phase.isOver ? nil : editRunning
    }
}
