// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

/// What a gate record may claim. A pass needs every measurement the gate asks for; a missing one is "no data", never a pass.
@Suite struct GateVerdictTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let mib: UInt64 = 1 << 20

    private func samples(_ seconds: some Sequence<Int>, available: UInt64 = 700) -> [GuestMemorySample] {
        seconds.map { GuestMemorySample(time: t0 + TimeInterval($0), footprint: 140 * mib, available: available * mib) }
    }

    private func build(at seconds: TimeInterval = 4, ms: Int = 3_000, cache: GateRecord.Cache = .warm, succeeded: Bool = true,
                       skipped: Bool = false) -> GateRecord.Build {
        GateRecord.Build(startedAt: t0 + seconds, ms: ms, cache: cache, succeeded: succeeded, skipped: skipped)
    }

    /// An edit that measured everything: passes unless a test changes something.
    private func edit(_ change: (inout GateMeasurements) -> Void = { _ in }) -> GateRecord {
        var m = GateMeasurements(kind: .edit, startedAt: t0, finishedAt: t0 + 10, outcome: .succeeded)
        m.builds = [build()]
        m.swapMs = 1_200
        m.host = MemoryWindow(peakFootprint: 300 * mib, lowestAvailable: 900 * mib, samples: 3)
        m.guestSamples = samples(0...8)
        change(&m)
        return GateRecord(m)
    }

    private func expectNoData(_ record: GateRecord, _ word: String, _ location: SourceLocation = #_sourceLocation) {
        #expect(record.verdict.result == .noData, "\(record.verdict)", sourceLocation: location)
        #expect(record.verdict.reasons.contains { $0.contains(word) }, "\(record.verdict.reasons)", sourceLocation: location)
    }

    private func expectFail(_ record: GateRecord, _ word: String, _ location: SourceLocation = #_sourceLocation) {
        #expect(record.verdict.result == .fail, "\(record.verdict)", sourceLocation: location)
        #expect(record.verdict.reasons.contains { $0.contains(word) }, "\(record.verdict.reasons)", sourceLocation: location)
    }

    @Test func aFullyMeasuredEditPasses() {
        let record = edit()
        #expect(record.verdict == GateRecord.Verdict(result: .pass, reasons: []))
        #expect(record.buildMs == 3_000 && record.swapMs == 1_200 && record.buildToDrawnMs == 4_200)
    }

    // MARK: Missing measurements

    @Test func noGuestSamplesIsNoData() { expectNoData(edit { $0.guestSamples = [] }, "calculator's memory") }

    @Test func samplesOnlyFromBeforeTheBuildAreNoData() {
        expectNoData(edit { $0.builds = [build(at: 20, ms: 3_000)]; $0.finishedAt = t0 + 30 }, "calculator's memory")
    }

    @Test func aLongHoleInTheSamplesIsNoData() {
        expectNoData(edit {
            $0.finishedAt = t0 + 40
            $0.builds = [build(at: 4, ms: 21_000, cache: .cold)]
            $0.guestSamples = samples(0...6)   // stops two seconds into a 21 s compile
        }, "calculator's memory")
    }

    /// A warm compile can be shorter than the time between two samples.
    @Test func aBuildShorterThanTheSampleIntervalIsCoveredByItsNeighbours() {
        let record = edit { $0.builds = [GateRecord.Build(startedAt: t0 + 4.2, ms: 500, cache: .warm, succeeded: true)] }
        #expect(record.verdict.result == .pass)
    }

    @Test func noAvailableMemoryReadingIsNoDataForEitherProcess() {
        expectNoData(edit { $0.guestSamples = samples(0...8, available: 0) }, "calculator's available memory")
        expectNoData(edit { $0.host = MemoryWindow(peakFootprint: 1, lowestAvailable: nil, samples: 1) }, "app's available memory")
        expectNoData(edit { $0.host = nil }, "app's available memory")
    }

    @Test func noSwapTimeIsNoData() { expectNoData(edit { $0.swapMs = nil }, "build-to-screen") }

    @Test func anEditThatCompiledNothingIsNoData() {
        expectNoData(edit { $0.builds = [] }, "compiled")
        expectNoData(edit { $0.builds = [build(skipped: true)] }, "compiled")
    }

    @Test func anEditThatDidNotFinishIsNoDataHoweverGoodItsMemory() {
        for outcome: GateRecord.Outcome in [.cancelled, .answered, .interrupted, .buildFailed, .swapFailed, .failed] {
            expectNoData(edit { $0.outcome = outcome }, "didn't finish")
        }
    }

    @Test func lowMemoryFailsEvenWhenSomethingElseIsMissing() {
        let record = edit { $0.outcome = .cancelled; $0.guestSamples = samples(0...8, available: 499) }
        expectFail(record, "calculator's available memory")
        #expect(record.verdict.reasons.contains { $0.contains("didn't finish") })
    }

    // MARK: Time

    @Test func aWarmEditOverEightSecondsFails() {
        expectFail(edit { $0.builds = [build(ms: 7_000)]; $0.swapMs = 1_001 }, "8 s")
        #expect(edit { $0.builds = [build(ms: 7_000)]; $0.swapMs = 1_000 }.verdict.result == .pass)
    }

    @Test func aColdBuildIsNotJudgedOnTime() {
        let record = edit {
            $0.finishedAt = t0 + 40
            $0.builds = [build(ms: 21_000, cache: .cold)]
            $0.guestSamples = samples(0...30)
        }
        #expect(record.verdict.result == .pass && record.cache == .cold)
    }

    @Test func aSlowBuildFromAHalfFilledCacheIsNoData() {
        expectNoData(edit { $0.builds = [build(ms: 8_000, cache: .partial)] }, "compiler cache")
    }

    @Test func leavingTheAppDuringASlowSwapIsNoData() {
        expectNoData(edit { $0.swapMs = 30_000; $0.leftDuringSwap = true }, "was left")
    }

    /// The agent may build the same source twice. The second build reuses the first one's executable in no time.
    @Test func timeComesFromTheBuildThatCompiled() {
        let record = edit { $0.builds = [build(at: 1, ms: 7_500), build(at: 9, ms: 90, skipped: true)] }
        #expect(record.buildMs == 7_500)
        expectFail(record, "8 s")
    }

    @Test func timeComesFromTheLastBuildNotAFailedOneBeforeIt() {
        #expect(edit { $0.builds = [build(at: 1, ms: 2_000, succeeded: false), build(at: 5, ms: 2_500)] }.buildMs == 2_500)
    }

    @Test func oneColdBuildMakesTheEditCold() {
        #expect(edit { $0.builds = [build(at: 1, cache: .cold, succeeded: false), build(at: 5, cache: .warm)] }.cache == .cold)
    }

    // MARK: How the calculator ended

    private func ended(_ reason: GateRecord.GuestExit.Reason, appActive: Bool = true) -> GateRecord {
        edit { $0.guestExit = GateRecord.GuestExit(reason: reason, appActive: appActive) }
    }

    @Test func aCalculatorKilledWhileTheAppWasActiveFails() {
        let record = ended(.killed)
        expectFail(record, "killed")
        #expect(record.guest?.exit == GateRecord.GuestExit(reason: .killed, appActive: true))
    }

    @Test func aCalculatorThatCrashedByItselfIsNoData() { expectNoData(ended(.crashed), "crashed") }

    @Test func aCalculatorIOSEndedWhileTheAppWasAwayIsNoData() { expectNoData(ended(.killed, appActive: false), "wasn't active") }

    @Test func aCalculatorThatWasStoppedIsNoData() {
        for reason: GateRecord.GuestExit.Reason in [.stopped, .replaced, .launchFailed] { expectNoData(ended(reason), "ended") }
    }

    @Test func aCrashFileTellsACrashFromAKill() {
        #expect(GateRecord.GuestExit.Reason(.crashed(lastError: nil), hasCrashFile: true) == .crashed)
        #expect(GateRecord.GuestExit.Reason(.crashed(lastError: nil), hasCrashFile: false) == .killed)
        #expect(GateRecord.GuestExit.Reason(.stopped, hasCrashFile: false) == .stopped)
        #expect(GateRecord.GuestExit.Reason(.replaced, hasCrashFile: false) == .replaced)
        #expect(GateRecord.GuestExit.Reason(.launchFailed("x"), hasCrashFile: false) == .launchFailed)
    }

    /// iOS ends a suspended calculator silently; the app hears of it only once it is active again.
    @Test func aDeathHeardOfAfterComingBackCountsAsAway() {
        let last = samples([3])
        #expect(GateRecord.GuestExit.happenedWhileActive(isActive: true, becameActiveAt: nil, samples: last))
        #expect(GateRecord.GuestExit.happenedWhileActive(isActive: true, becameActiveAt: t0 + 2, samples: last))
        #expect(!GateRecord.GuestExit.happenedWhileActive(isActive: true, becameActiveAt: t0 + 60, samples: last))
        #expect(!GateRecord.GuestExit.happenedWhileActive(isActive: true, becameActiveAt: t0 + 60, samples: []))
        #expect(!GateRecord.GuestExit.happenedWhileActive(isActive: false, becameActiveAt: nil, samples: last))
        // It crashed before its next sample was due.
        #expect(GateRecord.GuestExit.happenedWhileActive(isActive: true, becameActiveAt: t0 + 60, samples: last, crashedAt: t0 + 60.4))
        #expect(!GateRecord.GuestExit.happenedWhileActive(isActive: true, becameActiveAt: t0 + 60, samples: last, crashedAt: t0 + 59))
    }

    // MARK: Builds with no edit

    private func other(_ kind: GateRecord.Kind, _ change: (inout GateMeasurements) -> Void = { _ in }) -> GateRecord {
        edit { $0.kind = kind; $0.swapMs = nil; $0.builds = [build(cache: .cold)]; change(&$0) }
    }

    @Test func aWarmUpNeedsTheCalculatorsMemoryButNoSwap() {
        #expect(other(.warmUp).verdict.result == .pass)
        expectNoData(other(.warmUp) { $0.guestSamples = [] }, "calculator's memory")
    }

    @Test func theFirstBuildHasNoCalculatorBesideIt() {
        let record = other(.firstBuild) { $0.guestSamples = [] }
        #expect(record.verdict.result == .pass && record.guest == nil)
        expectNoData(other(.firstBuild) { $0.host = nil }, "app's available memory")
    }

    // MARK: The swap's clock

    @Test func theSwapClockRunsFromTheStartThatWentThroughToTheFirstDraw() {
        let start = ContinuousClock.now
        var clock = SwapClock()
        #expect(clock.milliseconds == nil)
        clock.started(at: start)                        // another screen was in the way: it starts again
        clock.started(at: start + .seconds(30))
        clock.drew(at: start + .milliseconds(31_250))
        clock.drew(at: start + .seconds(90))            // the journal was cleared on a second try
        #expect(clock.milliseconds == 1_250)
    }

    @Test func drawingWithoutAStartGivesNoTime() {
        var clock = SwapClock()
        clock.drew(at: .now)
        #expect(clock.milliseconds == nil)
    }

    @Test func onlyLeavingDuringTheSwapCounts() {
        let start = ContinuousClock.now
        var clock = SwapClock()
        clock.appLeft()
        clock.started(at: start)
        #expect(!clock.appLeftDuringSwap)
        clock.appLeft()
        #expect(clock.appLeftDuringSwap)
        clock.started(at: start + .seconds(1))
        clock.drew(at: start + .seconds(2))
        clock.appLeft()
        #expect(!clock.appLeftDuringSwap)
    }
}
