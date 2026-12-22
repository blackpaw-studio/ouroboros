// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The words under the pill. Nil where the pill's own label for the phase says enough.
public enum EditCopy {
    public static func message(for phase: EditSession.Phase) -> String? {
        switch phase {
        case .idle, .writing, .building, .fixing, .questioned, .cancelling, .asking, .readyToSwap, .swapping, .proving: nil
        case .finishing(let error): error.map { "The new version is running, but it couldn't be recorded. \($0)" }
        case .restoring(_, let error): error.map { "Your calculator couldn't be put back yet. \($0)" }
        case .failed(let failure): message(for: failure)
        }
    }

    public static func message(for failure: EditSession.Failure) -> String {
        switch failure {
        case .answered(let reply): reply.flatMap { $0.isEmpty ? nil : $0 } ?? "Nothing needed to change."
        case .refused: "The model declined that request. Your calculator is unchanged."
        case .didNotBuild: "That change didn't build. Your calculator is unchanged."
        case .apiError(let detail): "The AI had a problem: \(AIReason.words(for: detail))"
        case .needsKey: "The AI key was rejected or is missing. Check it in Settings."
        case .buildUnavailable(let detail): "The change couldn't be built. \(PlainReason.words(for: detail) ?? PlainReason.unknown)"
        case .interrupted: "Your last change was interrupted. It wasn't run again."
        case .contextFull: "That request was too big. Try something smaller."
        case .couldNotStart(let detail): "The change couldn't start. \(PlainReason.words(for: detail) ?? "")"
        case .couldNotSwap(let detail): "The new version couldn't be opened. \(PlainReason.words(for: detail) ?? "")"
        case .swapFailed: "That change didn't work. Your calculator is back as it was."
        }
    }

    static let resetFailed = "Couldn't reset"

    /// Why the calculator isn't the original one now.
    static func resetMessage(for failure: EditSession.Failure) -> String {
        switch failure {
        case .buildUnavailable(let detail): "The original couldn't be built. \(PlainReason.words(for: detail) ?? PlainReason.unknown)"
        case .couldNotStart(let detail): PlainReason.words(for: detail) ?? PlainReason.unknown
        case .couldNotSwap(let detail): "The original couldn't be opened. \(PlainReason.words(for: detail) ?? PlainReason.unknown)"
        case .swapFailed: "The original didn't work. The version you had is back."
        case .interrupted: "It was interrupted. Your calculator is unchanged."
        case .didNotBuild, .answered, .refused, .apiError, .needsKey, .contextFull:
            "The original couldn't be built. Your calculator is unchanged."
        }
    }

    /// A request that is offered again is only in memory: quitting the app would lose it.
    public static let promptUnsaved = "Nothing changed. Your request couldn't be saved, so retry before closing the app."

    /// A version that was gone back to, or opened anyway, runs but couldn't be made the current one.
    static let unsaved = "It's running, but it isn't saved yet. Tap Retry."

    /// Nobody asked to go back, so the reason has to be said.
    public static func notice(for left: LeftVersion) -> String {
        "Version \(left.number) \(left.hadDrawn ? "kept stopping" : "didn't start"), so version \(left.backTo) is back."
    }

    /// What to tell the person when a restore could not put everything back exactly. Nothing is said when it did.
    public static func notice(for notice: RecoveryNotice) -> String {
        switch notice {
        case .sourceMayBeUnfinished: "Part of your calculator's code may still contain an unfinished change. Check that it still works."
        case .requestLost: "The record of your last change was damaged, so that change was undone. Ask for it again if you still want it."
        case .earlierDataKept: "Your calculator's earlier numbers couldn't be put back. A copy of them was kept."
        case .usingEarlierData: "This version couldn't open your latest numbers, so it's using an earlier copy. The latest ones were kept."
        case .entriesSetAside: "Your numbers are back as they were. Anything you typed in the version that didn't work was set aside, and a copy was kept."
        case .stoppedInCheck: RecoveredAttempt.didNotLast
        case .changeKept: "The change you asked for last is in the version that is running now, and it was saved."
        }
    }
}

extension EditCopy {
    /// A title for a notice that stands alone. Nil when it is about an edit, which the pill calls an interrupted change.
    static func title(for notice: RecoveryNotice) -> String? {
        switch notice {
        case .sourceMayBeUnfinished, .requestLost: nil
        case .earlierDataKept: "Couldn't put your numbers back"
        case .usingEarlierData: "Using earlier numbers"
        case .entriesSetAside: "Some numbers were set aside"
        case .changeKept: "Your last change was kept"
        case .stoppedInCheck: "That change didn't work"
        }
    }
}

/// What the pill shows: the session's phase with one line of explanation, or a standing notice while idle.
public struct EditPillContent: Equatable, Sendable {
    public let phase: EditSession.Phase
    public let message: String?
    /// In place of the phase's own title.
    public let title: String?

    /// Nil leaves it to the phase.
    public let canRetry: Bool?

    private init(phase: EditSession.Phase, message: String?, title: String? = nil, canRetry: Bool? = nil) {
        self.phase = phase; self.message = message; self.title = title; self.canRetry = canRetry
    }

    public var status: EditStatus? { EditStatus(phase: phase, message: message, title: title, canRetry: canRetry) }

    /// `activity` is what the driver is doing. It can be at work with no edit going on: going back, or checking a version
    /// again after the app died. `isReset`: the phase is a reset's.
    public static func make(phase: EditSession.Phase, activity: SwapCover.Activity? = nil, recoveryNotice: RecoveryNotice?, leftVersion: LeftVersion? = nil,
                            interruptedPrompt: String?, isRecoveryPending: Bool, isUnsaved: Bool = false, isPromptUnsaved: Bool = false,
                            isReset: Bool = false) -> EditPillContent? {
        // Retry on a failed reset resets again. The request that waits beside it is offered after that.
        let offersPrompt = !isReset && (phase.keepsPromptOnDisk || (phase == .idle && interruptedPrompt != nil))
        let found = [leftVersion.map(EditCopy.notice(for:)), recoveryNotice.map(EditCopy.notice(for:))]
        let notice = joined(found + [isPromptUnsaved && offersPrompt ? EditCopy.promptUnsaved : nil])
        // A restore that failed waits for nobody while what is installed is opened anyway.
        let isStuck = if case .restoring(_, _?) = phase { true } else { false }
        if let activity, phase.isOver || isStuck {
            return EditPillContent(phase: activity == .checking ? .proving : .swapping, message: notice)
        }
        // These two are newer than an edit that has ended. What that left is shown again once they are settled.
        if isUnsaved, phase.isOver {
            return EditPillContent(phase: .finishing(error: joined(found + [EditCopy.unsaved])), message: nil, title: "Couldn't save this version")
        }
        if leftVersion != nil, phase.isOver {
            return EditPillContent(phase: .failed(.interrupted), message: joined(found), title: "An earlier version is back", canRetry: false)
        }
        if isReset, case .failed(let failure) = phase {
            return EditPillContent(phase: phase, message: joined([EditCopy.resetMessage(for: failure), notice]), title: EditCopy.resetFailed, canRetry: true)
        }
        if phase != .idle {
            // `EditStatus` has the words for each phase, and puts a failure's own reason ahead of any message. What it
            // can't know is what recovery found, so that is all the message carries.
            return EditPillContent(phase: phase, message: notice)
        }
        // Never a dead end: a restore that is still due gets a Retry.
        if isRecoveryPending {
            // The error is all the pill shows of a restore.
            let error = joined([notice, "Your calculator couldn't be put back yet. Tap Retry."])
            return EditPillContent(phase: .restoring(after: .idle, error: error), message: notice)
        }
        guard notice != nil || interruptedPrompt != nil else { return nil }
        // A change that was kept needs no retry, even if it was offered before.
        let isSettled = interruptedPrompt == nil || recoveryNotice == .changeKept
        let title = isSettled || recoveryNotice == .stoppedInCheck ? recoveryNotice.flatMap(EditCopy.title(for:)) : nil
        return EditPillContent(phase: .failed(.interrupted), message: notice, title: title, canRetry: !isSettled)
    }

    private static func joined(_ parts: [String?]) -> String? {
        let known = parts.compactMap { $0 }
        return known.isEmpty ? nil : known.joined(separator: " ")
    }
}
