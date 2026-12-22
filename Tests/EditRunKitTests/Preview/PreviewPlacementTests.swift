// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

/// Where the pane goes as the window's width and the other sheets change while iOS still has something on screen.
@MainActor @Suite struct PreviewPlacementTests {
    /// UIKit's side: something is presented until told otherwise. `onPause` runs during the wait.
    final class Screen {
        var isPresenting = true
        var onPause: () -> Void = {}
        func pause() async { onPause(); await Task.yield() }
    }

    private let screen = Screen()

    private func placement(isCompact: Bool) -> PreviewPlacement {
        let placement = PreviewPlacement(isPresentingAnything: { [screen] in screen.isPresenting }, pause: screen.pause)
        placement.appeared(isCompact: isCompact)
        return placement
    }

    @Test func itStartsWhereTheWidthSays() {
        #expect(placement(isCompact: true).place == .sheet)
        #expect(placement(isCompact: false).place == .column)
    }

    @Test func narrowingWaitsForWhatIsStillGoingDown() async {
        let placement = placement(isCompact: false)
        var places: [PreviewPlacement.Place?] = []
        screen.onPause = { [screen] in places.append(placement.place); screen.isPresenting = false }
        placement.widthChanged(isCompact: true)
        await placement.settled()
        #expect(places == [nil])
        #expect(placement.place == .sheet)
    }

    /// Narrow and wide again while the agent's sheet stays up: the wait for the sheet must not outlive the width.
    @Test func wideningDuringTheWaitLeavesItInTheColumn() async {
        let placement = placement(isCompact: false)
        placement.widthChanged(isCompact: true)
        placement.widthChanged(isCompact: false)
        await placement.settled()
        #expect(placement.place == .column)
    }

    @Test func itStaysBehindASheetUntilThatHasGone() async {
        let placement = placement(isCompact: true)
        placement.otherChanged(isShown: true)
        #expect(placement.isBehindOther)
        var behind: [Bool] = []
        screen.onPause = { [screen] in behind.append(placement.isBehindOther); screen.isPresenting = false }
        placement.otherChanged(isShown: false)
        await placement.settled()
        #expect(behind == [true])
        #expect(!placement.isBehindOther)
    }

    @Test func aSheetOpenedDuringTheWaitStillHoldsItBack() async {
        let placement = placement(isCompact: true)
        placement.otherChanged(isShown: true)
        placement.otherChanged(isShown: false)
        placement.otherChanged(isShown: true)
        await placement.settled()
        #expect(placement.isBehindOther)
    }
}
