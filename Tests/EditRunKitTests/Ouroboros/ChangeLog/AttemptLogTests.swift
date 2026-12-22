// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// What the log is told when an edit in this process ends.
@Suite struct AttemptLogTests {
    private typealias ID = EditSession.EditID

    /// Runs the events through a session, and returns each ending the log was told of.
    private func endings(_ events: [EditSession.Event]) -> [AttemptLog.Ending] {
        var session = EditSession(), log = AttemptLog(), found: [AttemptLog.Ending] = []
        for event in events {
            let next = session.applying(event).session
            if let ending = log.ending(of: event, from: session.phase, to: next) { found.append(ending) }
            session = next
        }
        return found
    }

    private let one = ID(rawValue: 1), two = ID(rawValue: 2)
    private var ready: [EditSession.Event] { [.submit("a key"), .agentEnded(one, .succeeded(launched: false), reply: "Added.", sourceChanged: true)] }
    private var drawn: [EditSession.Event] { ready + [.swapBegan(one), .swapDrawn(one)] }

    @Test func aVersionIsKeptOnlyOnceItHasPassedItsCheckAndIsSaved() {
        #expect(endings(drawn) == [])
        #expect(endings(drawn + [.swapProved(one)]) == [], "it isn't saved yet")
        #expect(endings(drawn + [.swapProved(one), .journalClearFailed(one, reason: "full")]) == [])
        #expect(endings(drawn + [.swapProved(one), .journalCleared(one)]) == [.kept])
        #expect(endings(drawn + [.swapProved(one), .journalClearFailed(one, reason: "full"), .retry, .journalCleared(one)]) == [.kept])
    }

    @Test func cancellingAndGoingBackDuringTheCheckSayDifferentThings() throws {
        let cancelled = endings([.submit("a key"), .cancel, .agentEnded(one, .cancelled, sourceChanged: false), .restored(one)])
        let undone = endings(drawn + [.swapUndone(one), .restored(one)])
        #expect(cancelled == [.ended(.cancelled(reason: AttemptLog.cancelled))] && undone == [.ended(.cancelled(reason: AttemptLog.undone))])
        #expect(AttemptLog.cancelled != AttemptLog.undone)
    }

    @Test func aFailureIsLoggedWithItsReasonOnceTheSourceIsBack() {
        let failing: [EditSession.Event] = [.submit("a key"), .agentEnded(one, .failedBuilds([]), sourceChanged: true)]
        #expect(endings(failing) == [])
        #expect(endings(failing + [.restoreFailed(one, reason: "full")]) == [])
        #expect(endings(failing + [.restored(one)]) == [.ended(.failed(reason: EditCopy.message(for: .didNotBuild)))])
        #expect(endings(drawn + [.swapKilled(one), .restored(one)]) == [.ended(.failed(reason: EditCopy.message(for: .swapFailed)))])
        #expect(endings([.submit("a key"), .beginFailed(one, reason: "full")]) == [.ended(.failed(reason: EditCopy.message(for: .couldNotStart("full"))))])
    }

    @Test func anAnswerAndAnInterruptionAreNotFailures() {
        #expect(endings([.submit("a key"), .agentEnded(one, .answered, reply: "It has one.", sourceChanged: false), .restored(one)]) == [.ended(.answered)])
        // The app was left, so the host stopped the agent.
        #expect(endings([.submit("a key"), .agentEnded(one, .cancelled, sourceChanged: false), .restored(one)]) == [.ended(.interrupted(compile: nil))])
    }

    @Test func aRetryIsAnAttemptOfItsOwn() {
        let failed: [EditSession.Event] = [.submit("a key"), .agentEnded(one, .failedBuilds([]), sourceChanged: true), .restored(one)]
        #expect(endings(failed + [.retry]).count == 1)
        #expect(endings(failed + [.retry, .cancel, .agentEnded(two, .cancelled, sourceChanged: false), .restored(two)]).last
                == .ended(.cancelled(reason: AttemptLog.cancelled)))
        #expect(endings(failed + [.dismiss]).count == 1, "dismissing the pill ends nothing")
    }

    @Test func aRepairIsPartOfTheSameAttempt() {
        let repairing = drawn + [.swapFailed(one), .broughtBack(one)]
        let again: [EditSession.Event] = [.agentEnded(one, .succeeded(launched: false), sourceChanged: true), .swapBegan(one)]
        #expect(endings(repairing).isEmpty)
        #expect(endings(repairing + again + [.swapDrawn(one), .swapProved(one), .journalCleared(one)]) == [.kept])
        #expect(endings(repairing + again + [.swapFailed(one), .restored(one)])
            == [.ended(.failed(reason: EditCopy.message(for: .swapFailed)))])
        #expect(endings(repairing + [.cancel, .agentEnded(one, .cancelled, sourceChanged: true), .restored(one)])
            == [.ended(.cancelled(reason: AttemptLog.cancelled))])
    }

    @Test func onlyTheFirstFailureIsLoggedAsARepair() {
        func marks(_ events: [EditSession.Event]) -> [Bool] {
            var session = EditSession()
            return events.map { event in
                session = session.applying(event).session
                return AttemptLog.needsRepair(event, to: session)
            }
        }
        let again: [EditSession.Event] = [.broughtBack(one), .agentEnded(one, .succeeded(launched: false), sourceChanged: true), .swapBegan(one), .swapFailed(one)]
        #expect(marks(drawn + [.swapFailed(one)] + again).filter { $0 }.count == 1)
        #expect(!marks(drawn + [.swapKilled(one)]).contains(true))
    }

    @Test func whatOpenAnywayKeptDecidesHowTheEditEnded() {
        let stuck = drawn + [.swapKilled(one), .restoreFailed(one, reason: "damaged")]
        #expect(endings(stuck + [.keptInstead(one, hasChange: true)]) == [.kept])
        #expect(endings(stuck + [.keptInstead(one, hasChange: false)]) == [.ended(.interrupted(compile: nil))])
    }
}

/// What becomes of the entry of an edit the app died in.
@Suite struct RecoveredAttemptTests {
    private func journal(_ kind: EditJournal.Kind = .edit, entry: String? = "e1") -> EditJournal {
        EditJournal(kind: kind, phase: .editing, target: 3, prompt: "a key", previous: 2, logEntryID: entry)
    }

    @Test func nothingIsFoundWhenNoEditWasOpen() {
        #expect(RecoveredAttempt(journal: nil, openEntry: nil, compile: nil) == nil)
        #expect(RecoveredAttempt(journal: journal(entry: nil), openEntry: nil, compile: nil) == nil)
    }

    @Test func anEditThatWasUndoneAtBootWasInterrupted() throws {
        let found = try #require(RecoveredAttempt(journal: journal(), openEntry: nil, compile: "edit"))
        #expect(found.entryID == "e1" && found.ending(current: 2) == .ended(.interrupted(compile: "edit")))
    }

    /// The app died after it was saved, or it was checked again and kept.
    @Test func anEditWhoseVersionIsCurrentWasKept() throws {
        var found = try #require(RecoveredAttempt(journal: journal(), openEntry: nil, compile: nil))
        #expect(found.ending(current: 3) == .kept)
        found.wasCheckedAgain = true
        #expect(found.ending(current: 3) == .kept)
    }

    @Test func oneThatFailedItsSecondCheckFailedAndOneThatWasLeftWasCancelled() throws {
        var found = try #require(RecoveredAttempt(journal: journal(), openEntry: nil, compile: nil))
        found.wasCheckedAgain = true
        #expect(found.ending(current: 2) == .ended(.failed(reason: RecoveredAttempt.didNotLast)))
        found.wasUndone = true
        #expect(found.ending(current: 2) == .ended(.cancelled(reason: AttemptLog.undone)))
    }

    /// A damaged journal can't name the entry, and the number Open anyway saves under says nothing about what is in it.
    @Test func withNoUsableJournalTheOpenEntryIsTheOneAndOnlyTheChangeItselfCounts() throws {
        var found = try #require(RecoveredAttempt(journal: nil, openEntry: "e7", compile: nil))
        #expect(found.entryID == "e7" && found.ending(current: 3) == .ended(.interrupted(compile: nil)))
        found.wasKept = true
        #expect(found.ending(current: 3) == .kept)
        let anyway = try #require(RecoveredAttempt(journal: journal(.openAnyway), openEntry: "e7", compile: nil))
        #expect(anyway.entryID == "e1" && anyway.ending(current: 3) == .ended(.interrupted(compile: nil)))
    }
}
