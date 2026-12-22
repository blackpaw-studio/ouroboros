// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

@Suite struct PreviewSessionTests {
    typealias S = PreviewSession

    let first = S.Target(file: "A.swift", index: 0)
    let second = S.Target(file: "A.swift", index: 1)

    /// Drives the reducer through `events`, returning the final state and every effect in order.
    func run(from state: S.State = .init(), _ events: [S.Event]) -> (state: S.State, effects: [S.Effect]) {
        events.reduce((state, [])) { acc, event in
            let (next, effects) = S.reduce(acc.0, event)
            return (next, acc.1 + effects)
        }
    }

    /// Open, with ticket 1 built from revision 0 and on screen.
    var live: S.State {
        run([.opened(first, afterCrash: false), .buildFinished(ticket: 1, .succeeded), .drawn(ticket: 1)]).state
    }

    var paused: S.State { run(from: live, [.pauseTapped]).state }

    // MARK: Opening

    @Test func openingStopsTheAppBuildsAndLaunchesThePreview() {
        let opened = run([.opened(first, afterCrash: false)])
        #expect(opened.effects == [.stopGuest, .build(ticket: 1, first)])
        let built = run(from: opened.state, [.buildFinished(ticket: 1, .succeeded)])
        #expect(built.effects == [.launch(ticket: 1)])
        #expect(built.state.pane?.guest?.hasDrawn == false)
        #expect(run(from: built.state, [.drawn(ticket: 1)]).state.pane?.guest?.hasDrawn == true)
    }

    @Test func openedAfterACrashNothingBuildsUntilResume() {
        let opened = run([.opened(first, afterCrash: true), .edited(first), .picked(second), .agentStarted, .agentEnded])
        #expect(opened.state.pane?.pause == .afterCrash)
        #expect(opened.effects == [.stopGuest])
        #expect(run(from: opened.state, [.resumeTapped]).effects == [.build(ticket: 1, second)])
    }

    // MARK: Edits

    @Test func aBurstOfEditsGivesOneBuild() {
        let (_, effects) = run(from: live, [.edited(first), .edited(first), .debounceElapsed(revision: 1),
                                            .debounceElapsed(revision: 2), .debounceElapsed(revision: 2)])
        #expect(effects == [.startDebounce(revision: 1), .startDebounce(revision: 2), .build(ticket: 2, first)])
    }

    @Test func anEditDuringABuildDiscardsItAndTheNewestEditBuildsNext() {
        let building = run(from: live, [.edited(first), .debounceElapsed(revision: 1)]).state
        let (state, effects) = run(from: building, [.edited(first), .debounceElapsed(revision: 2)])
        #expect(effects == [.startDebounce(revision: 2)], "the compiler is still busy")
        #expect(run(from: state, [.buildFinished(ticket: 2, .succeeded)]).effects == [.build(ticket: 3, first)])
    }

    @Test func aDiscardedBuildThatEndsDuringTheDebounceLeavesTheNextBuildToIt() {
        let building = run(from: live, [.edited(first), .debounceElapsed(revision: 1), .edited(first)]).state
        let finished = run(from: building, [.buildFinished(ticket: 2, .succeeded)])
        #expect(finished.effects.isEmpty)
        #expect(run(from: finished.state, [.debounceElapsed(revision: 2)]).effects == [.build(ticket: 3, first)])
    }

    @Test func anEditThatMovesThePreviewBuildsItWhereItIsNow() {
        let (_, effects) = run(from: live, [.edited(second), .debounceElapsed(revision: 1)])
        #expect(effects.last == .build(ticket: 2, second))
    }

    // MARK: Problems

    @Test func aFailedRefreshIsNoticedWhileTheLastGoodPreviewStillRunsUntilTheNextGoodBuild() {
        let failed = run(from: live, [.edited(first), .debounceElapsed(revision: 1),
                                      .buildFinished(ticket: 2, .failed(summary: "cannot find 'x' in scope"))]).state
        #expect(failed.pane?.failureNotice == "Build failed — cannot find 'x' in scope")
        #expect(live.pane?.failureNotice == nil)
        let fixed = run(from: failed, [.edited(first), .debounceElapsed(revision: 2), .buildFinished(ticket: 3, .succeeded)]).state
        #expect(fixed.pane?.failureNotice == nil)
    }

    @Test func withNoPreviewRunningTheFailureIsTheBodyNotTheNotice() {
        let failed = run([.opened(first, afterCrash: false), .buildFinished(ticket: 1, .failed(summary: "1 error"))]).state
        #expect(failed.pane?.problem == .buildFailed(summary: "1 error"))
        #expect(failed.pane?.failureNotice == nil)
    }

    @Test func aFailedBuildKeepsTheLastGoodPreviewAndTheNextEditBuilds() {
        let (state, effects) = run(from: live, [.edited(first), .debounceElapsed(revision: 1),
                                                .buildFinished(ticket: 2, .failed(summary: "1 error"))])
        #expect(effects.last == .build(ticket: 2, first), "a failure neither launches nor retries by itself")
        #expect(state.pane?.problem == .buildFailed(summary: "1 error"))
        #expect(state.pane?.guest?.ticket == 1)
        let fixed = run(from: state, [.edited(first), .debounceElapsed(revision: 2), .buildFinished(ticket: 3, .succeeded)])
        #expect(fixed.effects.last == .launch(ticket: 3))
        #expect(fixed.state.pane?.problem == nil)
    }

    @Test func aCrashedPreviewRebuildsOnRetryEvenWhilePaused() {
        let crash = GuestSession.ExitReason.crashed(lastError: "boom")
        let crashed = run(from: paused, [.guestEnded(ticket: 1, crash)])
        #expect(crashed.state.pane?.problem == .ended(crash))
        #expect(crashed.state.pane?.guest == nil)
        #expect(crashed.effects.isEmpty)
        #expect(run(from: crashed.state, [.retryTapped]).effects == [.build(ticket: 2, first)])
    }

    @Test func aReplacedPreviewsEndIsNotTheNewOnesCrash() {
        let (state, _) = run(from: live, [.edited(first), .debounceElapsed(revision: 1),
                                          .buildFinished(ticket: 2, .succeeded), .guestEnded(ticket: 1, .replaced)])
        #expect(state.pane?.guest?.ticket == 2)
        #expect(state.pane?.problem == nil)
    }

    // MARK: Pause

    @Test func pausedEditsBuildNothingAndOnlyTheyMakeItOutOfDate() {
        #expect(paused.pane?.pause == .user)
        #expect(!paused.isOutOfDate)
        let edited = run(from: paused, [.edited(first)])
        #expect(edited.state.isOutOfDate)
        #expect(edited.effects.isEmpty)
    }

    @Test func resumeBuildsOnlyIfSomethingChanged() {
        #expect(run(from: paused, [.resumeTapped]).effects.isEmpty)
        #expect(run(from: paused, [.edited(first), .resumeTapped]).effects == [.build(ticket: 2, first)])
    }

    @Test func pausingDropsTheRefreshUnderWayAndResumingBringsItBack() {
        let typing = run(from: live, [.edited(first), .pauseTapped])
        #expect(typing.effects == [.startDebounce(revision: 1), .cancelDebounce])
        let building = run(from: live, [.edited(first), .debounceElapsed(revision: 1), .pauseTapped]).state
        let finished = run(from: building, [.buildFinished(ticket: 2, .succeeded)])
        #expect(finished.effects.isEmpty)
        #expect(run(from: finished.state, [.resumeTapped]).effects == [.build(ticket: 3, first)])
    }

    @Test(arguments: [S.Target(file: "A.swift", index: 1), S.Target(file: "B.swift", index: 0)])
    func aPickOrFileSwitchStillBuildsWhilePaused(target: S.Target) {
        let picked = run(from: paused, [.picked(target)])
        #expect(picked.effects == [.build(ticket: 2, target)])
        // An edit meanwhile doesn't take the pick away: it launches, out of date.
        let built = run(from: picked.state, [.edited(target), .buildFinished(ticket: 2, .succeeded)])
        #expect(built.effects == [.launch(ticket: 2)])
        #expect(built.state.isOutOfDate)
        #expect(built.state.pane?.pause == .user)
    }

    @Test func aPickOutlastsAPauseThatFollowsIt() {
        let picked = run(from: live, [.picked(second), .edited(second), .pauseTapped]).state
        #expect(run(from: picked, [.buildFinished(ticket: 2, .succeeded)]).effects == [.build(ticket: 3, second)])
    }

    @Test func resumingDuringAnOutdatedPickBuildsTheNewestSourceInstead() {
        let picked = run(from: paused, [.picked(second), .edited(second), .resumeTapped]).state
        #expect(run(from: picked, [.buildFinished(ticket: 2, .succeeded)]).effects == [.build(ticket: 3, second)])
    }

    @Test func closingResetsThePause() {
        let reopened = run(from: paused, [.closed, .opened(first, afterCrash: false)])
        #expect(reopened.state.pane?.pause == nil)
        #expect(reopened.effects == [.stopGuest, .stopGuest, .build(ticket: 2, first)])
    }

    // MARK: No previews in the file

    @Test func aFileWithoutPreviewsStopsTheOldOneAndBuildsOnceOneIsTyped() {
        let empty = run(from: live, [.picked(nil)])
        #expect(empty.effects == [.stopGuest])
        #expect(empty.state.pane?.guest == nil)
        let typed = run(from: empty.state, [.edited(first), .debounceElapsed(revision: 1)])
        #expect(typed.effects == [.startDebounce(revision: 1), .build(ticket: 2, first)])
    }

    // MARK: The agent

    @Test func theAgentDiscardsABuildAndNothingLaunchesUntilItsTurnEndsWithOneBuild() {
        let building = run(from: live, [.edited(first), .debounceElapsed(revision: 1)]).state
        let working = run(from: building, [.agentStarted, .buildFinished(ticket: 2, .succeeded), .edited(first), .edited(first)])
        #expect(working.effects.isEmpty)
        let ended = run(from: working.state, [.agentEnded, .buildFinished(ticket: 3, .succeeded)])
        #expect(ended.effects == [.build(ticket: 3, first), .launch(ticket: 3)])
    }

    @Test func theAgentsTurnEndsWithABuildEvenIfItChangedNothing() {
        #expect(run(from: live, [.agentStarted, .agentEnded]).effects == [.build(ticket: 2, first)])
    }

    @Test func theAgentCancelsAPendingRefresh() {
        let (_, effects) = run(from: live, [.edited(first), .agentStarted, .debounceElapsed(revision: 1)])
        #expect(effects == [.startDebounce(revision: 1), .cancelDebounce])
    }

    @Test func aUserPauseWinsOverTheEndOfTurnRefresh() {
        let before = run(from: paused, [.agentStarted, .edited(first), .agentEnded])
        #expect(before.effects.isEmpty)
        #expect(before.state.isOutOfDate)
        let during = run(from: live, [.agentStarted, .pauseTapped, .agentEnded])
        #expect(during.effects.isEmpty)
        #expect(during.state.pane?.pause == .user)
    }

    @Test func openedWhileTheAgentWorksItBuildsWhenTheTurnEnds() {
        let opened = run([.agentStarted, .opened(first, afterCrash: false)])
        #expect(opened.effects == [.stopGuest])
        #expect(run(from: opened.state, [.agentEnded]).effects == [.build(ticket: 1, first)])
    }

    // MARK: Closing

    @Test(arguments: [S.Event.closed, .appTookOver])
    func onceClosedALateBuildLaunchesNothing(closing: S.Event) {
        let building = run(from: live, [.edited(first), .debounceElapsed(revision: 1)]).state
        let closed = run(from: building, [closing, .buildFinished(ticket: 2, .succeeded)])
        #expect(closed.effects == [.stopGuest])
        #expect(closed.state.pane == nil)
    }

    @Test func closingWhileTypingCancelsTheRefresh() {
        let (_, effects) = run(from: live, [.edited(first), .closed, .debounceElapsed(revision: 1)])
        #expect(effects == [.startDebounce(revision: 1), .cancelDebounce, .stopGuest])
    }

    @Test func reopenedDuringAnOldBuildItWaitsForThatBuildAndLaunchesOnlyItsOwn() {
        let reopened = run([.opened(first, afterCrash: false), .closed, .opened(second, afterCrash: false)])
        #expect(reopened.effects == [.stopGuest, .build(ticket: 1, first), .stopGuest])
        #expect(run(from: reopened.state, [.buildFinished(ticket: 1, .succeeded)]).effects == [.build(ticket: 2, second)])
    }

    // MARK: Every order of events

    /// Walks every sequence of four events: builds never overlap, and nothing builds or launches while the pane is
    /// closed or the agent works.
    @Test func noOrderOfEventsOverlapsBuildsOrLaunchesUnasked() {
        let moves: [@Sendable (S.State) -> S.Event] = [
            { _ in .opened(.init(file: "A.swift", index: 0), afterCrash: false) }, { _ in .closed },
            { _ in .edited(.init(file: "A.swift", index: 0)) }, { .debounceElapsed(revision: $0.revision) },
            { _ in .picked(.init(file: "A.swift", index: 1)) }, { _ in .picked(nil) },
            { _ in .pauseTapped }, { _ in .resumeTapped }, { _ in .retryTapped },
            { _ in .agentStarted }, { _ in .agentEnded },
            { .buildFinished(ticket: $0.build?.ticket ?? 0, .succeeded) },
        ]
        var launches = 0
        func walk(_ state: S.State, depth: Int) {
            guard depth > 0 else { return }
            for move in moves {
                let event = move(state)
                let (next, effects) = S.reduce(state, event)
                for effect in effects {
                    switch effect {
                    case .build:
                        let wasFree = if case .buildFinished = event { true } else { state.build == nil }
                        #expect(wasFree && next.pane != nil && !next.isAgentWorking, "\(event) from \(state)")
                    case .launch:
                        launches += 1
                        #expect(next.pane != nil && !next.isAgentWorking, "\(event) from \(state)")
                    case .startDebounce, .cancelDebounce, .stopGuest: break
                    }
                }
                walk(next, depth: depth - 1)
            }
        }
        walk(run([.opened(first, afterCrash: false)]).state, depth: 4)
        #expect(launches > 0)
    }
}
