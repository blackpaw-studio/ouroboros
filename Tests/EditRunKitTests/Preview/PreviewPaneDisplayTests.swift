// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
@testable import EditRunKit

/// What the pane shows for each state of its session: the header's line, and the guest or what stands in for it.
@Suite struct PreviewPaneDisplayTests {
    typealias S = PreviewSession

    let target = S.Target(file: "A.swift", index: 0)
    let error = Diagnostic(file: "A.swift", line: 3, column: 5, severity: .error, message: "cannot find 'x' in scope")

    func display(_ events: [S.Event]) -> PreviewPaneDisplay? {
        events.reduce(S.State()) { S.reduce($0, $1).0 }.display
    }

    var opened: [S.Event] { [.opened(target, afterCrash: false)] }
    var launched: [S.Event] { opened + [.buildFinished(ticket: 1, .succeeded)] }
    var live: [S.Event] { launched + [.drawn(ticket: 1)] }
    var refreshing: [S.Event] { live + [.edited(target), .debounceElapsed(revision: 1)] }
    var failed: S.BuildResult { .failed(summary: error.message, errors: [error]) }

    @Test func aClosedPaneShowsNothing() {
        #expect(display([]) == nil)
    }

    @Test func theFirstBuildAndLaunchStandInForTheGuest() {
        #expect(display(opened) == .init(status: .building, showsGuest: false, isBusy: true))
        #expect(display(launched) == .init(status: .starting, showsGuest: true, isBusy: true))
        #expect(display(live) == .init(status: .live, showsGuest: true, isBusy: false))
    }

    @Test func aRefreshKeepsTheOldPreviewUp() {
        #expect(display(refreshing) == .init(status: .building, showsGuest: true, isBusy: true))
    }

    @Test func aFailedRefreshKeepsTheOldPreviewUpWithItsErrors() {
        let shown = display(refreshing + [.buildFinished(ticket: 2, failed)])
        #expect(shown == .init(status: .buildFailed(summary: error.message, errors: [error]), showsGuest: true, isBusy: false))
        #expect(shown?.errors == [error])
    }

    @Test("errors stay listed while the next build runs, with a preview up or without",
          arguments: [true, false])
    func errorsOutlastARebuild(hasGuest: Bool) {
        let events = hasGuest
            ? refreshing + [.buildFinished(ticket: 2, failed), .edited(target), .debounceElapsed(revision: 2)]
            : opened + [.buildFinished(ticket: 1, failed), .edited(target), .debounceElapsed(revision: 1)]
        #expect(display(events) == .init(status: .buildFailed(summary: error.message, errors: [error]), showsGuest: hasGuest, isBusy: true))
    }

    @Test func aFileWithoutPreviewsSaysSo() {
        #expect(display([.opened(nil, afterCrash: false)]) == .init(status: .noPreviews, showsGuest: false, isBusy: false))
        #expect(display(live + [.picked(nil)])?.status == .noPreviews)
    }

    @Test func pausingSaysWhetherThePreviewIsOutOfDate() {
        #expect(display(live + [.pauseTapped]) == .init(status: .paused(isOutOfDate: false), showsGuest: true, isBusy: false))
        #expect(display(live + [.pauseTapped, .edited(target)])?.status == .paused(isOutOfDate: true))
    }

    /// A `#Preview` typed into an empty file while paused: nothing builds, so nothing may look as if it does.
    @Test func pausedWithNoPreviewRunningIsNotBuilding() {
        let shown = display([.opened(nil, afterCrash: false), .pauseTapped, .edited(target)])
        #expect(shown == .init(status: .paused(isOutOfDate: true), showsGuest: false, isBusy: false))
    }

    @Test func aDiscardedBuildIsNotBusy() {
        #expect(display(refreshing + [.pauseTapped])?.isBusy == false)
        #expect(display(refreshing + [.agentStarted])?.isBusy == false)
    }

    @Test func theAgentsWorkPausesThePreviewWhateverElseIsWrong() {
        #expect(display(live + [.agentStarted]) == .init(status: .agentWorking, showsGuest: true, isBusy: false))
        #expect(display(refreshing + [.buildFinished(ticket: 2, failed), .agentStarted])?.status == .agentWorking)
        #expect(display(live + [.agentStarted, .guestEnded(ticket: 1, .replaced)]) == .init(status: .agentWorking, showsGuest: false, isBusy: false))
    }

    @Test func aPreviewThatEndedSaysWhyUntilItsRetryBuilds() {
        let crash = GuestSession.ExitReason.crashed(lastError: "boom")
        let ended = live + [.guestEnded(ticket: 1, crash)]
        #expect(display(ended) == .init(status: .stopped(crash), showsGuest: false, isBusy: false))
        #expect(display(ended + [.retryTapped]) == .init(status: .building, showsGuest: false, isBusy: true))
    }

    @Test func afterAHostCrashNothingRunsUntilResume() {
        let opened: [S.Event] = [.opened(target, afterCrash: true)]
        #expect(display(opened) == .init(status: .pausedAfterCrash, showsGuest: false, isBusy: false))
        #expect(display(opened + [.resumeTapped])?.status == .building)
    }

    @Test func onlyErrorsAreListed() {
        let warning = Diagnostic(file: "A.swift", line: 1, column: 1, severity: .warning, message: "never used")
        let shown = display(opened + [.buildFinished(ticket: 1, .failed(summary: error.message, errors: [warning, error]))])
        #expect(shown?.errors == [error])
    }
}
