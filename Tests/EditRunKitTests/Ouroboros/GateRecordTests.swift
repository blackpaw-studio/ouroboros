// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

@Suite struct GateRecordTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let mib: UInt64 = 1 << 20

    private func line(_ seconds: Double, _ footprint: UInt64, _ available: UInt64) -> String {
        "\(Int((t0.timeIntervalSince1970 + seconds) * 1000)) \(footprint * mib) \(available * mib)"
    }

    private func make(guest: [GuestMemorySample] = [], exit: GateRecord.GuestExit? = nil, hostAvailable: UInt64 = 900,
                      outcome: GateRecord.Outcome = .succeeded) -> GateRecord {
        var m = GateMeasurements(kind: .edit, startedAt: t0, finishedAt: t0 + 10, outcome: outcome)
        m.captureMs = 400
        m.builds = [GateRecord.Build(startedAt: t0 + 1, ms: 2_000, cache: .warm, succeeded: true)]
        m.swapMs = 900
        m.host = MemoryWindow(peakFootprint: 300 * mib, lowestAvailable: hostAvailable * mib, samples: 3)
        m.guestSamples = guest
        m.guestExit = exit
        return GateRecord(m)
    }

    // MARK: The guest's log

    @Test func aLogLineIsTimeFootprintAndAvailableMemory() {
        let samples = GuestMemoryLog.parse(line(0, 120, 800) + "\n" + line(1, 130, 790) + "\n")
        #expect(samples.count == 2)
        #expect(samples[1].footprint == 130 * mib && samples[1].available == 790 * mib)
    }

    @Test func damagedLinesAreSkippedNotFatal() {
        let samples = GuestMemoryLog.parse("garbage\n" + line(0, 120, 800) + "\n1 2\n1700000000000 12 x\n1700000000000 1")
        #expect(samples.count == 1)
    }

    @Test func theGuestWindowUsesOnlySamplesFromTheBuild() throws {
        let samples = GuestMemoryLog.parse([line(-5, 900, 50), line(2, 140, 700), line(6, 160, 600), line(30, 700, 20)].joined(separator: "\n"))
        let window = try #require(GuestMemoryLog.window(samples, from: t0, to: t0 + 10))
        #expect(window.samples == 2)
        #expect(window.peakFootprint == 160 * mib)
        #expect(window.lowestAvailable == 600 * mib)
    }

    @Test func noSampleInTheWindowGivesNoWindow() {
        #expect(GuestMemoryLog.window(GuestMemoryLog.parse(line(-5, 1, 1)), from: t0, to: t0 + 10) == nil)
    }

    @Test func availableMemoryOfZeroMeansUnknownNotAnEmptyTank() throws {
        let samples = GuestMemoryLog.parse([line(1, 140, 0), line(2, 150, 0)].joined(separator: "\n"))
        let window = try #require(GuestMemoryLog.window(samples, from: t0, to: t0 + 10))
        #expect(window.lowestAvailable == nil)
    }

    @Test func aZeroAmongRealReadingsIsIgnored() throws {
        let samples = GuestMemoryLog.parse([line(1, 140, 0), line(2, 150, 700)].joined(separator: "\n"))
        #expect(try #require(GuestMemoryLog.window(samples, from: t0, to: t0 + 10)).lowestAvailable == 700 * mib)
    }

    @Test func lowAvailableMemoryInEitherProcessFails() {
        let guest = GuestMemoryLog.parse(line(2, 140, 700))
        #expect(make(guest: guest, hostAvailable: 499).verdict.result == .fail)
        #expect(make(guest: guest, hostAvailable: 500).verdict.result == .pass)
        #expect(make(guest: GuestMemoryLog.parse(line(2, 140, 499))).verdict.result == .fail)
    }

    // MARK: Deaths

    @Test func aWarmUpThatDiedGivesARecordWithItsOwnDate() {
        let death = WarmUpMarker.Death(startedAt: t0, noticedAt: t0 + 60)
        let record = GateRecord.warmUpDied(death)
        #expect(record.kind == .warmUp && record.outcome == .hostDied(phase: "warm-up"))
        #expect(record.startedAt == t0 && record.finishedAt == t0 + 60)
        #expect(record.verdict.result == .fail)
    }

    // MARK: The log

    private func log() -> GateLog {
        GateLog(file: FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)/gate.jsonl"))
    }

    @Test func recordsAreKeptOneJSONLinePerRecordInOrder() {
        let log = log()
        log.append(make(outcome: .succeeded))
        log.append(make(outcome: .cancelled))
        #expect(log.records().map(\.outcome) == [.succeeded, .cancelled])
        #expect(log.records().allSatisfy { $0.kind == .edit })
    }

    @Test func theDeathFileIsCountedOnceHoweverOftenItIsRead() {
        let log = log()
        let death = WarmUpMarker.Death(startedAt: t0, noticedAt: t0 + 60)
        log.recordWarmUpDeathIfNew(death)
        log.recordWarmUpDeathIfNew(death)
        #expect(log.records().count == 1)
        log.recordWarmUpDeathIfNew(WarmUpMarker.Death(startedAt: t0 + 500, noticedAt: t0 + 560))
        #expect(log.records().count == 2)
    }

    @Test func theSummaryNamesKillsAndTheLowestMemory() {
        let log = log()
        log.append(make(hostAvailable: 900))
        log.append(make(guest: GuestMemoryLog.parse(line(1, 140, 650))))
        log.append(make(exit: GateRecord.GuestExit(reason: .killed, appActive: true)))
        let summary = log.summary()
        #expect(summary.records == 3 && summary.kills == 1)
        #expect(summary.lowestAvailable == 650 * mib)
        #expect(!summary.passes)
    }

    @Test func aSummaryPassesOnlyWhenEveryRecordDoes() {
        let log = log()
        #expect(!log.summary().passes)   // nothing measured
        log.append(make(guest: GuestMemoryLog.parse(line(2, 140, 700))))
        #expect(log.summary().passes)
        log.append(make())               // no memory samples
        #expect(!log.summary().passes && log.summary().kills == 0)
    }

    @Test func aDamagedLineDoesNotLoseTheRestOfTheLog() throws {
        let log = log()
        log.append(make())
        let handle = try FileHandle(forWritingTo: log.file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data("{broken\n".utf8)); try handle.close()
        log.append(make())
        #expect(log.records().count == 2)
    }

    @Test func nothingInARecordCanHoldFreeText() throws {
        let record = make()
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        let allowed: Set<String> = ["kind", "startedAt", "finishedAt", "phases", "captureMs", "builds", "buildMs", "swapMs", "buildToDrawnMs",
                                    "leftDuringSwap", "cache", "host", "guest", "appState", "compiling", "outcome", "verdict"]
        #expect(Set(json.keys).isSubset(of: allowed))
    }

    // MARK: Phases

    @Test func phaseTimingsAddUpTimeSpentInEach() {
        var clock = PhaseClock(startedAt: t0)
        clock.enter("writing", at: t0)
        clock.enter("building", at: t0 + 2)
        clock.enter("writing", at: t0 + 5)
        let phases = clock.finish(at: t0 + 6)
        #expect(phases == [GateRecord.PhaseTime(name: "writing", ms: 3_000), GateRecord.PhaseTime(name: "building", ms: 3_000)])
    }

    // MARK: How an edit ended

    @Test func anEditEndsWhenTheSessionIsIdleOrFailedAndNotBefore() {
        for phase: EditSession.Phase in [.writing, .building, .fixing, .cancelling, .readyToSwap, .swapping, .finishing(error: nil),
                                         .restoring(after: .idle, error: nil)] {
            #expect(GateRecord.Outcome(endingIn: phase, reachedFinishing: false) == nil, "\(phase)")
        }
    }

    @Test func idleAfterTheNewVersionDrewIsSuccessAndOtherwiseCancelled() {
        #expect(GateRecord.Outcome(endingIn: .idle, reachedFinishing: true) == .succeeded)
        #expect(GateRecord.Outcome(endingIn: .idle, reachedFinishing: false) == .cancelled)
    }

    @Test func eachFailureHasItsOwnOutcome() {
        func outcome(_ failure: EditSession.Failure) -> GateRecord.Outcome? { GateRecord.Outcome(endingIn: .failed(failure), reachedFinishing: false) }
        #expect(outcome(.didNotBuild) == .buildFailed)
        #expect(outcome(.answered(reply: "no")) == .answered)
        #expect(outcome(.interrupted) == .interrupted)
        #expect(outcome(.swapFailed) == .swapFailed)
        #expect(outcome(.apiError("x")) == .failed)
        #expect(outcome(.needsKey) == .failed)
    }
}
