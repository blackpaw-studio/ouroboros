// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
@testable import EditRunKit

/// The one repair a failed new version gets.
@Suite struct EditSessionRepairTests {
    private static let id = EditSession.EditID(rawValue: 1)
    private static let works = AgentRunner.Outcome.succeeded(launched: false)
    private static let swapping: [EditSession.Event] = [
        .submit("add a tip key"), .agentEnded(id, works, sourceChanged: true), .swapBegan(id),
    ]
    private static let proving = swapping + [.swapDrawn(id)]
    private static let bringingBack = swapping + [.swapFailed(id)]
    private static let repairing = bringingBack + [.broughtBack(id)]
    /// The repaired version has been built and installed.
    private static let swappingAgain = repairing + [.agentEnded(id, works, sourceChanged: true), .swapBegan(id)]

    private func drive(_ events: [EditSession.Event]) -> (session: EditSession, effects: [EditSession.Effect]) {
        events.reduce((EditSession(), [])) { so, event in
            let step = so.0.applying(event)
            return (step.session, so.1 + step.effects)
        }
    }

    // MARK: Getting one

    @Test func aFailedSwapBringsTheLastGoodVersionBackAndThenAsksForOneRepair() {
        for events in [Self.swapping, Self.proving] {
            let failed = drive(events + [.swapFailed(Self.id)])
            #expect(failed.session.phase == .fixing && failed.session.canCancel && !failed.session.canSubmit)
            #expect(failed.effects.last == .bringBack(Self.id) && !failed.effects.contains(.restoreSource(Self.id)), "the failed source stays")

            let back = failed.session.applying(.broughtBack(Self.id))
            #expect(back.session.phase == .fixing && back.effects == [.repair(Self.id)])
            #expect(back.session.applying(.broughtBack(Self.id)).effects.isEmpty, "only once")
        }
    }

    @Test func aSecondFailureRestoresAndEnds() {
        for events in [Self.swappingAgain, Self.swappingAgain + [.swapDrawn(Self.id)]] {
            let (session, effects) = drive(events + [.swapFailed(Self.id)])
            #expect(session.phase == .restoring(after: .failed(.swapFailed), error: nil) && effects.last == .restoreSource(Self.id))
            #expect(effects.filter { $0 == .repair(Self.id) }.count == 1)
            #expect(session.applying(.restored(Self.id)).session.phase == .failed(.swapFailed))
        }
    }

    @Test(arguments: [
        (EditSession.Event.swapLost(id, reason: "unsigned"), EditSession.AfterRestore.failed(.couldNotSwap("unsigned"))),
        (.swapKilled(id), .failed(.swapFailed)), (.swapUndone(id), .idle),
        (.markSwappingFailed(id, reason: "full"), .failed(.couldNotSwap("full"))),
    ])
    func anEndThatIsNotItsOwnFaultGetsNone(event: EditSession.Event, after: EditSession.AfterRestore) {
        let (session, effects) = drive(Self.swapping + [event])
        #expect(session.phase == .restoring(after: after, error: nil) && effects.last == .restoreSource(Self.id))
        #expect(!effects.contains(.bringBack(Self.id)))
    }

    @Test func aRepairedVersionIsKeptLikeAnyOther() {
        let (session, effects) = drive(Self.swappingAgain + [.swapDrawn(Self.id), .swapProved(Self.id), .journalCleared(Self.id)])
        #expect(session.phase == .idle && effects.last == .clearJournal(Self.id))
    }

    @Test func theNextRequestMayHaveItsOwnRepair() {
        let (session, _) = drive(Self.swappingAgain + [.swapFailed(Self.id), .restored(Self.id), .retry])
        let next = EditSession.EditID(rawValue: 2)
        let failed = [.agentEnded(next, Self.works, sourceChanged: true), .swapBegan(next), .swapFailed(next)]
            .reduce(EditSession.Step(session: session, effects: [])) { $0.session.applying($1) }
        #expect(failed.effects == [.bringBack(next)])
    }

    // MARK: What the repair comes to

    /// Whatever the agent said, what the person has to know is that the change didn't work.
    @Test(arguments: [
        (AgentRunner.Outcome.succeeded(launched: false), false), (.answered, false), (.refused(category: nil), true),
        (.failedBuilds([]), true), (.turnLimit, true), (.endedWithoutBuild, true), (.contextFull, true),
    ])
    func aRepairThatGivesNothingNewDropsTheEdit(outcome: AgentRunner.Outcome, changed: Bool) {
        let (session, effects) = drive(Self.repairing + [.agentEnded(Self.id, outcome, reply: "Looks fine.", sourceChanged: changed)])
        #expect(session.phase == .restoring(after: .failed(.swapFailed), error: nil) && effects.last == .restoreSource(Self.id))
    }

    @Test(arguments: [
        (AgentRunner.Outcome.needsKey, EditSession.Failure.needsKey), (.apiError("503"), .apiError("503")), (.cancelled, .interrupted),
    ])
    func aRepairThatCouldNotBeDoneSaysWhy(outcome: AgentRunner.Outcome, failure: EditSession.Failure) {
        #expect(drive(Self.repairing + [.agentEnded(Self.id, outcome, sourceChanged: true)]).session.phase
            == .restoring(after: .failed(failure), error: nil))
    }

    @Test func thePillSaysFixingWhateverTheAgentIsDoing() {
        for activity in [EditSession.Activity.writing, .building, .fixing] {
            #expect(drive(Self.repairing + [.activity(Self.id, activity)]).session.phase == .fixing)
        }
    }

    // MARK: Stopping it

    @Test func cancelDuringTheRepairStopsTheAgentAndRestores() {
        let (cancelling, effects) = drive(Self.repairing + [.cancel])
        #expect(cancelling.phase == .cancelling && effects.last == .cancelAgent(Self.id))
        let end = cancelling.applying(.agentEnded(Self.id, .cancelled, sourceChanged: true))
        #expect(end.session.phase == .restoring(after: .idle, error: nil) && end.effects == [.restoreSource(Self.id)])
    }

    /// No agent runs yet, and the last good version may be half back. So it waits for that.
    @Test func cancelBeforeTheAgentStartsMeansItNeverDoes() {
        let (cancelling, effects) = drive(Self.bringingBack + [.cancel])
        #expect(cancelling.phase == .cancelling && effects.last == .bringBack(Self.id))
        for event in [EditSession.Event.broughtBack(Self.id), .notBroughtBack(Self.id, wasLeft: false), .notBroughtBack(Self.id, wasLeft: true)] {
            let end = cancelling.applying(event)
            #expect(end.session.phase == .restoring(after: .idle, error: nil) && end.effects == [.restoreSource(Self.id)])
        }
    }

    @Test(arguments: [(false, EditSession.Failure.swapFailed), (true, .interrupted)])
    func withoutTheLastGoodVersionOnScreenThereIsNoRepair(wasLeft: Bool, failure: EditSession.Failure) {
        let (session, effects) = drive(Self.bringingBack + [.notBroughtBack(Self.id, wasLeft: wasLeft)])
        #expect(session.phase == .restoring(after: .failed(failure), error: nil) && effects.last == .restoreSource(Self.id))
    }

    @Test func theFirstRunCannotMoveARepairThatHasNotStarted() {
        let (waiting, _) = drive(Self.bringingBack)
        for event in [EditSession.Event.agentEnded(Self.id, Self.works, sourceChanged: true), .activity(Self.id, .writing), .swapFailed(Self.id)] {
            #expect(waiting.applying(event) == .init(session: waiting, effects: []))
        }
    }
}
