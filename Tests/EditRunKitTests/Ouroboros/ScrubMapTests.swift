// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

@Suite struct ScrubMapTests {
    private let map = ScrubMap(versions: [2, 3, 4, 5, 6], width: 300, height: 60)

    @Test func theStripsEndsMapToTheFirstAndLastVersion() {
        #expect(map.outcome(x: 0, y: 30) == .version(2))
        #expect(map.outcome(x: 300, y: 30) == .version(6))
    }

    @Test func draggingPastAnEndStaysOnThatEndVersion() {
        #expect(map.outcome(x: -40, y: 30) == .version(2))
        #expect(map.outcome(x: 340, y: 30) == .version(6))
    }

    @Test(arguments: [3, 4, 5, 7, 20, 200]) func everyVersionCanBeReached(count: Int) {
        let map = ScrubMap(versions: Array(100..<(100 + count)), width: 320, height: 60)
        let reached = Set((0...320).compactMap { x -> Int? in
            if case .version(let i) = map.outcome(x: Double(x), y: 30) { return i } else { return nil }
        })
        #expect(reached == Set(100..<(100 + count)))
    }

    @Test func movingRightNeverSelectsAnEarlierVersion() {
        let picks = (0...300).compactMap { x -> Int? in
            if case .version(let i) = map.outcome(x: Double(x), y: 30) { return i } else { return nil }
        }
        #expect(picks == picks.sorted())
    }

    @Test func slidingOffTheStripCancels() {
        #expect(map.outcome(x: 150, y: -200) == .cancel)
        #expect(map.outcome(x: 150, y: 400) == .cancel)
    }

    @Test func aSmallWobbleOffTheStripDoesNotCancel() {
        #expect(map.outcome(x: 150, y: -5) != .cancel)
    }

    @Test func aStripWithNoVersionsCancels() {
        #expect(ScrubMap(versions: [], width: 300, height: 60).outcome(x: 10, y: 30) == .cancel)
    }

    @Test func gapsInTheVersionNumbersAreReportedAsTheNumbersNotPositions() {
        let gappy = ScrubMap(versions: [0, 3, 7], width: 300, height: 60)
        let picks = Set((0...300).compactMap { x -> Int? in
            if case .version(let v) = gappy.outcome(x: Double(x), y: 30) { return v } else { return nil }
        })
        #expect(picks == [0, 3, 7])
        #expect(gappy.outcome(x: 300, y: 30) == .version(7))
    }
}

@Suite struct StripWindowTests {
    private func window(_ count: Int, showing current: Int? = nil) -> StripWindow {
        StripWindow(all: Array(0..<count), showing: current ?? count - 1)
    }

    @Test func fewVersionsAreAllShownWithNothingBeyond() {
        for count in [1, 5, StripWindow.capacity] {
            let w = window(count)
            #expect(w.visible == Array(0..<count))
            #expect(w.older == 0 && w.newer == 0)
        }
    }

    @Test func manyVersionsShowOnlyAHandfulWithTheCurrentOneInView() {
        for current in [0, 250, 499] {
            let w = window(500, showing: current)
            #expect(w.visible.count == StripWindow.capacity)
            #expect(w.visible.contains(current))
            #expect(w.older + w.visible.count + w.newer == 500)
        }
    }

    @Test func slidingStopsAtEitherEnd() {
        var w = window(500)
        w.slide(by: 10_000); #expect(w.visible.last == 499 && w.newer == 0)
        w.slide(by: -10_000); #expect(w.visible.first == 0 && w.older == 0)
    }

    @Test func everyVersionCanBeReachedAndPickedBySliding() {
        var w = window(500)
        var seen = Set<Int>()
        while w.older > 0 { seen.formUnion(w.visible); w.slide(by: -StripWindow.capacity) }
        seen.formUnion(w.visible)
        #expect(seen == Set(0..<500))
    }

    @Test func theLongerTheFingerStaysTheFasterItMoves() {
        let speeds = stride(from: StripWindow.edgeDelay, through: 3, by: 0.5).map(StripWindow.speed(heldFor:))
        #expect(speeds == speeds.sorted())
        #expect(speeds.last! > speeds.first! * 10)
    }

    @Test func holdingAtTheEdgeReachesVersionZeroFrom500InAFewSeconds() {
        var w = window(500)
        var t = 0.0
        let tick = 1.0 / 30
        while w.older > 0, t < 30 { t += tick; w.slide(by: -StripWindow.step(heldFor: t, tick: tick)) }
        #expect(w.older == 0)
        #expect(t <= 3.5, "took \(t)s")
    }

    @Test func aFingerThatRestsAtAnEndAndLiftsBeforeTheDelayMovesNothing() {
        var w = window(500)
        let before = w.visible
        var t = 0.0
        let tick = StripWindow.tick
        while t < StripWindow.edgeDelay - tick { t += tick; w.slide(by: -StripWindow.step(heldFor: t, tick: tick)) }
        #expect(w.visible == before, "the version under the finger must still be there to pick")
    }

    @Test func onceTheDelayIsOverEveryTickMovesAtLeastOneVersion() {
        #expect(StripWindow.step(heldFor: StripWindow.edgeDelay + 0.05, tick: StripWindow.tick) >= 1)
    }

    @Test func gapsInNumbersAreKept() {
        var w = StripWindow(all: (0..<200).map { $0 * 3 }, showing: 597)
        #expect(w.visible.last == 597)
        w.slide(by: -1000)
        #expect(w.visible.first == 0)
    }
}
