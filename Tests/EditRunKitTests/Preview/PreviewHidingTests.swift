// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

/// An iPhone's pane is a sheet, and makes way for any other sheet: what stays, and what waits until it returns.
@Suite struct PreviewHidingTests {
    typealias S = PreviewSession

    let first = S.Target(file: "A.swift", index: 0)
    let second = S.Target(file: "A.swift", index: 1)

    func run(from state: S.State = .init(), _ events: [S.Event]) -> (state: S.State, effects: [S.Effect]) {
        events.reduce((state, [])) { acc, event in
            let (next, effects) = S.reduce(acc.0, event)
            return (next, acc.1 + effects)
        }
    }

    var live: S.State {
        run([.opened(first, afterCrash: false), .buildFinished(ticket: 1, .succeeded), .drawn(ticket: 1)]).state
    }

    @Test func hidingAndReturningKeepsThePreviewItsPickAndItsPause() {
        let before = run(from: live, [.picked(second), .buildFinished(ticket: 2, .succeeded), .drawn(ticket: 2), .pauseTapped]).state
        let (after, effects) = run(from: before, [.hidden, .returned])
        #expect(effects.isEmpty)
        #expect(after == before)
    }

    /// A guest starts only once its view is on screen: one launched behind another sheet would time out.
    @Test func nothingBuildsOrLaunchesBehindAnotherSheet() {
        let building = run(from: live, [.edited(first), .debounceElapsed(revision: 1)]).state
        let hidden = run(from: building, [.hidden, .buildFinished(ticket: 2, .succeeded), .edited(first), .debounceElapsed(revision: 2)])
        #expect(hidden.effects.isEmpty)
        #expect(hidden.state.pane?.guest?.ticket == 1)
        #expect(run(from: hidden.state, [.returned]).effects == [.build(ticket: 3, first)])
    }

    @Test func anEditStillWaitingForItsDelayBuildsOnReturn() {
        let hidden = run(from: live, [.edited(first), .hidden])
        #expect(hidden.effects == [.startDebounce(revision: 1), .cancelDebounce])
        #expect(run(from: hidden.state, [.returned]).effects == [.build(ticket: 2, first)])
    }

    @Test func theAgentsTurnBehindItsOwnSheetRefreshesOnceOnReturn() {
        let hidden = run(from: live, [.hidden, .agentStarted, .edited(first), .guestEnded(ticket: 1, .replaced), .agentEnded])
        #expect(hidden.effects.isEmpty)
        #expect(run(from: hidden.state, [.returned]).effects == [.build(ticket: 2, first)])
    }

    @Test func returningInTheMiddleOfATurnWaitsForItsEnd() {
        let returned = run(from: live, [.hidden, .agentStarted, .returned])
        #expect(returned.effects.isEmpty)
        #expect(run(from: returned.state, [.agentEnded]).effects == [.build(ticket: 2, first)])
    }

    /// Nobody saw it go, so the pane doesn't greet them with "stopped".
    @Test func aPreviewThatDiedWhileHiddenStartsAgainOnReturn() {
        let hidden = run(from: live, [.hidden, .guestEnded(ticket: 1, .crashed(lastError: nil))])
        #expect(hidden.effects.isEmpty)
        #expect(run(from: hidden.state, [.returned]).effects == [.build(ticket: 2, first)])
    }

    @Test func aPausedPreviewTheAgentReplacedStaysPaused() {
        let events: [S.Event] = [.pauseTapped, .hidden, .agentStarted, .guestEnded(ticket: 1, .replaced), .agentEnded, .returned]
        #expect(run(from: live, events).effects.isEmpty)
    }

    @Test func closingWhileHiddenStopsItAndTheNextOpeningIsVisible() {
        let closed = run(from: live, [.hidden, .closed])
        #expect(closed.effects == [.stopGuest])
        #expect(run(from: closed.state, [.opened(first, afterCrash: false)]).effects == [.stopGuest, .build(ticket: 2, first)])
    }
}
