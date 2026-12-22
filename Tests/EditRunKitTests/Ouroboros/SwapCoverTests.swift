// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// The rules a swap must never break, on the pure reducer.
@Suite struct SwapCoverTests {
    typealias C = SwapCover

    static let picture = Data("old version".utf8)

    func run(_ events: [C.Event], from state: C = C()) -> (state: C, effects: [C.Effect]) {
        events.reduce((state, [])) { acc, event in
            let step = acc.0.applying(event)
            return (step.state, acc.1 + step.effects)
        }
    }

    /// The calculator is open and drawn: launch 1.
    var showing: C { run([.openRequested, .coverCommitted, .launchStarted(1), .drawn(1)]).state }
    /// A swap whose new guest (launch 2) is starting behind the old version's picture.
    var swapping: C { run([.swapRequested, .captured(Self.picture), .coverCommitted, .swapRecorded], from: showing).state }

    func launches(_ effects: [C.Effect]) -> [C.Effect] {
        effects.filter { if case .launch = $0 { true } else { false } }
    }

    // MARK: The good path

    @Test func aSwapShieldsCapturesCoversRecordsThenLaunchesAndUncoversWhenDrawn() {
        var state = showing
        #expect(state.screen == .guest)
        var effects: [C.Effect] = []
        func send(_ event: C.Event) { let step = state.applying(event); state = step.state; effects = step.effects }

        send(.swapRequested)
        #expect(state.screen == .shield && effects == [.capture], "no key press may land after the picture")
        send(.captured(Self.picture))
        #expect(state.screen == .opaque(.still(Self.picture)) && effects == [.commitCover(.still(Self.picture))])
        send(.coverCommitted)
        #expect(effects == [.recordSwap])
        send(.swapRecorded)
        #expect(effects == [.launch(.newBuild, attempt: 2), .startDeadline(.start, attempt: 2)])
        send(.launchStarted(2))
        #expect(effects == [.startDeadline(.draw, attempt: 2)])
        #expect(state.screen == .opaque(.still(Self.picture)))
        send(.drawn(2))
        #expect(state.screen == .guest && effects == [.startDeadline(.check, attempt: 2), .recordDrawn], "not kept yet")
        #expect(state.isChecking && !state.isSettled)
        send(.timedOut(2))
        #expect(state.screen == .guest && effects == [.finishSwap] && state.isSettled)
    }

    // MARK: The old guest is never stopped before the cover is committed

    @Test func nothingLaunchesBeforeTheCoverIsCommittedAndTheSwapRecorded() {
        let early: [C.Event] = [.swapRecorded, .previousReady, .launchStarted(1), .drawn(1), .drawn(2), .timedOut(1),
                                .ended(2, "x"), .openRequested, .proveRequested(nil), .swapRequested, .goRequested(nil), .undoRequested(nil),
                                .unprovenReady, .gaveUp(.stopped), .recoveryFailed("x")]
        let capturing = run([.swapRequested], from: showing).state
        let covering = run([.captured(Self.picture)], from: capturing).state
        for state in [capturing, covering] {
            for event in early { #expect(launches(state.applying(event).effects).isEmpty, "\(event) in \(state)") }
            #expect(launches(run(early, from: state).effects).isEmpty)
        }
        let recording = run([.coverCommitted], from: covering).state
        for event in early where ![.swapRecorded, .unprovenReady, .previousReady].contains(event) {
            #expect(launches(recording.applying(event).effects).isEmpty, "\(event)")
        }
    }

    @Test func aCoverThatNeverReachesTheScreenStopsTheSwapWithTheOldGuestShowing() {
        let failed = run([.swapRequested, .captured(Self.picture), .coverFailed], from: showing)
        #expect(failed.effects.last == .abandonSwap)
        #expect(launches(failed.effects).isEmpty)
        #expect(launches(run([.swapRecorded], from: failed.state).effects).isEmpty, "a late answer can't revive it")
        #expect(run([.swapAborted], from: failed.state).state.screen == .guest)
    }

    @Test func aFailedSaveOrJournalWriteUncoversTheOldGuest() {
        let aborted = run([.swapRequested, .captured(nil), .coverCommitted, .swapAborted], from: showing)
        #expect(aborted.state.screen == .guest)
        #expect(launches(aborted.effects).isEmpty)
    }

    // MARK: A cover whatever the picture

    @Test func aFailedCaptureStillGivesAnOpaqueCover() {
        let step = run([.swapRequested, .captured(nil)], from: showing)
        #expect(step.state.screen == .opaque(.placeholder))
        #expect(step.effects.last == .commitCover(.placeholder))
    }

    // MARK: A guest that hasn't drawn is never uncovered

    @Test(arguments: [C.Event.ended(2, "crashed"), .timedOut(2)])
    func aFailedNewGuestKeepsTheCoverAndAsksForThePreviousBuild(failure: C.Event) {
        let loss: C.Loss = failure == .timedOut(2) ? .hung : .crashed
        for (start, loss) in [(swapping, .notStarted), (run([.launchStarted(2)], from: swapping).state, loss)] {
            let failed = start.applying(failure)
            #expect(failed.state.screen == .opaque(.still(Self.picture)))
            #expect(failed.effects == [.cancelDeadline, .restorePrevious(loss)])

            let relaunch = failed.state.applying(.previousReady)
            #expect(relaunch.effects == [.launch(.installed, attempt: 3), .startDeadline(.start, attempt: 3)])
            #expect(relaunch.state.screen == .opaque(.still(Self.picture)))
            let back = run([.launchStarted(3), .drawn(3)], from: relaunch.state)
            #expect(back.state.screen == .guest)
            #expect(!back.effects.contains(.finishSwap), "the edit did not land")
        }
    }

    /// Every order of the events a swap can see: the guest shows only if it is the one that drew.
    @Test func noSequenceUncoversAGuestThatHasNotDrawn() {
        let alphabet: [C.Event] = [.captured(nil), .coverCommitted, .coverFailed, .swapRecorded, .launchStarted(2), .drawn(1), .drawn(3), .leftApp(2),
                                   .ended(1, nil), .ended(2, "x"), .timedOut(2), .previousReady, .unprovenReady, .undoRequested(nil), .ended(3, nil),
                                   .gaveUp(.stopped), .recoveryFailed("x"), .swapAborted]
        var frontier: Set<C> = [run([.swapRequested], from: showing).state, run([.goRequested(Data("chosen".utf8))], from: showing).state]
        var seen = frontier
        while !frontier.isEmpty {
            var next: Set<C> = []
            for state in frontier {
                for event in alphabet {
                    let after = state.applying(event).state
                    if after.screen == .guest, state.screen != .guest {
                        // The old guest, never replaced; launch 3 having drawn (2's `drawn` isn't in the alphabet); or 3 still
                        // there after a cover over it failed.
                        #expect(after.live == 1 || (after.live == 3 && [.drawn(3), .coverFailed].contains(event)), "\(event) in \(state)")
                    }
                    // A launch stops the running guest, so a cover must be up by then.
                    let launches = launches(state.applying(event).effects)
                    if !launches.isEmpty, case .opaque = after.screen {} else { #expect(launches.isEmpty, "\(event) in \(state)") }
                    if after.attempt <= 4, seen.insert(after).inserted { next.insert(after) }
                }
            }
            frontier = next
        }
        #expect(seen.count > 10)
    }

    // MARK: The app was left during the launch

    @Test(arguments: [C.Event.ended(2, "killed"), .timedOut(2)])
    func aNewGuestLostWhileTheAppWasLeftIsLaunchedAgainOnceBehindTheCover(failure: C.Event) {
        let again = run([.launchStarted(2), .leftApp(2), failure], from: swapping)
        #expect(again.effects.suffix(2) == [.launch(.newBuild, attempt: 3), .startDeadline(.start, attempt: 3)])
        #expect(again.state.screen == .opaque(.still(Self.picture)))
        #expect(run([.launchStarted(3), .drawn(3)], from: again.state).state.isChecking)

        let second = run([.launchStarted(3), .leftApp(3), .ended(3, "killed")], from: again.state)
        #expect(second.effects.suffix(2) == [.cancelDeadline, .restorePrevious(.away)], "nothing is known against it")
    }

    @Test func leavingTheAppExcusesOnlyTheLaunchItHappenedIn() {
        #expect(run([.launchStarted(2), .leftApp(1), .ended(2, "x")], from: swapping).effects.last == .restorePrevious(.crashed))
        let back = run([.ended(2, "x"), .previousReady, .leftApp(3), .ended(3, "x")], from: swapping)
        #expect(back.effects.last == .recoverGood(.away, hadDrawn: false))
    }

    /// Each swap has its own second try.
    @Test func aLaterSwapCanBeRelaunchedToo() {
        let first = run([.leftApp(2), .ended(2, "x"), .drawn(3), .timedOut(3)], from: swapping).state
        let second = run([.swapRequested, .captured(nil), .coverCommitted, .swapRecorded, .leftApp(4), .ended(4, "x")], from: first)
        #expect(second.effects.contains(.launch(.newBuild, attempt: 5)))
    }

    // MARK: Late events

    @Test func aLateDrawnOrExitFromTheOldLaunchIsIgnored() {
        for event in [C.Event.drawn(1), .ended(1, nil), .timedOut(1), .launchStarted(1)] {
            let step = swapping.applying(event)
            #expect(step.state == swapping && step.effects.isEmpty, "\(event)")
        }
        // The failed new guest reports in after the host gave up on it.
        let returning = run([.timedOut(2), .previousReady], from: swapping).state
        for event in [C.Event.drawn(2), .ended(2, nil), .timedOut(2), .launchStarted(2)] {
            #expect(returning.applying(event) == .init(state: returning, effects: []), "\(event)")
        }
        #expect(run([.timedOut(2), .drawn(2)], from: swapping).state.screen != .guest, "drew just too late: already being replaced")
    }

    // MARK: Never a permanent cover

    @Test func ifThePreviousBuildFailsTooItEndsOnTheHostScreenAndCanRelaunch() {
        for failure in [C.Event.ended(3, "crashed"), .timedOut(3)] {
            let failed = run([.timedOut(2), .previousReady, failure], from: swapping)
            #expect(failed.effects.last == .recoverGood(.notStarted, hadDrawn: false))
            let end = run([.gaveUp(.didNotStart)], from: failed.state)
            #expect(end.state.screen == .host(.didNotStart))
            let again = run([.openRequested, .coverCommitted], from: end.state)
            #expect(again.effects.contains(.launch(.installed, attempt: 4)))
        }
    }

    @Test func aPreviousBuildThatCantBeRestoredEndsOnTheHostScreen() {
        let end = run([.timedOut(2), .recoveryFailed("disk full")], from: swapping)
        #expect(end.state.screen == .host(.recoveryFailed("disk full")))
    }

    /// The old guest dies during the swap: abandoning it must not show an empty screen.
    @Test func abandoningASwapWhoseOldGuestDiedEndsOnTheHostScreen() {
        let end = run([.swapRequested, .ended(1, nil), .captured(nil), .coverCommitted, .swapAborted], from: showing)
        #expect(end.state.screen == .host(.stopped))
    }

    @Test func aSwapFromTheHostScreenNeedsNoPicture() {
        let stopped = run([.ended(1, nil), .coverCommitted, .gaveUp(.stopped)], from: showing).state
        let step = stopped.applying(.swapRequested)
        #expect(step.effects == [.commitCover(.placeholder)])
        #expect(run([.coverCommitted, .swapRecorded, .launchStarted(2), .drawn(2)], from: step.state).state.screen == .guest)
    }

    // MARK: Opening

    @Test func openingCoversFirstAndAFailureAsksWhatElseCanBeOpened() {
        let opening = C().applying(.openRequested)
        #expect(opening.effects == [.commitCover(.placeholder)])
        let end = run([.coverCommitted, .launchStarted(1), .ended(1, "expired")], from: opening.state)
        #expect(end.effects.last == .recoverGood(.crashed, hadDrawn: false) && end.state.screen == .opaque(.placeholder))
        #expect(run([.gaveUp(.didNotStart)], from: end.state).state.screen == .host(.didNotStart))
    }

    // MARK: The 10 s check

    /// The new version (launch 2) has drawn and is being checked.
    var checking: C { run([.launchStarted(2), .drawn(2)], from: swapping).state }

    @Test func aNewVersionThatDiesInsideTheCheckIsCoveredBeforeAnythingLaunches() {
        let dead = checking.applying(.ended(2, "crashed"))
        #expect(dead.state.screen == .opaque(.still(Self.picture)), "the old version's picture")
        #expect(dead.effects == [.cancelDeadline, .commitCover(.still(Self.picture))])
        #expect(launches(run([.previousReady, .swapRecorded, .drawn(2), .timedOut(2)], from: dead.state).effects).isEmpty)

        let covered = dead.state.applying(.coverCommitted)
        #expect(covered.effects == [.restorePrevious(.crashed)])
        #expect(run([.previousReady], from: covered.state).effects.first == .launch(.installed, attempt: 3))
    }

    /// iOS may have ended it, so it gets another launch and a check from the start. Every one needs the person to leave.
    @Test func oneThatDiesWhileTheAppWasLeftIsCheckedAgainFromTheStart() {
        var state = checking
        for attempt in 3...6 {
            let lost = run([.leftApp(attempt - 1), .ended(attempt - 1, nil), .coverCommitted], from: state)
            #expect(lost.effects == [.cancelDeadline, .commitCover(.still(Self.picture)), .launch(.unproven, attempt: attempt),
                                     .startDeadline(.start, attempt: attempt)])
            state = run([.launchStarted(attempt), .drawn(attempt)], from: lost.state).state
            #expect(state.isChecking)
        }
        #expect(run([.ended(6, "crashed"), .coverCommitted], from: state).effects.last == .restorePrevious(.crashed), "left before this one drew")
    }

    @Test func leavingBeforeItDrewDoesNotExcuseACrashDuringTheCheck() {
        let drawn = run([.launchStarted(2), .leftApp(2), .drawn(2), .ended(2, "crashed"), .coverCommitted], from: swapping)
        #expect(drawn.effects.last == .restorePrevious(.crashed))
    }

    /// Going back during the check, with the version that is being checked still running.
    @Test func undoingItCoversTheRunningVersionFirst() {
        let undo = checking.applying(.undoRequested(nil))
        #expect(undo.effects == [.cancelDeadline, .commitCover(.still(Self.picture))])
        #expect(undo.state.applying(.coverCommitted).effects == [.restorePrevious(.undone)])
        #expect(checking.applying(.undoRequested(Data("older".utf8))).state.screen == .opaque(.still(Data("older".utf8))))

        let failed = undo.state.applying(.coverFailed)
        #expect(failed.state.isChecking && failed.effects == [.startDeadline(.check, attempt: 2)], "it runs on, and is checked from the start")
        #expect(showing.applying(.undoRequested(nil)) == .init(state: showing, effects: []), "there is nothing to undo after the check")
    }

    @Test func theCheckIsOverOnce() {
        let kept = checking.applying(.timedOut(2)).state
        #expect(kept.applying(.timedOut(2)).effects.isEmpty)
        #expect(checking.applying(.timedOut(1)) == .init(state: checking, effects: []), "another launch's deadline")
    }

    // MARK: Going back

    @Test func goingBackCoversWithTheChosenVersionsPictureAndFailsToTheOneThatWasRunning() {
        let chosen = Data("version 1".utf8)
        let going = run([.goRequested(chosen), .captured(Self.picture), .coverCommitted], from: showing)
        #expect(going.effects == [.capture, .commitCover(.still(chosen)), .recordSwap] && going.state.screen == .opaque(.still(chosen)))
        let launched = run([.unprovenReady, .launchStarted(2), .drawn(2)], from: going.state)
        #expect(launches(launched.effects) == [.launch(.unproven, attempt: 2)] && launched.state.isChecking)
        #expect(launched.state.applying(.ended(2, "x")).effects.last == .commitCover(.still(Self.picture)))
    }

    /// The same cover stays up between the version's two tries.
    @Test func aVersionCanBeTriedAgainWithoutUncovering() {
        let failed = run([.goRequested(nil), .captured(Self.picture), .coverCommitted, .unprovenReady, .launchStarted(2), .ended(2, "x")], from: showing)
        #expect(failed.effects.last == .restorePrevious(.crashed))
        let again = failed.state.applying(.unprovenReady)
        #expect(again.effects.first == .launch(.unproven, attempt: 3) && again.state.screen == .opaque(.still(Self.picture)))
    }

    // MARK: A good version that ends

    @Test func aGoodVersionThatEndsIsCoveredBeforeAnythingElse() {
        for (events, loss) in [([C.Event.ended(1, "crashed")], C.Loss.crashed), ([.leftApp(1), .ended(1, nil)], .away)] {
            let ended = run(events, from: showing)
            #expect(ended.effects == [.commitCover(.placeholder)] && ended.state.live == nil)
            #expect(ended.state.applying(.coverCommitted).effects == [.recoverGood(loss, hadDrawn: true)])
            #expect(ended.state.applying(.coverFailed).state.screen == .host(.stopped), "never a cover for good")
        }
    }

    // MARK: A new version that has to draw again

    @Test func aVersionThatHasToDrawAgainFinishesOnlyOnceItHas() {
        let proving = run([.proveRequested(nil), .coverCommitted, .launchStarted(1)])
        #expect(launches(proving.effects) == [.launch(.unproven, attempt: 1)] && proving.state.screen == .opaque(.placeholder))
        let drawn = proving.state.applying(.drawn(1))
        #expect(drawn.state.screen == .guest && drawn.effects == [.startDeadline(.check, attempt: 1), .recordDrawn])
        #expect(drawn.state.applying(.timedOut(1)).effects == [.finishSwap])
    }

    @Test func ifItDiesInTheCheckTheCoverIsTheOneBeforesPicture() {
        let drawn = run([.proveRequested(Self.picture), .coverCommitted, .launchStarted(1), .drawn(1), .ended(1, "x")])
        #expect(drawn.state.screen == .opaque(.still(Self.picture)))
    }

    /// It fails like a new build, not like the installed version, which would be left on the host screen.
    @Test(arguments: [C.Event.ended(1, "crashed"), .timedOut(1)])
    func aVersionThatDoesntDrawAgainIsReplacedByThePreviousOne(failure: C.Event) {
        let failed = run([.proveRequested(nil), .coverCommitted, .launchStarted(1), failure])
        #expect(failed.effects.last == .restorePrevious(failure == .timedOut(1) ? .hung : .crashed) && failed.state.screen == .opaque(.placeholder))
        #expect(run([.previousReady], from: failed.state).effects.first == .launch(.installed, attempt: 2))
    }

    @Test func aSwapOrOpenDuringAnotherIsRefused() {
        for event in [C.Event.swapRequested, .openRequested, .goRequested(nil)] {
            for state in [swapping, checking] { #expect(state.applying(event) == .init(state: state, effects: [])) }
        }
        #expect(showing.applying(.openRequested).effects.isEmpty, "it is already open")
    }
}
