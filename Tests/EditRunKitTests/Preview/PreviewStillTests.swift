// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

/// What the pane keeps on screen while a refreshed preview's guest starts: the old picture, or a plain placeholder,
/// until the new guest has drawn. Never the new guest's black.
@Suite struct PreviewStillTests {
    private let picture = Data([1, 2, 3])

    /// Runs events in order and returns the end state and every effect.
    private func run(_ events: [PreviewStill.Event], from start: PreviewStill.State = .init()) -> (PreviewStill.State, [PreviewStill.Effect]) {
        events.reduce((start, [])) { acc, event in
            let (next, effects) = PreviewStill.reduce(acc.0, event)
            return (next, acc.1 + effects)
        }
    }

    private func ticket(of effects: [PreviewStill.Effect]) -> Int? {
        effects.compactMap { if case .capture(let ticket) = $0 { ticket } else { nil } }.last
    }

    @Test func aRefreshStartingOnADrawnPreviewAsksForAPicture() {
        let (state, effects) = run([.guestDrawn, .buildStarted])
        #expect(state.isCapturing)
        #expect(ticket(of: effects) != nil)
        #expect(!state.isCovering)
    }

    @Test func aGuestThatHasNotDrawnIsNeverPhotographed() {
        // Its answer would be the black it hasn't drawn over yet.
        let (state, effects) = run([.launching, .buildStarted])
        #expect(ticket(of: effects) == nil)
        #expect(!state.isCapturing)
    }

    @Test func aBuildDuringACaptureDoesNotAskAgain() {
        let (_, effects) = run([.guestDrawn, .buildStarted, .buildStarted])
        #expect(effects.filter { if case .capture = $0 { true } else { false } }.count == 1)
    }

    @Test func theLaunchCoversWithThePictureAndLiftsWhenTheGuestHasDrawn() {
        let (asked, effects) = run([.guestDrawn, .buildStarted])
        let (covered, _) = run([.captured(picture, ticket: ticket(of: effects)!), .launching], from: asked)
        #expect(covered.isCovering)
        #expect(covered.picture == picture)
        let (drawn, lifted) = run([.guestDrawn], from: covered)
        #expect(!drawn.isCovering)
        #expect(drawn.picture == nil)
        #expect(lifted.contains(.cancelTimeout))
    }

    @Test func aLaunchWithNoPictureStillCoversWithAPlaceholder() {
        let (state, _) = run([.launching])
        #expect(state.isCovering)
        #expect(state.picture == nil)
    }

    @Test func aFailedCaptureDoesNotKeepAnOlderPicture() {
        let (asked, effects) = run([.guestDrawn, .buildStarted])
        let (state, _) = run([.captured(nil, ticket: ticket(of: effects)!), .launching], from: asked)
        #expect(state.picture == nil)
        #expect(state.isCovering)
    }

    @Test func aPictureThatArrivesAfterTheLaunchBeganIsDropped() {
        // The answer may come from the new guest by then.
        let (asked, effects) = run([.guestDrawn, .buildStarted])
        let (state, _) = run([.launching, .captured(picture, ticket: ticket(of: effects)!)], from: asked)
        #expect(state.picture == nil)
        #expect(!state.isCapturing)
    }

    @Test func theCoverLiftsAfterItsTimeoutAndOnlyForItsOwnLaunch() {
        let (covered, effects) = run([.launching])
        let timeout = effects.compactMap { if case .startTimeout(let ticket) = $0 { ticket } else { nil } }.last!
        #expect(run([.timedOut(ticket: timeout + 1)], from: covered).0.isCovering)
        #expect(!run([.timedOut(ticket: timeout)], from: covered).0.isCovering)
    }

    @Test func aNewLaunchReplacesTheCoverAndItsTimeout() {
        let (_, effects) = run([.launching, .launching])
        let tickets = effects.compactMap { if case .startTimeout(let ticket) = $0 { ticket } else { nil } }
        #expect(tickets.count == 2)
        #expect(tickets[0] != tickets[1])
    }

    @Test func noPreviewGuestLiftsTheCoverAndDropsThePicture() {
        let (covered, _) = run([.guestDrawn, .buildStarted, .launching])
        let (state, effects) = run([.guestEnded], from: covered)
        #expect(!state.isCovering && !state.isCapturing && !state.isGuestDrawn && state.picture == nil)
        #expect(effects.contains(.cancelTimeout))
    }

    @Test func aLaunchThatEndsInTheSameTurnLiftsTheCover() {
        // A launch that fails at once has no guest to draw or end later: the launcher sends both back to back.
        let (state, effects) = run([.guestDrawn, .buildStarted, .launching, .guestEnded])
        #expect(!state.isCovering)
        #expect(effects.last == .cancelTimeout)
    }

    @Test func aBuildStartedBeforeTheGuestDrewIsPhotographedWhenItDraws() {
        // With auto-refresh an edit often lands while the first launch is still starting.
        let (state, effects) = run([.launching, .buildStarted, .guestDrawn])
        #expect(ticket(of: effects) != nil)
        #expect(state.isCapturing)
        #expect(!state.isCovering)
    }

    @Test func aBuildThatEndedBeforeTheGuestDrewIsNotPhotographed() {
        // Failed or discarded: no launch follows, so nothing will cover and the picture would go stale.
        let (_, effects) = run([.launching, .buildStarted, .buildEnded, .guestDrawn])
        #expect(ticket(of: effects) == nil)
    }

    @Test func aBuildWhoseLaunchBeganIsNotPhotographedWhenTheGuestDraws() {
        let (_, effects) = run([.buildStarted, .launching, .guestDrawn])
        #expect(ticket(of: effects) == nil)
    }

    @Test func aNewBuildDropsThePictureOfAnEarlierOne() {
        // A failed build left its picture; the next refresh must not cover with it if its own capture fails.
        let (first, effects) = run([.guestDrawn, .buildStarted])
        let (kept, _) = run([.captured(picture, ticket: ticket(of: effects)!), .buildEnded], from: first)
        #expect(kept.picture == picture)
        let (next, _) = run([.buildStarted], from: kept)
        #expect(next.picture == nil)
        #expect(next.isCapturing)
    }

    @Test func aBuildStartingUnderTheCoverKeepsItsPicture() {
        let (asked, effects) = run([.guestDrawn, .buildStarted])
        let (covered, _) = run([.captured(picture, ticket: ticket(of: effects)!), .launching], from: asked)
        #expect(run([.buildStarted], from: covered).0.picture == picture)
    }
}
