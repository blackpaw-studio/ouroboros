// SPDX-License-Identifier: Apache-2.0
import Foundation

extension EditLifecycle {
    /// `interruptedPromptChange`, and one more case. When the new version wasn't opened because the calculator is exposed, the
    /// way out is to install the app again, which ends it. So the request stays on disk until it is tried again or dismissed.
    /// A reset leaves it alone.
    public static func keptPromptChange(from old: EditSession, to new: EditSession, isExposed: Bool) -> InterruptedPromptChange? {
        guard !new.isReset else { return nil }
        if isExposed, isCouldNotSwap(new.phase) { return new.prompt.map(InterruptedPromptChange.save) }
        let usual = interruptedPromptChange(from: old, to: new)
        return usual == nil && isCouldNotSwap(old.phaseBesideReset) && !isCouldNotSwap(new.phase) ? .clear : usual
    }

    /// `forgetsKeptPrompt`, except for the request `keptPromptChange` keeps: it is in the session, not in the prompt, so an
    /// empty prompt says nothing about it.
    public static func forgetsKeptPrompt(whenPromptClosesWith text: String, session: EditSession, isOffered: Bool = false, isExposed: Bool) -> Bool {
        !(isExposed && isCouldNotSwap(session.phaseBesideReset)) && forgetsKeptPrompt(whenPromptClosesWith: text, session: session, isOffered: isOffered)
    }

    /// A new version that waits for an answer is given up once the calculator is exposed: Open could only be refused. The change
    /// is undone and the request kept. A check that couldn't tell keeps the question: that calculator opens, and so would this
    /// version. Whichever is opened is checked again first. One already on its way to be opened is refused by its own launch.
    public static func endsQuestion(_ phase: EditSession.Phase, isExposed: Bool) -> Bool {
        if case .asking = phase { isExposed } else { false }
    }

    /// `checkAgain`: open the calculator, to find out whether it is still exposed. No AI is started until it isn't.
    public enum SendStep: Equatable, Sendable { case begin, checkAgain }

    /// What Send does now. Nil: it is grey.
    public static func sendStep(text: String, canSubmit: Bool, isRecoveryPending: Bool, isCalculatorSettled: Bool, isExposed: Bool) -> SendStep? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              mayStart(canSubmit: canSubmit, isRecoveryPending: isRecoveryPending, isCalculatorSettled: isCalculatorSettled) else { return nil }
        return isExposed ? .checkAgain : .begin
    }

    /// Whether Retry opens the calculator instead of starting the edit: a restore or a save that is still due comes first, and
    /// so does finding out whether it is still exposed. Until it isn't, a new version couldn't be opened.
    public static func opensBeforeRetry(phase: EditSession.Phase, isRecoveryPending: Bool, isExposed: Bool) -> Bool {
        phase.isOver && (isRecoveryPending || isExposed)
    }

    private static func isCouldNotSwap(_ phase: EditSession.Phase) -> Bool {
        if case .failed(.couldNotSwap) = phase { true } else { false }
    }
}
