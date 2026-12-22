// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
@testable import EditRunKit

@Suite struct EditLifecycleTests {
    @Test(arguments: [EditSession.Phase.writing, .building, .fixing, .questioned])
    func leavingTheAppStopsARunningAgent(phase: EditSession.Phase) {
        #expect(EditLifecycle.stopsAgentOnBackground(phase))
    }

    @Test(arguments: [EditSession.Phase.idle, .cancelling, .readyToSwap, .swapping, .finishing(error: nil)])
    func leavingTheAppLeavesEverythingElseAlone(phase: EditSession.Phase) {
        #expect(!EditLifecycle.stopsAgentOnBackground(phase))
    }

    /// The host stops the runner without sending `.cancel`: the agent ends `.cancelled` while the session is working.
    @Test func aStoppedAgentEndsAsInterruptedWithRetryAndTheSameText() {
        var session = EditSession()
        let id = EditSession.EditID(rawValue: 1)
        session = session.applying(.submit("add a key")).session
        let ended = session.applying(.agentEnded(id, .cancelled, sourceChanged: false))
        #expect(ended.effects == [.restoreSource(id)])
        session = ended.session.applying(.restored(id)).session
        #expect(session.phase == .failed(.interrupted))
        #expect(session.canRetry)
        #expect(session.applying(.retry).effects == [.begin(EditSession.EditID(rawValue: 2), prompt: "add a key")])
    }

    /// A package download that was stopped reports a build that couldn't be made. Nobody should be told to connect to the internet.
    @Test func aStoppedBuildIsAStoppedAgent() {
        let build = AgentRunner.Outcome.buildUnavailable(PackagePinsError.offline.errorDescription!)
        #expect(EditLifecycle.outcome(build, isStopped: true) == .cancelled)
        #expect(EditLifecycle.outcome(build, isStopped: false) == build)
        #expect(EditLifecycle.outcome(.succeeded(launched: false), isStopped: true) == .succeeded(launched: false))
        #expect(EditLifecycle.outcome(.turnLimit, isStopped: true) == .turnLimit)
    }

    /// Whether the AI may use the web is checked as the calculator opens, so an edit that starts then would go without.
    @Test func noEditStartsWhileTheCalculatorOpens() {
        #expect(EditLifecycle.mayStart(canSubmit: true, isRecoveryPending: false, isCalculatorSettled: true))
        #expect(!EditLifecycle.mayStart(canSubmit: true, isRecoveryPending: false, isCalculatorSettled: false))
        #expect(!EditLifecycle.mayStart(canSubmit: true, isRecoveryPending: true, isCalculatorSettled: true))
        #expect(!EditLifecycle.mayStart(canSubmit: false, isRecoveryPending: false, isCalculatorSettled: true))
    }

    @Test func retryWaitsForTheCalculatorAndSaysSo() {
        for phase in [EditSession.Phase.idle, .failed(.interrupted), .failed(.swapFailed)] {
            #expect(EditLifecycle.retryRefusal(phase: phase, isRecoveryPending: false, isCalculatorSettled: false)
                    == "The calculator is still opening. Try again in a moment.")
            #expect(EditLifecycle.retryRefusal(phase: phase, isRecoveryPending: false, isCalculatorSettled: true) == nil)
        }
        // There it puts back or saves what is due, and starts nothing.
        #expect(EditLifecycle.retryRefusal(phase: .failed(.swapFailed), isRecoveryPending: true, isCalculatorSettled: false) == nil)
        #expect(EditLifecycle.retryRefusal(phase: .restoring(after: .idle, error: "x"), isRecoveryPending: false, isCalculatorSettled: false) == nil)
    }

    /// It died behind the prompt, and can't come back while this is up.
    @Test func sendSaysWhyItCannotWhenTheCalculatorIsHeldBack() {
        #expect(EditLifecycle.sendRefusal(canSubmit: true, isRecoveryPending: false, isHeldByASheet: true) == "Close this so the calculator can reopen.")
        #expect(EditLifecycle.sendRefusal(canSubmit: true, isRecoveryPending: false, isHeldByASheet: false) == nil)
        // The pill or the strip says what is going on then, and closing this doesn't end it.
        #expect(EditLifecycle.sendRefusal(canSubmit: false, isRecoveryPending: false, isHeldByASheet: true) == nil)
        #expect(EditLifecycle.sendRefusal(canSubmit: true, isRecoveryPending: true, isHeldByASheet: true) == nil)
    }

    /// `activity` says nothing of a calculator that is only being opened, so it can't be what is asked.
    @MainActor @Test func theCalculatorIsNotSettledUntilItHasOpened() async throws {
        let host = try SwapTestHost()
        var seen: [Bool] = []
        host.whileLaunching = { [unowned host] _ in
            seen.append(host.driver.state.isSettled)
            #expect(host.driver.state.activity == nil)
        }
        #expect(await host.open())
        #expect(seen == [false] && host.driver.state.isSettled)
    }

    private let edit = EditSession.EditID(rawValue: 3)

    @Test func theAIsQuestionOpensByItselfOnceWhenNoSheetIsUp() {
        #expect(EditLifecycle.opensAgentQuestion(phase: .questioned, wasShown: false, isSheetUp: false))
    }

    @Test func aSheetAlreadyUpDefersTheQuestion() {
        #expect(!EditLifecycle.opensAgentQuestion(phase: .questioned, wasShown: false, isSheetUp: true))
    }

    @Test func aSwipedAwayQuestionStaysAwayUntilAskedFor() {
        #expect(!EditLifecycle.opensAgentQuestion(phase: .questioned, wasShown: true, isSheetUp: false))
    }

    @Test(arguments: [EditSession.Phase.idle, .writing, .building, .cancelling, .readyToSwap, .failed(.interrupted)])
    func onlyAQuestionedEditOpensTheQuestion(phase: EditSession.Phase) {
        #expect(!EditLifecycle.opensAgentQuestion(phase: phase, wasShown: false, isSheetUp: false))
    }

    @Test func aReadySwapStartsWhenNothingIsInTheWay() {
        #expect(EditLifecycle.shouldStartSwap(phase: .readyToSwap, editID: edit, runIsThisEdit: true, isSheetUp: false, swapInFlight: nil))
    }

    @Test func aSheetHoldsTheSwapBack() {
        #expect(!EditLifecycle.shouldStartSwap(phase: .readyToSwap, editID: edit, runIsThisEdit: true, isSheetUp: true, swapInFlight: nil))
    }

    @Test func aSettlingSwapOfAnEarlierEditHoldsThisOneBack() {
        let earlier = EditSession.EditID(rawValue: 2)
        #expect(!EditLifecycle.shouldStartSwap(phase: .readyToSwap, editID: edit, runIsThisEdit: true, isSheetUp: false, swapInFlight: earlier))
    }

    @Test func theSameEditIsNeverSwappedTwice() {
        #expect(!EditLifecycle.shouldStartSwap(phase: .readyToSwap, editID: edit, runIsThisEdit: true, isSheetUp: false, swapInFlight: edit))
    }

    @Test func onlyAReadySessionSwaps() {
        #expect(!EditLifecycle.shouldStartSwap(phase: .building, editID: edit, runIsThisEdit: true, isSheetUp: false, swapInFlight: nil))
        #expect(!EditLifecycle.shouldStartSwap(phase: .readyToSwap, editID: edit, runIsThisEdit: false, isSheetUp: false, swapInFlight: nil))
    }

    @Test func swapsAreReconsideredWhenOneSettles() {
        #expect(EditLifecycle.reconsidersSwapAfterOneSettles)
    }

    // MARK: A swap that never began

    @Test func aSwapThatWasCancelledWhileTheSessionStillSaysReadyNeedsACancel() {
        #expect(EditLifecycle.shouldCancelAfter(swap: .cancelled, phase: .readyToSwap, ofEdit: edit, currentEdit: edit))
    }

    @Test func aCancelledSwapOfAnEditTheSessionMovedPastNeedsNothing() {
        #expect(!EditLifecycle.shouldCancelAfter(swap: .cancelled, phase: .restoring(after: .idle, error: nil), ofEdit: edit, currentEdit: edit))
        #expect(!EditLifecycle.shouldCancelAfter(swap: .cancelled, phase: .idle, ofEdit: edit, currentEdit: edit))
    }

    @Test func aLaterEditsReadyPhaseIsNotCancelledByAnEarlierSwap() {
        #expect(!EditLifecycle.shouldCancelAfter(swap: .cancelled, phase: .readyToSwap, ofEdit: edit,
                                                 currentEdit: EditSession.EditID(rawValue: 4)))
    }

    @Test func swapsThatRanNeedNoCancel() {
        for result in [SwapResult.swapped, .notStarted(reason: "x"), .failed(reason: nil)] {
            #expect(!EditLifecycle.shouldCancelAfter(swap: result, phase: .readyToSwap, ofEdit: edit, currentEdit: edit), "\(result)")
        }
    }

    // MARK: The interrupted prompt on disk

    private func session(after events: [EditSession.Event]) -> EditSession {
        events.reduce(EditSession()) { $0.applying($1).session }
    }

    private let id = EditSession.EditID(rawValue: 1)

    private var interrupted: EditSession {
        session(after: [.submit("add a tip key"), .agentEnded(id, .cancelled, sourceChanged: false), .restored(id)])
    }

    @Test func anInterruptedEditKeepsItsPromptOnDisk() {
        #expect(EditLifecycle.interruptedPromptChange(from: .restoring(after: .failed(.interrupted), error: nil), to: interrupted)
                == .save("add a tip key"))
    }

    /// The journal holds the prompt until the restore clears it, so the file must have it before the restore starts.
    @Test(arguments: [EditSession.Failure.interrupted, .swapFailed, .didNotBuild])
    func anEditBeingUndoneKeepsItsPromptOnDiskFirst(failure: EditSession.Failure) {
        let events: [EditSession.Event] = switch failure {
        case .swapFailed: [.agentEnded(id, .succeeded(launched: false), sourceChanged: true), .swapBegan(id), .swapKilled(id)]
        case .interrupted: [.agentEnded(id, .cancelled, sourceChanged: false)]
        default: [.agentEnded(id, .endedWithoutBuild, sourceChanged: false)]
        }
        let undoing = session(after: [.submit("add a tip key")] + events)
        #expect(undoing.phase == .restoring(after: .failed(failure), error: nil))
        #expect(EditLifecycle.interruptedPromptChange(from: .writing, to: undoing) == .save("add a tip key"))
    }

    /// Only an interrupted request is offered at the next launch. Any other failure has been shown by then.
    @Test func anyOtherFailureForgetsThePromptOnceItIsShown() {
        let failed = session(after: [.submit("x"), .agentEnded(id, .endedWithoutBuild, sourceChanged: false), .restored(id)])
        #expect(EditLifecycle.interruptedPromptChange(from: .restoring(after: .failed(.didNotBuild), error: nil), to: failed) == .clear)
    }

    @Test func aCancelledEditsPromptIsNotKept() {
        let cancelled = session(after: [.submit("x"), .cancel, .agentEnded(id, .cancelled, sourceChanged: false)])
        #expect(cancelled.phase == .restoring(after: .idle, error: nil))
        #expect(EditLifecycle.interruptedPromptChange(from: .cancelling, to: cancelled) == nil)
    }

    @Test func retryingOrDismissingItForgetsThePrompt() {
        let retried = interrupted.applying(.retry).session
        #expect(EditLifecycle.interruptedPromptChange(from: .failed(.interrupted), to: retried) == .clear)
        let dismissed = interrupted.applying(.dismiss).session
        #expect(EditLifecycle.interruptedPromptChange(from: .failed(.interrupted), to: dismissed) == .clear)
    }

    @Test func otherChangesLeaveTheFileAlone() {
        let working = session(after: [.submit("x")])
        #expect(EditLifecycle.interruptedPromptChange(from: .idle, to: working) == nil)
        #expect(EditLifecycle.interruptedPromptChange(from: .failed(.interrupted), to: interrupted) == .save("add a tip key"))
    }

    // MARK: Closing the prompt sheet

    @Test func closingThePromptEmptyForgetsTheKeptRequest() {
        #expect(EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", phase: .idle))
        #expect(EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: " \n", phase: .idle))
    }

    @Test func closingThePromptWithTheRequestStillInItKeepsIt() {
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "add a tip key", phase: .idle))
    }

    /// The ring opens an empty prompt over a pill that offers Retry for the same request.
    @Test func closingAnEmptyPromptKeepsARequestThePillStillOffers() {
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", phase: .failed(.interrupted)))
    }

    /// While a restore is due the sheet opens for the versions only, and the request stays where it is.
    @Test func closingAnEmptyPromptKeepsARequestThatWasNeverPutInIt() {
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", phase: .idle, isOffered: true))
    }

    /// The ring's sheet can be open during an edit, and its request is on disk while the source is being put back.
    @Test(arguments: [EditSession.Phase.restoring(after: .failed(.interrupted), error: nil), .restoring(after: .failed(.didNotBuild), error: "full"), .writing])
    func closingAnEmptyPromptDuringAnEditKeepsTheRequest(phase: EditSession.Phase) {
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", phase: phase))
    }
}
