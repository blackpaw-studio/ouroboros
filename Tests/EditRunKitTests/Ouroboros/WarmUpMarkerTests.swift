// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

@Suite struct WarmUpMarkerTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("warmup-\(UUID().uuidString)")
    private let when = Date(timeIntervalSince1970: 1_000)

    private func marker(at date: Date? = nil) -> WarmUpMarker {
        WarmUpMarker(folder: folder, now: { date ?? when })
    }

    @Test func aCleanLaunchRunsAndLeavesAMarkerUntilItFinishes() throws {
        let marker = marker()
        #expect(marker.begin() == .run)
        #expect(FileManager.default.fileExists(atPath: marker.markerFile.path))
        marker.finish()
        #expect(!FileManager.default.fileExists(atPath: marker.markerFile.path))
    }

    @Test func aWarmUpThatDiedIsSkippedOnceAndRecorded() throws {
        #expect(marker().begin() == .run)   // the process dies here: no finish()
        let next = marker(at: when + 60)
        #expect(next.begin() == .skippedAfterDeath(startedAt: when))
        #expect(next.lastDeath()?.startedAt == when)
        #expect(next.lastDeath()?.noticedAt == when + 60)
    }

    @Test func theLaunchAfterTheSkipTriesAgain() {
        _ = marker().begin()
        #expect(marker(at: when + 60).begin() == .skippedAfterDeath(startedAt: when))
        #expect(marker(at: when + 120).begin() == .run)
    }

    @Test func oneBadLaunchDoesNotDisableWarmUpForGood() {
        _ = marker().begin()
        _ = marker(at: when + 60).begin()
        let third = marker(at: when + 120)
        #expect(third.begin() == .run)
        third.finish()
        #expect(marker(at: when + 180).begin() == .run)
    }

    @Test func aDamagedMarkerCountsAsADeadWarmUp() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: folder.appendingPathComponent(WarmUpMarker.markerFileName))
        if case .skippedAfterDeath = marker().begin() {} else { Issue.record("expected a skip") }
    }

    @Test func theDeathRecordSurvivesALaterGoodWarmUp() {
        _ = marker().begin()
        _ = marker(at: when + 60).begin()
        let third = marker(at: when + 120)
        _ = third.begin(); third.finish()
        #expect(third.lastDeath() != nil)
    }

    @Test func leavingTheAppClearsTheMarkerSoAQuitIsNotCountedAsADeath() {
        let marker = marker()
        _ = marker.begin()
        marker.suspend()   // the app goes to the background; iOS may kill it there
        let next = self.marker(at: when + 60)
        #expect(next.begin() == .run)
        #expect(next.lastDeath() == nil)
    }

    @Test func comingBackWritesTheMarkerAgainWhileTheCompileIsStillRunning() {
        let marker = marker()
        _ = marker.begin()
        marker.suspend()
        marker.resume()
        #expect(FileManager.default.fileExists(atPath: marker.markerFile.path))
        #expect(self.marker(at: when + 60).begin() == .skippedAfterDeath(startedAt: when))   // died while in the foreground
    }

    @Test func aFinishedWarmUpLeavesNothingToResume() {
        let marker = marker()
        _ = marker.begin()
        marker.suspend()
        marker.finish()
        marker.resume()   // the host only calls this while the compile runs, but a late call must not invent a death
        #expect(self.marker(at: when + 60).begin() == .run)
    }

    // MARK: A marker the last process left

    @Test func aDeathLeftByTheLastProcessSurvivesLeavingTheAppBeforeTheNextWarmUp() {
        _ = marker().begin()   // the process dies here
        let next = marker(at: when + 60)
        next.settleAtBoot()
        next.suspend()         // the app is left, or quit, before its own warm-up starts
        #expect(next.lastDeath()?.startedAt == when)
        #expect(next.lastDeath()?.noticedAt == when + 60)
        next.resume()
        #expect(next.begin() == .skippedAfterDeath(startedAt: when))
    }

    @Test func aSettledDeathIsSkippedOnceEvenIfThatLaunchNeverGetsToItsWarmUp() {
        _ = marker().begin()
        marker(at: when + 60).settleAtBoot()     // this launch ends before its warm-up
        let third = marker(at: when + 120)
        third.settleAtBoot()
        #expect(third.begin() == .skippedAfterDeath(startedAt: when))
        #expect(third.lastDeath()?.noticedAt == when + 60)   // still one death
        #expect(marker(at: when + 180).begin() == .run)
    }

    @Test func bootAfterAQuitInTheBackgroundIsNotADeath() {
        let first = marker()
        _ = first.begin()
        first.suspend()
        let next = marker(at: when + 60)
        next.settleAtBoot()
        #expect(next.lastDeath() == nil)
        #expect(next.begin() == .run)
    }

    @Test func aCleanBootSettlesNothing() {
        let marker = marker()
        marker.settleAtBoot()
        #expect(marker.lastDeath() == nil && marker.begin() == .run)
    }

    @Test func aDeathKeepsWhatTheCompilerCacheWasLike() {
        _ = marker().begin(cache: .cold)
        let next = marker(at: when + 60)
        next.settleAtBoot()
        #expect(next.lastDeath()?.cache == .cold)
    }
}
