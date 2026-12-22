// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

/// A reset in the session: an edit with no AI in it.
@Suite struct ResetSessionTests {
    private typealias Event = EditSession.Event
    private let id = EditSession.EditID(rawValue: 1)
    private let built = AgentRunner.Outcome.succeeded(launched: false)

    private func drive(_ events: [Event], from start: EditSession = EditSession()) -> (session: EditSession, effects: [EditSession.Effect]) {
        events.reduce((start, [])) { so, event in
            let step = so.0.applying(event)
            return (step.session, so.1 + step.effects)
        }
    }

    /// An edit that ended with its request still offered.
    private func failedEdit(_ outcome: AgentRunner.Outcome = .cancelled) -> EditSession {
        drive([.submit("add a tip key"), .agentEnded(id, outcome, sourceChanged: false), .restored(id)]).session
    }

    private func toTheCheck(_ id: EditSession.EditID) -> [Event] {
        [.reset, .agentEnded(id, built, sourceChanged: true), .swapBegan(id), .swapDrawn(id)]
    }

    // MARK: Its course

    @Test func itStartsBuildingWithNoPrompt() {
        let (session, effects) = drive([.reset])
        #expect(session.phase == .building && session.isReset && session.prompt == nil && session.canCancel)
        #expect(effects == [.beginReset(id)])
    }

    @Test func itEndsLikeAnyChange() {
        let (session, effects) = drive(toTheCheck(id) + [.swapProved(id), .journalCleared(id)])
        #expect(session.phase == .idle && !session.isReset)
        #expect(effects == [.beginReset(id), .markSwapping(id), .clearJournal(id)])
    }

    @Test func itWaitsForTheEditThatIsRunning() {
        let running = drive([.submit("add a tip key")]).session
        #expect(running.applying(.reset) == .init(session: running, effects: []))
        let resetting = drive([.reset]).session
        #expect(resetting.applying(.reset) == .init(session: resetting, effects: []))
        #expect(resetting.applying(.submit("a tip key")).effects == [.rejectPrompt])
    }

    /// There is no agent whose code could be repaired.
    @Test func aCrashUndoesItAtOnceAndRetryResetsAgain() {
        let crashed = drive(toTheCheck(id) + [.swapFailed(id)])
        #expect(crashed.session.phase == .restoring(after: .failed(.swapFailed), error: nil) && !crashed.session.neededRepair)
        #expect(crashed.effects.last == .restoreSource(id))
        let failed = drive([.restored(id)], from: crashed.session).session
        #expect(failed.canRetry)
        #expect(failed.applying(.retry).effects == [.beginReset(.init(rawValue: 2))])
    }

    @Test(arguments: [AgentRunner.Outcome.failedBuilds([]), .buildUnavailable("The compiler is busy"), .endedWithoutBuild])
    func aFailedBuildPutsTheSourceBackAndCanBeRetried(outcome: AgentRunner.Outcome) {
        let (session, effects) = drive([.reset, .agentEnded(id, outcome, sourceChanged: false), .restored(id)])
        guard case .failed = session.phase else { Issue.record("\(session.phase)"); return }
        #expect(effects == [.beginReset(id), .restoreSource(id)] && session.canRetry)
        #expect(session.applying(.dismiss).session.phase == .idle)
    }

    @Test func aCancelledOnePutsTheSourceBackOnceTheBuildHasEnded() {
        let cancelled = drive([.reset, .cancel])
        #expect(cancelled.session.phase == .cancelling)
        let (session, effects) = drive([.agentEnded(id, built, sourceChanged: true), .restored(id)], from: cancelled.session)
        #expect(session.phase == .idle && effects == [.restoreSource(id)])
    }

    // MARK: No AI request

    /// Every event there is, about the edit in the session or an older one.
    private func everyEvent(_ id: EditSession.EditID) -> [Event] {
        let outcomes: [AgentRunner.Outcome] = [built, .answered, .refused(category: nil), .failedBuilds([]), .turnLimit, .endedWithoutBuild,
                                               .apiError("e"), .needsKey, .missingKey, .buildUnavailable("b"), .cancelled, .contextFull, .newChatNeeded(detail: "d")]
        return [.reset, .activity(id, .writing), .activity(id, .building), .activity(id, .fixing), .beginFailed(id, reason: "r"), .cancel,
                .swapBegan(id), .markSwappingFailed(id, reason: "r"), .swapDrawn(id), .swapProved(id), .swapFailed(id), .swapKilled(id),
                .broughtBack(id), .notBroughtBack(id, wasLeft: true), .notBroughtBack(id, wasLeft: false), .swapLost(id, reason: "r"), .swapUndone(id),
                .restored(id), .restoreFailed(id, reason: "r"), .keptInstead(id, hasChange: true), .keptInstead(id, hasChange: false),
                .journalCleared(id), .journalClearFailed(id, reason: "r"), .retry, .retryRestore(id), .dismiss]
            + outcomes.flatMap { [.agentEnded(id, $0, sourceChanged: true), .agentEnded(id, $0, sourceChanged: false)] }
    }

    /// Every state a reset can get into, by any order of events. None of them ever asks for the agent. Also with a request
    /// waiting, which only its own Retry may send.
    @Test func noOrderOfEventsMakesAResetStartTheAgent() {
        for start in [EditSession(), failedEdit(), failedEdit(.failedBuilds([]))] {
            var seen: Set<String> = [], waiting = [start.applying(.reset).session]
            while let session = waiting.popLast() {
                // Retry gives it a new ID, and the rest doesn't depend on which.
                guard session.isReset, seen.insert("\(session.phase) \(session.canRetry) \(session.neededRepair)").inserted else { continue }
                for event in everyEvent(session.editID) {
                    let step = session.applying(event)
                    for effect in step.effects {
                        switch effect {
                        case .begin, .repair, .bringBack: Issue.record("\(event) in \(session.phase) gave \(effect)")
                        default: break
                        }
                    }
                    waiting.append(step.session)
                }
            }
            #expect(seen.count > 20, "it got everywhere: \(seen.count)")
        }
    }

    /// Nothing runs that leaving the app would have to stop, and iOS lets a compile go on where it was.
    @Test func leavingTheAppDoesNotEndIt() {
        #expect(!EditLifecycle.stopsAgentOnBackground(drive([.reset]).session))
        #expect(EditLifecycle.stopsAgentOnBackground(drive([.submit("add a tip key")]).session))
    }

    // MARK: A request that waits to be retried

    private func endings(_ id: EditSession.EditID) -> [[Event]] {
        let failed: [Event] = [.reset, .agentEnded(id, .failedBuilds([]), sourceChanged: false), .restored(id)]
        let again = EditSession.EditID(rawValue: id.rawValue + 1)
        return [
            toTheCheck(id) + [.swapProved(id), .journalCleared(id)],
            toTheCheck(id) + [.swapUndone(id), .restored(id)],
            toTheCheck(id) + [.swapFailed(id), .restored(id), .dismiss],
            [.reset, .cancel, .agentEnded(id, .cancelled, sourceChanged: false), .restored(id)],
            [.reset, .beginFailed(id, reason: "full"), .dismiss],
            failed + [.dismiss],
            failed + [.retry, .agentEnded(again, .failedBuilds([]), sourceChanged: false), .restored(again), .dismiss],
            failed + [.reset, .agentEnded(again, built, sourceChanged: true), .swapBegan(again), .swapDrawn(again), .swapProved(again), .journalCleared(again)],
            [.reset, .agentEnded(id, .cancelled, sourceChanged: false), .restored(id), .dismiss],
        ]
    }

    @Test(arguments: [AgentRunner.Outcome.cancelled, .failedBuilds([])])
    func howeverAResetEndsTheRequestIsOfferedAgain(outcome: AgentRunner.Outcome) {
        let before = failedEdit(outcome)
        for events in endings(.init(rawValue: 2)) {
            let after = drive(events, from: before).session
            #expect(after.phase == before.phase && after.prompt == "add a tip key" && !after.isReset, "\(events)")
            #expect(after.applying(.retry).effects == [.begin(.init(rawValue: after.editID.rawValue + 1), prompt: "add a tip key")])
        }
    }

    @Test func aRequestThatWasCancelledIsNotOfferedAgain() {
        let cancelled = drive([.submit("x"), .cancel, .agentEnded(id, .cancelled, sourceChanged: false), .restored(id)]).session
        #expect(drive(endings(.init(rawValue: 2))[0], from: cancelled).session.phase == .idle)
    }

    /// The copy on disk is what is left of the request if the app is closed meanwhile. It may also be from an earlier run,
    /// which the session knows nothing of.
    @Test func theCopyOnDiskIsThereAllAlong() {
        let idle = EditSession()
        for (before, first) in [(failedEdit(), 2), (idle, 1)] {
            for events in endings(.init(rawValue: first)) {
                var session = before, onDisk: String? = "add a tip key"
                for event in events {
                    let next = session.applying(event).session
                    switch EditLifecycle.interruptedPromptChange(from: session, to: next) {
                    case .save(let prompt): onDisk = prompt
                    case .clear: onDisk = nil
                    case nil: break
                    }
                    session = next
                    #expect(onDisk == "add a tip key", "\(event) in \(events)")
                }
            }
        }
    }

    /// Closing the prompt empty deletes a request that is nowhere else, not one that waits beside the reset.
    @Test func closingThePromptEmptyKeepsTheRequestThatWaits() {
        let second = EditSession.EditID(rawValue: 2)
        let failed = drive([.reset, .agentEnded(second, .failedBuilds([]), sourceChanged: false), .restored(second)], from: failedEdit()).session
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: " ", session: failed))
        #expect(EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: " ", session: EditSession()))
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: " ", session: drive([.reset]).session), "nothing is decided while it runs")
    }

    @Test func aNewRequestReplacesTheOneThatWaited() {
        let failed = drive([.reset, .agentEnded(.init(rawValue: 2), .failedBuilds([]), sourceChanged: false), .restored(.init(rawValue: 2))], from: failedEdit()).session
        let next = failed.applying(.submit("add a square key")).session
        #expect(EditLifecycle.interruptedPromptChange(from: failed, to: next) == .clear)
        #expect(next.prompt == "add a square key" && !next.isReset)
    }

    // MARK: Words

    private func detail(_ failure: EditSession.Failure, isReset: Bool = true) -> EditStatus? {
        EditPillContent.make(phase: .failed(failure), recoveryNotice: nil, interruptedPrompt: nil, isRecoveryPending: false, isReset: isReset)?.status
    }

    @Test func aBuildThatFailedSaysSoAndOffersRetry() throws {
        let status = try #require(detail(.didNotBuild))
        #expect(status.detail == "The original couldn't be built. Your calculator is unchanged.")
        #expect(status.title == "Couldn't reset" && status.actions == [.retry, .dismiss] && status.tone == .problem)
        #expect(detail(.didNotBuild, isReset: false)?.title == "That change didn't build")
    }

    @Test func whatThePersonCanDoAboutItIsSaid() throws {
        for failure in [EditSession.Failure.couldNotStart("It failed: No space left on device"), .couldNotSwap("It failed: No space left on device")] {
            #expect(try #require(detail(failure)?.detail).contains("free space"))
        }
        #expect(try #require(detail(.buildUnavailable("Get the iOS SDK to build"))?.detail).contains("Get it in Settings"))
        #expect(try #require(detail(.swapFailed)?.detail).contains("The version you had is back."))
    }
}
