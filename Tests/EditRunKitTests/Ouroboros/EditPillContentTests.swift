// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

@Suite struct EditPillContentTests {
    private func pill(_ phase: EditSession.Phase = .idle, notice: RecoveryNotice? = nil, left: LeftVersion? = nil, interrupted: String? = nil,
                      pending: Bool = false, unsaved: Bool = false) -> EditPillContent? {
        EditPillContent.make(phase: phase, recoveryNotice: notice, leftVersion: left, interruptedPrompt: interrupted, isRecoveryPending: pending,
                             isUnsaved: unsaved)
    }

    private let damaged = RecoveryNotice.sourceMayBeUnfinished

    @Test func nothingToShowWhenIdleAndClean() {
        #expect(pill() == nil)
    }

    @Test func aDamagedCheckpointIsSaidOutLoudEvenWhenIdle() throws {
        let content = try #require(pill(notice: damaged))
        #expect(content.phase == .failed(.interrupted))
        #expect(content.message?.contains("may") == true)
    }

    @Test func aDamagedCheckpointIsNotHiddenBehindAnUnchangedMessage() throws {
        let content = try #require(pill(.failed(.didNotBuild), notice: damaged))
        #expect(content.message == EditCopy.notice(for: damaged))
    }

    @Test func aFailureCarriesNoMessageOfItsOwnSoItsTitleIsNotRepeatedUnderneath() throws {
        for failure: EditSession.Failure in [.didNotBuild, .refused(category: nil), .needsKey, .contextFull, .swapFailed] {
            #expect(try #require(pill(.failed(failure))).message == nil, "\(failure)")
        }
    }

    @Test func anInterruptedRequestIsOfferedAgain() throws {
        let content = try #require(pill(interrupted: "add a key"))
        #expect(content.phase == .failed(.interrupted))
    }

    @Test func aRestoreStillDueAlwaysLeavesARetry() throws {
        let content = try #require(pill(pending: true))
        guard case .restoring(_, let error) = content.phase else { Issue.record("expected restoring"); return }
        #expect(error != nil)
    }

    @Test func aRunningEditShowsItsOwnPhase() throws {
        let content = try #require(pill(.building))
        #expect(content.phase == .building && content.message == nil)
    }

    @Test func aPlainInterruptionCarriesNoMessageSoTheStatusUsesItsOwnWords() throws {
        #expect(try #require(pill(interrupted: "add a key")).message == nil)
        #expect(try #require(pill(.failed(.interrupted))).message == nil)
    }

    @Test func aNoticeAloneIsTheWholeMessageOfAnInterruption() throws {
        let content = try #require(pill(.failed(.interrupted), notice: damaged))
        #expect(content.message == EditCopy.notice(for: damaged))
    }

    // MARK: Other data

    private func status(_ phase: EditSession.Phase, _ notice: RecoveryNotice, pending: Bool = false) throws -> EditStatus {
        let content = try #require(pill(phase, notice: notice, pending: pending))
        return try #require(content.status)
    }

    /// Going back isn't a change that was interrupted, and there is nothing to retry.
    @Test(arguments: [RecoveryNotice.usingEarlierData, .entriesSetAside, .earlierDataKept])
    func aNoticeAboutTheDataHasItsOwnTitle(notice: RecoveryNotice) throws {
        let status = try status(.idle, notice)
        #expect(!status.title.contains("change") && status.detail == EditCopy.notice(for: notice))
        #expect(status.actions == [.dismiss] && status.tone == .notice)
    }

    /// The last good version wouldn't start on what a failed edit left.
    @Test func aNoticeAboutTheDataIsShownBesideAFailedEditToo() throws {
        for failure in [EditSession.Failure.swapFailed, .couldNotSwap("It couldn't be signed.")] {
            let detail = try #require(try status(.failed(failure), .usingEarlierData).detail)
            #expect(detail.contains(EditCopy.notice(for: .usingEarlierData)))
            #expect(detail != EditCopy.notice(for: .usingEarlierData), "and why the edit failed")
        }
    }

    @Test func aNoticeIsShownBesideARestoreThatIsStillDue() throws {
        let status = try status(.idle, .usingEarlierData, pending: true)
        #expect(status.detail?.contains(EditCopy.notice(for: .usingEarlierData)) == true && status.actions == [.retry])
    }

    // MARK: A version that kept stopping

    private let left = LeftVersion(number: 5, backTo: 4, hadDrawn: true)

    @Test func goingBackByItselfNamesBothVersions() throws {
        let status = try #require(pill(left: left)?.status)
        #expect(status.detail == "Version 5 kept stopping, so version 4 is back." && status.actions == [.dismiss])
        let never = try #require(pill(left: LeftVersion(number: 5, backTo: 4, hadDrawn: false))?.status)
        #expect(never.detail == "Version 5 didn't start, so version 4 is back.")
    }

    @Test func whatHappenedToTheDataIsSaidWithIt() throws {
        let detail = try #require(pill(notice: .usingEarlierData, left: left)?.status?.detail)
        #expect(detail.contains("Version 5 kept stopping, so version 4 is back.") && detail.contains(EditCopy.notice(for: .usingEarlierData)))
    }

    /// It is the newest thing that happened. An older failure or request is still there once this has been seen.
    @Test func itComesBeforeAnOlderFailureOrRequest() throws {
        for phase in [EditSession.Phase.idle, .failed(.refused(category: nil)), .failed(.answered(reply: "It's there already."))] {
            let status = try #require(pill(phase, left: left, interrupted: "add a key")?.status)
            #expect(status.detail == "Version 5 kept stopping, so version 4 is back." && status.actions == [.dismiss], "\(phase)")
        }
        #expect(try #require(pill(.building, left: left)).phase == .building)
    }

    @Test func itIsAnnounced() {
        let spoken = EditStatus.announcement(ofNewWordsFrom: EditStatus(phase: .proving, message: nil), to: pill(left: left)?.status)
        #expect(spoken?.contains("Version 5 kept stopping, so version 4 is back.") == true)
    }

    // MARK: Retry only where there is something to retry

    @Test(arguments: [RecoveryNotice.requestLost, .sourceMayBeUnfinished])
    func aNoticeAboutALostRequestCanOnlyBeDismissed(notice: RecoveryNotice) throws {
        #expect(try #require(pill(notice: notice)?.status).actions == [.dismiss])
        #expect(try #require(pill(notice: notice, interrupted: "add a key")?.status).actions == [.retry, .dismiss])
        #expect(try #require(pill(.failed(.interrupted), notice: notice)?.status).actions == [.retry, .dismiss])
    }

    // MARK: A version that isn't saved

    /// Going back worked, and couldn't be saved. Nothing is being undone.
    @Test func aVersionThatCouldNotBeSavedSaysThat() throws {
        for phase in [EditSession.Phase.idle, .failed(.didNotBuild)] {
            let status = try #require(pill(phase, pending: true, unsaved: true)?.status)
            #expect(status.title == "Couldn't save this version" && status.actions == [.retry] && status.tone == .problem)
            #expect(status.detail?.contains("undo") == false && status.detail?.contains("put back") == false)
        }
        #expect(try #require(pill(pending: true)?.status).title == "Couldn't undo the change")
    }

    // MARK: A second check that failed

    /// The app died in the check, and then the version did. The Log says why, so the pill can't say that nothing happened.
    @Test func aVersionThatStoppedInItsSecondCheckSaysWhatTheLogSays() throws {
        let status = try #require(pill(notice: .stoppedInCheck, interrupted: "add a key")?.status)
        #expect(status.detail?.contains("Nothing changed") == false && status.actions == [.retry, .dismiss] && status.tone == .problem)
        var attempt = try #require(RecoveredAttempt(journal: nil, openEntry: "a", compile: nil))
        attempt.wasCheckedAgain = true
        guard case .ended(.failed(let logged)) = attempt.ending(current: 0) else { Issue.record("not logged as failed"); return }
        #expect(status.detail == logged)
    }

    // MARK: Work that isn't an edit's

    /// Going back, or checking a version again after the app died: the session knows nothing of either.
    @Test func whatTheDriverDoesWithNoEditIsShownAndOutranksAnOldFailure() throws {
        func pill(_ phase: EditSession.Phase, _ activity: SwapCover.Activity?, pending: Bool = false) -> EditPillContent? {
            EditPillContent.make(phase: phase, activity: activity, recoveryNotice: nil, interruptedPrompt: "add a key", isRecoveryPending: pending)
        }
        for phase in [EditSession.Phase.idle, .failed(.swapFailed)] {
            #expect(try #require(pill(phase, .checking, pending: true)).phase == .proving)
            #expect(try #require(pill(phase, .switching)).phase == .swapping)
        }
        #expect(try #require(pill(.building, .checking)).phase == .building)
        #expect(EditStatus(phase: .proving, message: nil)?.title == "Checking this version…")
    }

    // MARK: A request that couldn't be kept on disk

    @Test func aRequestThatCouldNotBeSavedSaysSo() throws {
        func pill(_ phase: EditSession.Phase, notice: RecoveryNotice? = nil, interrupted: String? = nil) -> EditPillContent? {
            EditPillContent.make(phase: phase, recoveryNotice: notice, interruptedPrompt: interrupted, isRecoveryPending: false,
                                 isPromptUnsaved: true)
        }
        #expect(try #require(pill(.failed(.interrupted))).message == EditCopy.promptUnsaved)
        #expect(try #require(pill(.idle, interrupted: "add a key")).message == EditCopy.promptUnsaved)
        #expect(try #require(pill(.failed(.interrupted), notice: damaged)).message?.contains(EditCopy.promptUnsaved) == true)
        #expect(try #require(pill(.building)).message == nil)
        #expect(pill(.idle) == nil)
    }

    /// Retry on a reset that failed resets again, so it can't be what saves the request that waits beside it.
    @Test(arguments: [EditSession.Failure.interrupted, .couldNotStart("Nothing to go back to."), .swapFailed])
    func aFailedResetDoesNotOfferToSaveTheRequestThatWaits(failure: EditSession.Failure) throws {
        let pill = try #require(EditPillContent.make(phase: .failed(failure), recoveryNotice: nil, interruptedPrompt: nil, isRecoveryPending: false,
                                                     isPromptUnsaved: true, isReset: true))
        #expect(pill.message == EditCopy.resetMessage(for: failure) && pill.canRetry == true)
    }
}
