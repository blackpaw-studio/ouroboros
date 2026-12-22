// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
@testable import EditRunKit

private typealias ID = EditSession.EditID
private let id1 = ID(rawValue: 1)
private let id2 = ID(rawValue: 2)

/// Runs events through the reducer, returning the final session and every effect in order.
private func drive(_ events: [EditSession.Event], from start: EditSession = EditSession()) -> (EditSession, [EditSession.Effect]) {
    events.reduce((start, [])) { acc, event in
        let step = acc.0.applying(event)
        return (step.session, acc.1 + step.effects)
    }
}

private let built = EditSession.Event.agentEnded(id1, .succeeded(launched: false), reply: nil, sourceChanged: true)
private func ended(_ outcome: AgentRunner.Outcome, id: ID = id1, reply: String? = nil, changed: Bool = true) -> EditSession.Event {
    .agentEnded(id, outcome, reply: reply, sourceChanged: changed)
}
private let working: [EditSession.Event] = [.submit("add a tip key"), .activity(id1, .writing)]
private let ready: [EditSession.Event] = working + [built]
private let swapping: [EditSession.Event] = ready + [.swapBegan(id1)]
private let proving: [EditSession.Event] = swapping + [.swapDrawn(id1)]
/// An edit that failed with the source restored.
private func failedEdit(_ outcome: AgentRunner.Outcome = .turnLimit) -> EditSession {
    drive([.submit("add a tip key"), ended(outcome), .restored(id1)]).0
}

@Suite struct EditSessionTests {
    // MARK: Starting

    @Test func submitStartsAnEditWithAnIDAndAsksTheHostToBegin() {
        let (session, effects) = drive([.submit("add a tip key")])
        #expect(session.phase == .writing && session.editID == id1)
        #expect(effects == [.begin(id1, prompt: "add a tip key")])
    }

    @Test func aBlankPromptIsRefused() {
        let (session, effects) = drive([.submit("  \n ")])
        #expect(session.phase == .idle)
        #expect(effects == [.rejectPrompt])
    }

    @Test func aSecondPromptDuringAnEditIsRefusedAndChangesNothing() {
        for events in [working, ready, swapping, proving, working + [.cancel]] {
            let (busy, _) = drive(events)
            let step = busy.applying(.submit("two"))
            #expect(step.session == busy && step.effects == [.rejectPrompt])
        }
    }

    @Test func activityMovesBetweenWritingBuildingAndFixing() {
        let (session, effects) = drive([.submit("p"), .activity(id1, .building), .activity(id1, .fixing), .activity(id1, .building)])
        #expect(session.phase == .building)
        #expect(effects == [.begin(id1, prompt: "p")])
    }

    @Test func aFailedBeginStartsNoAgentAndRestoresNothing() {
        let (session, effects) = drive([.submit("p"), .beginFailed(id1, reason: "disk full")])
        #expect(session.phase == .failed(.couldNotStart("disk full")))
        #expect(effects == [.begin(id1, prompt: "p")], "no cancel, no restore: nothing was started or changed")
        #expect(session.applying(.activity(id1, .building)).session == session, "a late agent event can't revive it")
        #expect(session.canRetry)
    }

    // MARK: Endings

    @Test func aSuccessfulBuildWithChangedSourceIsReadyToSwapAndKeepsTheSource() {
        let (session, effects) = drive(ready)
        #expect(session.phase == .readyToSwap)
        #expect(!effects.contains(.restoreSource(id1)))
    }

    @Test func aBuildWithUnchangedSourceIsAnsweredNotASwap() {
        let (session, effects) = drive(working + [ended(.succeeded(launched: false), reply: "Already there.", changed: false)])
        #expect(session.phase == .restoring(after: .failed(.answered(reply: "Already there.")), error: nil))
        #expect(effects.suffix(1) == [.restoreSource(id1)], "the journal is still cleared by the restore")
    }

    @Test(arguments: [
        AgentRunner.Outcome.failedBuilds([]), .turnLimit, .refused(category: "x"), .needsKey, .missingKey, .apiError("503"),
        .buildUnavailable("no sdk"), .cancelled, .endedWithoutBuild, .newChatNeeded(detail: nil), .contextFull,
    ])
    func everyOtherEndingRestoresBeforeItShowsAFailure(outcome: AgentRunner.Outcome) {
        let (session, effects) = drive(working + [ended(outcome)])
        guard case .restoring(.failed, nil) = session.phase else { Issue.record("phase \(session.phase)"); return }
        #expect(effects.suffix(1) == [.restoreSource(id1)])
        #expect(!session.canSubmit, "the source isn't back yet")
    }

    @Test func anAnsweredReplyRestoresAndIsShownOnceRestored() {
        let (restoring, effects) = drive(working + [ended(.answered, reply: "Percent already works that way.")])
        #expect(effects.suffix(1) == [.restoreSource(id1)])
        #expect(restoring.applying(.restored(id1)).session.phase == .failed(.answered(reply: "Percent already works that way.")))
    }

    @Test func aRefusalKeepsItsCategory() {
        let (session, _) = drive(working + [ended(.refused(category: "policy")), .restored(id1)])
        #expect(session.phase == .failed(.refused(category: "policy")))
    }

    // MARK: Restore

    @Test func aFailedRestoreNeverClaimsTheSourceIsBackAndRefusesNewEdits() {
        let (stuck, _) = drive(working + [ended(.turnLimit), .restoreFailed(id1, reason: "disk full")])
        #expect(stuck.phase == .restoring(after: .failed(.didNotBuild), error: "disk full"))
        #expect(!stuck.canSubmit && stuck.canRetry && !stuck.canCancel)
        let step = stuck.applying(.submit("another"))
        #expect(step.session == stuck && step.effects == [.rejectPrompt])
        #expect(stuck.applying(.dismiss).session == stuck, "a pending restore can't be dismissed")
    }

    @Test func retryingARestoreAsksAgainAndThenShowsTheFailure() {
        let (stuck, _) = drive(working + [ended(.turnLimit), .restoreFailed(id1, reason: "disk full")])
        let retry = stuck.applying(.retry)
        #expect(retry.session.phase == .restoring(after: .failed(.didNotBuild), error: nil))
        #expect(retry.effects == [.restoreSource(id1)])
        #expect(retry.session.applying(.restored(id1)).session.phase == .failed(.didNotBuild))
    }

    /// Relaunch sends this without knowing the phase: `retry` would start the failed edit again.
    @Test func retryingTheRestoreDoesNothingOnceItIsNoLongerDue() {
        let (stuck, _) = drive(working + [ended(.turnLimit), .restoreFailed(id1, reason: "disk full")])
        #expect(stuck.applying(.retryRestore(id1)) == stuck.applying(.retry))
        #expect(stuck.applying(.retryRestore(EditSession.EditID(rawValue: 7))).effects.isEmpty)
        let failed = stuck.applying(.retry).session.applying(.restored(id1)).session
        #expect(failed.applying(.retryRestore(id1)) == .init(session: failed, effects: []))
    }

    @Test func aFailedRestoreAfterACancelStillEndsIdleOnceItSucceeds() {
        let (stuck, _) = drive(working + [.cancel, ended(.cancelled), .restoreFailed(id1, reason: "x")])
        #expect(stuck.applying(.retry).session.applying(.restored(id1)).session.phase == .idle)
    }

    @Test func aDuplicateRestoredIsIgnored() {
        let failed = failedEdit()
        let step = failed.applying(.restored(id1))
        #expect(step.session == failed && step.effects.isEmpty)
    }

    // MARK: Cancel

    @Test func cancelWhileWorkingAsksTheAgentToStopAndShowsCancelling() {
        let (session, effects) = drive(working + [.activity(id1, .building), .cancel])
        #expect(session.phase == .cancelling)
        #expect(effects.suffix(1) == [.cancelAgent(id1)])
    }

    @Test(arguments: [AgentRunner.Outcome.cancelled, .succeeded(launched: false), .failedBuilds([]), .apiError("x")])
    func aCancelledEditRestoresTheSourceWhateverTheRunnerEndedWith(outcome: AgentRunner.Outcome) {
        let (session, effects) = drive(working + [.cancel, ended(outcome)])
        #expect(session.phase == .restoring(after: .idle, error: nil))
        #expect(effects.suffix(1) == [.restoreSource(id1)])
        #expect(session.applying(.restored(id1)).session.phase == .idle)
    }

    @Test func activityWhileCancellingDoesNotUndoIt() {
        let (session, _) = drive(working + [.cancel, .activity(id1, .building)])
        #expect(session.phase == .cancelling)
    }

    @Test func cancelAfterSuccessButBeforeTheSwapRestores() {
        let (session, effects) = drive(ready + [.cancel])
        #expect(session.phase == .restoring(after: .idle, error: nil))
        #expect(effects.suffix(1) == [.restoreSource(id1)])
    }

    @Test func cancelOnceTheSwapBeginsDoesNothing() {
        let (busy, _) = drive(swapping)
        let step = busy.applying(.cancel)
        #expect(step.session == busy && step.effects.isEmpty)
    }

    @Test func cancelWhenIdleFailedOrRestoringDoesNothing() {
        let (restoring, _) = drive(working + [ended(.turnLimit)])
        for start in [EditSession(), failedEdit(), restoring] {
            let step = start.applying(.cancel)
            #expect(step.session == start && step.effects.isEmpty)
        }
    }

    // MARK: Questions

    private static let questioned: [EditSession.Event] = working + [.activity(id1, .questioned)]

    @Test func aQuestionPausesTheEditAndTheAnswerResumesIt() {
        let (asked, effects) = drive(Self.questioned)
        #expect(asked.phase == .questioned && asked.canCancel && asked.isBusy)
        #expect(effects == [.begin(id1, prompt: "add a tip key")], "asking starts no disk step")
        #expect(asked.applying(.activity(id1, .writing)).session.phase == .writing)
        #expect(asked.applying(.activity(id1, .building)).session.phase == .building)
    }

    @Test func cancelWhileQuestionedStopsTheAgentAndKeepsTheRequest() {
        let (cancelling, effects) = drive(Self.questioned + [.cancel])
        #expect(cancelling.phase == .cancelling)
        #expect(effects.suffix(1) == [.cancelAgent(id1)])
        let (restoring, restore) = drive([ended(.cancelled)], from: cancelling)
        #expect(restoring.phase == .restoring(after: .idle, error: nil) && restore == [.restoreSource(id1)])
        #expect(restoring.applying(.restored(id1)).session.phase == .idle)
        #expect(restoring.prompt == "add a tip key")
    }

    @Test func leavingTheAppWhileQuestionedEndsAsInterruptedWithTheRequestOffered() {
        let (asked, _) = drive(Self.questioned)
        let ended = asked.applying(ended(.cancelled, changed: false))
        #expect(ended.effects == [.restoreSource(id1)])
        let over = ended.session.applying(.restored(id1)).session
        #expect(over.phase == .failed(.interrupted) && over.offeredPrompt == "add a tip key")
    }

    @Test func aQuestionNeverStartsASwapOrCountsAsReady() {
        let (asked, _) = drive(Self.questioned)
        #expect(asked.applying(.swapBegan(id1)).session == asked)
        #expect(asked.applying(.open(id1)).session == asked)
        #expect(!EditLifecycle.shouldStartSwap(phase: asked.phase, editID: id1, runIsThisEdit: true, isSheetUp: false, swapInFlight: nil))
    }

    @Test func aLateQuestionActivityFromAnOldEditIsIgnored() {
        let second = failedEdit().applying(.retry).session
        #expect(second.applying(.activity(id1, .questioned)).session == second)
        let (cancelling, _) = drive(Self.questioned + [.cancel])
        #expect(cancelling.applying(.activity(id1, .questioned)).session == cancelling, "a late question can't undo Cancel")
    }

    @Test func aQuestionIsNotAskedOfAResetOrOnceTheRunIsBuilt() {
        let (reset, _) = drive([.reset])
        #expect(reset.applying(.activity(EditSession.EditID(rawValue: 1), .questioned)).session == reset)
        let (done, _) = drive(ready)
        #expect(done.applying(.activity(id1, .questioned)).session == done)
    }

    @Test func aRunEndingWhileQuestionedIsDealtWithLikeAnyOther() {
        let (asked, _) = drive(Self.questioned)
        #expect(asked.applying(ended(.apiError("x"))).session.phase == .restoring(after: .failed(.apiError("x")), error: nil))
        #expect(asked.applying(ended(.succeeded(launched: false))).session.phase == .readyToSwap)
    }

    // MARK: Swap

    @Test func beginningTheSwapAsksTheHostToMarkTheJournalFirst() {
        let (session, effects) = drive(swapping)
        #expect(session.phase == .swapping)
        #expect(effects.suffix(1) == [.markSwapping(id1)])
    }

    @Test func aSwapBeginsOnlyFromReady() {
        let step = EditSession().applying(.swapBegan(id1))
        #expect(step.session.phase == .idle && step.effects.isEmpty)
    }

    @Test func aFailedMarkMeansNoSwapAndRestoresTheSource() {
        let (session, effects) = drive(swapping + [.markSwappingFailed(id1, reason: "disk full")])
        #expect(session.phase == .restoring(after: .failed(.couldNotSwap("disk full")), error: nil))
        #expect(effects.suffix(1) == [.restoreSource(id1)])
    }

    /// It was opened anyway, so there is nothing left to undo, also if that failed before.
    @Test func whatWasKeptInsteadEndsTheRestore() {
        for events in [[EditSession.Event.swapKilled(id1)], [.swapKilled(id1), .restoreFailed(id1, reason: "damaged")]] {
            let (stuck, _) = drive(proving + events)
            #expect(stuck.applying(.keptInstead(id1, hasChange: true)).session.phase == .idle)
            let other = stuck.applying(.keptInstead(id1, hasChange: false)).session
            #expect(other.phase == .failed(.interrupted) && other.canRetry && other.canSubmit)
        }
        let (busy, _) = drive(working)
        #expect(busy.applying(.keptInstead(id1, hasChange: true)).session == busy)
    }

    @Test func aVersionThatHasDrawnIsCheckedBeforeItCountsAndNothingCanStartUntilThen() {
        let (checked, effects) = drive(proving)
        #expect(checked.phase == .proving && !checked.canSubmit && !checked.canCancel && !checked.canRetry)
        #expect(effects.last == .markSwapping(id1), "nothing is finished yet")
        #expect(checked.applying(.swapDrawn(id1)).session == checked, "it may have to draw again")
    }

    /// Whether the change is blamed decides what may be tried next.
    @Test(arguments: [
        (EditSession.Event.swapKilled(id1), EditSession.AfterRestore.failed(.swapFailed)),
        (.swapLost(id1, reason: "unsigned"), .failed(.couldNotSwap("unsigned"))),
        (.swapUndone(id1), .idle),
    ])
    func aVersionThatEndsBeforeItCountsIsUndone(event: EditSession.Event, after: EditSession.AfterRestore) {
        for events in [swapping, proving] {
            let (session, effects) = drive(events + [event])
            #expect(session.phase == .restoring(after: after, error: nil) && effects.last == .restoreSource(id1))
        }
        for events in [working, ready, proving + [.swapProved(id1)]] {
            #expect(drive(events + [event]).0 == drive(events).0, "not before the swap, nor once it has been kept")
        }
    }

    @Test func aProvedSwapFinishesOnlyOnceTheJournalIsCleared() {
        let (finishing, effects) = drive(proving + [.swapProved(id1)])
        #expect(finishing.phase == .finishing(error: nil) && !finishing.canSubmit)
        #expect(effects.suffix(1) == [.clearJournal(id1)])
        let done = finishing.applying(.journalCleared(id1)).session
        #expect(done.phase == .idle && done.canSubmit)
    }

    @Test func aJournalThatWontClearBlocksNewEditsUntilARetrySucceeds() {
        let (stuck, _) = drive(proving + [.swapProved(id1), .journalClearFailed(id1, reason: "read-only")])
        #expect(stuck.phase == .finishing(error: "read-only") && !stuck.canSubmit && stuck.canRetry)
        let retry = stuck.applying(.retry)
        #expect(retry.effects == [.clearJournal(id1)])
        #expect(retry.session.applying(.journalCleared(id1)).session.phase == .idle)
    }

    @Test func aFailedSwapRestoresTheSourceAndOffersRetry() {
        let (session, effects) = drive(swapping + [.swapKilled(id1)])
        #expect(session.phase == .restoring(after: .failed(.swapFailed), error: nil))
        #expect(effects.suffix(1) == [.restoreSource(id1)])
        #expect(session.applying(.restored(id1)).session.canRetry)
    }

    @Test func aDuplicateSwapKilledWhileRestoringChangesNothing() {
        let (restoring, _) = drive(swapping + [.swapKilled(id1)])
        let step = restoring.applying(.swapKilled(id1))
        #expect(step.session == restoring && step.effects.isEmpty)
    }

    // MARK: Retry, dismiss, IDs

    @Test func retryResendsTheSameTextAsANewEdit() {
        let failed = failedEdit(.apiError("503"))
        let step = failed.applying(.retry)
        #expect(step.session.phase == .writing && step.session.editID == id2)
        #expect(step.effects == [.begin(id2, prompt: "add a tip key")])
    }

    @Test func retryAfterAFailedSwapResendsTheSameText() {
        let failed = drive(swapping + [.swapKilled(id1), .restored(id1)]).0
        #expect(failed.applying(.retry).effects == [.begin(id2, prompt: "add a tip key")])
    }

    @Test func retryWhenNothingFailedDoesNothing() {
        let (busy, _) = drive(working)
        for start in [EditSession(), busy] {
            let step = start.applying(.retry)
            #expect(step.session == start && step.effects.isEmpty)
        }
    }

    @Test func aNewPromptAfterAFailureStartsAFreshEdit() {
        let step = failedEdit().applying(.submit("two"))
        #expect(step.session.phase == .writing && step.session.editID == id2)
        #expect(step.effects == [.begin(id2, prompt: "two")])
    }

    @Test func dismissClearsAFailureButKeepsIDsMovingForward() {
        let dismissed = failedEdit().applying(.dismiss).session
        #expect(dismissed.phase == .idle)
        #expect(dismissed.applying(.submit("next")).session.editID == id2)
    }

    @Test func aStaleEventFromAnOldRunCannotMoveANewEdit() {
        // Edit 1 fails and is retried as edit 2, which is still writing when a late duplicate success from edit 1 arrives.
        let second = failedEdit().applying(.retry).session
        let stale: [EditSession.Event] = [
            ended(.succeeded(launched: false), id: id1), .activity(id1, .building), .swapBegan(id1), .swapDrawn(id1), .swapProved(id1),
            .swapLost(id1, reason: "x"), .swapUndone(id1), .swapFailed(id1), .swapKilled(id1), .broughtBack(id1), .notBroughtBack(id1, wasLeft: true), .restored(id1), .restoreFailed(id1, reason: "x"), .journalCleared(id1), .beginFailed(id1, reason: "x"),
        ]
        for event in stale {
            let step = second.applying(event)
            #expect(step.session == second && step.effects.isEmpty, "\(event) moved the new edit")
        }
        #expect(second.applying(ended(.succeeded(launched: false), id: id2)).session.phase == .readyToSwap)
    }

    @Test func staleEventsAreIgnoredAtEveryPhaseOfTheCurrentEdit() {
        for events in [working, ready, swapping, proving, proving + [.swapProved(id1)]] {
            let (current, _) = drive(events)
            for event in [EditSession.Event.swapFailed(id2), .swapDrawn(id2), .swapProved(id2), .swapUndone(id2), .restored(id2), .agentEnded(id2, .turnLimit, reply: nil, sourceChanged: true)] {
                let step = current.applying(event)
                #expect(step.session == current && step.effects.isEmpty)
            }
        }
    }

    @Test func onlyAFailureOffersRetryAndOnlyWorkCanBeCancelled() {
        #expect(!EditSession().canCancel && !EditSession().canRetry && EditSession().canSubmit)
        let (busy, _) = drive(working)
        #expect(busy.canCancel && !busy.canRetry && busy.isBusy && !busy.canSubmit)
        let failed = failedEdit()
        #expect(failed.canRetry && !failed.canCancel && !failed.isBusy && failed.canSubmit)
    }
}
