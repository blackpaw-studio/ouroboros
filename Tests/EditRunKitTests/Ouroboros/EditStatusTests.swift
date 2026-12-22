// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

private typealias Phase = EditSession.Phase
private typealias Failure = EditSession.Failure

private func status(_ phase: Phase, _ message: String? = nil) -> EditStatus? { EditStatus(phase: phase, message: message) }

private let failures: [Failure] = [
    .answered(reply: "It already does that."), .refused(category: "cyber"), .didNotBuild, .apiError("Overloaded"), .needsKey,
    .buildUnavailable("No SDK"), .interrupted, .contextFull, .couldNotStart("The disk is full."), .couldNotSwap("The disk is full."), .swapFailed,
]
private let working: [Phase] = [.writing, .building, .fixing, .readyToSwap, .swapping, .proving, .finishing(error: nil)]
private let restoring: [Phase] = [.restoring(after: .idle, error: nil), .restoring(after: .failed(.swapFailed), error: nil)]
private let stuck: [Phase] = [.restoring(after: .idle, error: "The disk is full."), .restoring(after: .failed(.swapFailed), error: "The disk is full."),
                              .finishing(error: "The disk is full.")]
private let everyPhase: [Phase] = [.idle, .cancelling, .questioned] + working + restoring + stuck + failures.map(Phase.failed)

/// Words that say the old source or version is in place again.
private let restoredClaims = ["is back", "are back", "restored", "undone", "nothing changed", "no change"]
private func claimsRestored(_ text: String) -> Bool { restoredClaims.contains { text.lowercased().contains($0) } }

@Suite struct EditStatusTests {
    @Test func idleShowsNothingAndEveryOtherPhaseSaysSomething() {
        for phase in everyPhase {
            #expect((status(phase) == nil) == (phase == .idle), "\(phase)")
            #expect(status(phase)?.title.isEmpty != true, "\(phase)")
        }
    }

    @Test func aQuestionShowsAPillThatReopensItAndOffersCancel() {
        let shown = status(.questioned)
        #expect(shown?.title == "The AI has a question")
        #expect(shown?.tone == .notice)
        #expect(shown?.actions == [.answer, .cancel])
        #expect(status(.questioned, "from last time") == shown, "words from earlier edits don't replace the question")
    }

    // MARK: Honest about the restore

    @Test func nothingClaimsARestoreBeforeItHasHappened() {
        for phase in working + restoring + stuck + [.cancelling] {
            let shown = status(phase)
            #expect(!claimsRestored([shown?.title, shown?.detail].compactMap { $0 }.joined(separator: " ")), "\(phase)")
        }
    }

    @Test func aFailedSwapSaysTheOldVersionIsBackEvenIfTheAgentSignedOffHappily() {
        let shown = status(.failed(.swapFailed), "Done! I added a split key.")
        #expect(shown?.title == "That change didn't work")
        #expect(shown?.detail.map(claimsRestored) == true)
    }

    @Test func aFailedRestoreShowsItsOwnReasonNotTheAgentsReply() {
        #expect(status(.restoring(after: .idle, error: "The disk is full."), "I added a split key.")?.detail == "The disk is full.")
        #expect(status(.finishing(error: "The disk is full."), "I added a split key.")?.detail == "The disk is full.")
    }

    @Test func cancellingSaysItWaitsForTheBuild() {
        #expect(status(.cancelling)?.detail?.contains("build") == true)
    }

    // MARK: Buttons

    /// The buttons must match what the session accepts, so none is ever a dead end.
    @Test func buttonsMatchWhatTheSessionAllows() {
        let id = EditSession.EditID(rawValue: 1)
        let start = [EditSession.Event.submit("add a tip key")]
        let built = start + [.agentEnded(id, .succeeded(launched: false), sourceChanged: true)]
        let swapping = built + [.swapBegan(id)]
        let failing = start + [.agentEnded(id, .turnLimit, sourceChanged: true)]
        let runs: [[EditSession.Event]] = [
            start, start + [.activity(id, .building)], start + [.activity(id, .fixing)], start + [.cancel], built, swapping,
            swapping + [.swapDrawn(id)], swapping + [.swapDrawn(id), .swapProved(id)],
            swapping + [.swapDrawn(id), .swapProved(id), .journalClearFailed(id, reason: "x")],
            failing, failing + [.restoreFailed(id, reason: "x")], failing + [.restored(id)],
        ]
        for events in runs {
            let session = events.reduce(EditSession()) { $0.applying($1).session }
            let actions = EditStatus(phase: session.phase, message: nil)?.actions ?? []
            let canDismiss = session.applying(.dismiss).session != session
            #expect(actions.contains(.cancel) == session.canCancel, "\(session.phase)")
            #expect(actions.contains(.retry) == session.canRetry, "\(session.phase)")
            #expect(actions.contains(.dismiss) == canDismiss, "\(session.phase)")
        }
    }

    // MARK: Recovery notice

    @Test func anInterruptedEditSaysWhatTheRecoveryFoundWhenThereIsSomethingToSay() throws {
        let notice = "Part of your calculator's code may still contain an unfinished change."
        #expect(try #require(status(.failed(.interrupted), notice)).detail == notice)
        #expect(try #require(status(.failed(.interrupted))).detail?.contains("Nothing changed") == true)
    }

    // MARK: Details

    @Test func theAgentsReplyIsShownWithoutMarkdownMarks() {
        #expect(status(.failed(.answered(reply: "It **already** has a `%` key.")))?.detail == "It already has a % key.")
    }

    @Test func anErrorKeepsItsPunctuation() {
        let body = #"{"type":"error","error":{"type":"invalid_request_error","message":"bad value for `max_tokens` **"}}"#
        #expect(status(.failed(.apiError(body)))?.detail == "bad value for `max_tokens` **")
    }

    @Test func theMessageFillsInWhenThePhaseHasNoText() {
        #expect(status(.failed(.answered(reply: nil)), "Which tip?")?.detail == "Which tip?")
        #expect(status(.failed(.didNotBuild), "Type 'Key' has no member 'tip'")?.detail == "Type 'Key' has no member 'tip'")
    }

    @Test func blankTextCountsAsNone() {
        #expect(status(.failed(.answered(reply: " \n")), "  ")?.detail == status(.failed(.answered(reply: nil)))?.detail)
        #expect(status(.restoring(after: .idle, error: " "))?.detail == nil)
    }

    @Test func aStaleMessageIsNotShownWhileWorking() {
        for phase in working + restoring { #expect(status(phase, "from last time") == status(phase), "\(phase)") }
    }

    @Test func aHugeMessageIsCut() {
        let detail = status(.failed(.answered(reply: String(repeating: "x", count: 50_000))))?.detail ?? ""
        #expect(detail.count <= EditStatus.longestDetail + 1 && detail.hasSuffix("…"))
    }

    @Test func aMissingKeySaysWhereToAddOne() {
        #expect(status(.failed(.needsKey), "401")?.detail?.contains("ring") == true)
    }

    @Test func onlyRealProblemsLookLikeProblems() {
        #expect(status(.failed(.answered(reply: "Hi")))?.tone == .notice)
        #expect(status(.failed(.didNotBuild))?.tone == .problem)
        for phase in stuck { #expect(status(phase)?.tone == .problem, "\(phase)") }
        for phase in working + restoring + [.cancelling] { #expect(status(phase)?.tone == .working, "\(phase)") }
    }

    // MARK: Announcements

    @Test func eachNewPhaseIsAnnouncedOnce() {
        #expect(EditStatus.announcement(from: .writing, to: .building, message: nil) == status(.building)?.title)
        #expect(EditStatus.announcement(from: .building, to: .building, message: nil) == nil)
        #expect(EditStatus.announcement(from: .idle, to: .idle, message: nil) == nil)
    }

    /// What recovery found about the data can arrive while the pill already shows something else.
    @Test func wordsThatChangeUnderTheSamePhaseAreAnnouncedOnce() {
        let before = EditStatus(phase: .failed(.interrupted), message: nil)
        let after = EditStatus(phase: .failed(.interrupted), message: "An earlier copy of your tape is in use.", title: "Earlier data")
        #expect(EditStatus.announcement(ofNewWordsFrom: before, to: after)?.contains("An earlier copy of your tape is in use.") == true)
        #expect(EditStatus.announcement(ofNewWordsFrom: after, to: after) == nil)
        #expect(EditStatus.announcement(ofNewWordsFrom: after, to: nil) == nil)
    }

    @Test func aFailureIsAnnouncedWithItsDetail() {
        let spoken = EditStatus.announcement(from: .writing, to: .failed(.didNotBuild), message: "Type 'Key' has no member 'tip'")
        #expect(spoken?.contains("no member 'tip'") == true)
    }

    @Test func goingIdleSaysHowTheEditEnded() {
        let finished = EditStatus.announcement(from: .finishing(error: nil), to: .idle, message: nil)
        let cancelled = EditStatus.announcement(from: .restoring(after: .idle, error: nil), to: .idle, message: nil)
        #expect(finished?.contains("new version") == true)
        #expect(cancelled == "The change is undone.")
        #expect(EditStatus.announcement(from: .failed(.didNotBuild), to: .idle, message: nil) == nil)   // dismissed by hand
    }

    // MARK: Long answers

    @Test func aLongAnswerIsAvailableInFullWhileThePillStaysShort() {
        let reply = String(repeating: "word ", count: 600) + "END"
        let shown = status(.failed(.answered(reply: reply)))
        #expect(shown?.fullDetail?.hasSuffix("END") == true)
        #expect((shown?.detail?.count ?? 0) <= EditStatus.longestDetail + 1)
    }

    @Test func aShortAnswerIsNotCutAndNeedsNoSheet() {
        let shown = status(.failed(.answered(reply: "It already does that.")))
        #expect(shown?.fullDetail == shown?.detail)
    }
}
