// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// Small decisions the host model makes about when things happen, kept pure.
public enum EditLifecycle {
    /// Leaving the app stops a running agent. The host stops the runner without telling the session to cancel, so the
    /// edit ends as interrupted, with Retry and the same text.
    public static func stopsAgentOnBackground(_ phase: EditSession.Phase) -> Bool {
        switch phase {
        case .writing, .building, .fixing, .questioned: true
        default: false
        }
    }

    /// A reset has no agent. Its build goes on once the app is back, and if the app dies instead, the next launch undoes it.
    public static func stopsAgentOnBackground(_ session: EditSession) -> Bool { !session.isReset && stopsAgentOnBackground(session.phase) }

    /// Whether the swap for `editID` may start now. Another edit's swap that hasn't settled holds it back, and the host
    /// asks again when that one settles (`reconsidersSwapAfterOneSettles`).
    public static func shouldStartSwap(phase: EditSession.Phase, editID: EditSession.EditID, runIsThisEdit: Bool,
                                       isSheetUp: Bool, swapInFlight: EditSession.EditID?) -> Bool {
        phase == .readyToSwap && runIsThisEdit && !isSheetUp && swapInFlight == nil
    }

    /// The question about a new version opens by itself once, as soon as no other sheet is up. After that only the pill and the
    /// ring open it.
    public static func opensQuestion(phase: EditSession.Phase, wasShown: Bool, isSheetUp: Bool) -> Bool {
        if case .asking = phase { !wasShown && !isSheetUp } else { false }
    }

    /// The AI's question opens by itself once, as soon as no other sheet is up. After that only the pill opens it.
    public static func opensAgentQuestion(phase: EditSession.Phase, wasShown: Bool, isSheetUp: Bool) -> Bool {
        phase == .questioned && !wasShown && !isSheetUp
    }

    public static let reconsidersSwapAfterOneSettles = true

    /// `swap` gives up with `.cancelled` when the edit was withdrawn, and the session may not know. If it still says ready
    /// for that same edit, nothing else will end it, so the host sends Cancel.
    public static func shouldCancelAfter(swap result: SwapResult, phase: EditSession.Phase, ofEdit edit: EditSession.EditID,
                                         currentEdit: EditSession.EditID) -> Bool {
        result == .cancelled && phase == .readyToSwap && edit == currentEdit
    }

    /// How a run ended, for the session. A build that was stopped before it compiled says only that it couldn't be made.
    public static func outcome(_ outcome: AgentRunner.Outcome, isStopped: Bool) -> AgentRunner.Outcome {
        if isStopped, case .buildUnavailable = outcome { return .cancelled }
        return outcome
    }

    /// An edit may start. Not while the calculator is being opened: what it may bring in from outside is checked then.
    public static func mayStart(canSubmit: Bool, isRecoveryPending: Bool, isCalculatorSettled: Bool) -> Bool {
        canSubmit && !isRecoveryPending && isCalculatorSettled
    }

    /// Why Retry can't start an edit now, or nil. It is nil too where Retry does something else.
    public static func retryRefusal(phase: EditSession.Phase, isRecoveryPending: Bool, isCalculatorSettled: Bool) -> String? {
        phase.isOver && !isRecoveryPending && !isCalculatorSettled ? stillOpening : nil
    }

    /// Why an open prompt can't send, or nil. The calculator died behind it, and comes back only once this is closed
    /// (`SwapDriver.isHeldByASheet`). While an edit runs, or something is still to be put back, closing this ends nothing.
    public static func sendRefusal(canSubmit: Bool, isRecoveryPending: Bool, isHeldByASheet: Bool) -> String? {
        canSubmit && !isRecoveryPending && isHeldByASheet ? closeToReopen : nil
    }

    static let closeToReopen = "Close this so the calculator can reopen."
    static let stillOpening = "The calculator is still opening. Try again in a moment."

    public enum InterruptedPromptChange: Equatable, Sendable { case save(String), clear }

    /// The prompt of an edit that is being undone goes on disk before the restore starts, because the restore ends by
    /// clearing the journal, the only other copy. One that was interrupted or couldn't start stays there while the session
    /// offers Retry for it, and is dropped once that goes (retried, dismissed, or replaced by a new edit). Any other failure is on screen by
    /// then, so its prompt is dropped. A cancelled edit's is never kept. `nil` for every other change.
    public static func interruptedPromptChange(from old: EditSession.Phase, to new: EditSession) -> InterruptedPromptChange? {
        if keepsPrompt(new.phase) { return new.prompt.map(InterruptedPromptChange.save) }
        return keepsPrompt(old) ? .clear : nil
    }

    /// A reset has no request of its own, and leaves alone the one that waits beside it.
    public static func interruptedPromptChange(from old: EditSession, to new: EditSession) -> InterruptedPromptChange? {
        new.isReset ? nil : interruptedPromptChange(from: old.phaseBesideReset, to: new)
    }

    private static func keepsPrompt(_ phase: EditSession.Phase) -> Bool {
        if case .restoring(after: .failed, error: _) = phase { true } else { phase.keepsPromptOnDisk }
    }

    /// Whether closing the prompt sheet drops the request kept on disk: only when it was left empty, which is the person
    /// deleting it. Not while the pill still offers Retry for it, or an edit is running: what is on disk is that edit's.
    /// `isOffered`: it is still waiting outside the prompt, so an empty prompt says nothing about it.
    public static func forgetsKeptPrompt(whenPromptClosesWith text: String, session: EditSession, isOffered: Bool = false) -> Bool {
        session.phase.isOver && forgetsKeptPrompt(whenPromptClosesWith: text, phase: session.phaseBesideReset, isOffered: isOffered)
    }

    static func forgetsKeptPrompt(whenPromptClosesWith text: String, phase: EditSession.Phase, isOffered: Bool = false) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isOffered && phase.isOver && !phase.keepsPromptOnDisk
    }
}
