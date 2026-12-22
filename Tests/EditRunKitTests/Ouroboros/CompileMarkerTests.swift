// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

@Suite struct CompileMarkerTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("compile-\(UUID().uuidString)")
    private let when = Date(timeIntervalSince1970: 1_000)

    /// A fresh `CompileMarker` on the same folder stands for the next launch of the app.
    private func marker(at date: Date? = nil) -> CompileMarker {
        CompileMarker(folder: folder, now: { date ?? when })
    }

    private func death(_ kind: CompileMarker.Kind?, started: TimeInterval = 0, noticed: TimeInterval = 60) -> CompileMarker.Death {
        .init(kind: kind, startedAt: when + started, noticedAt: when + noticed)
    }

    @Test func aCleanCompileLeavesAMarkerUntilItFinishes() {
        let marker = marker()
        let token = marker.begin(.edit)
        #expect(marker.openMarkerCount == 1)
        marker.finish(token)
        #expect(marker.openMarkerCount == 0)
        #expect(self.marker(at: when + 60).recoverDeath() == nil)
    }

    @Test(arguments: CompileMarker.Kind.allCases) func aCompileThatDiedIsFoundAtBootWithItsKind(kind: CompileMarker.Kind) {
        _ = marker().begin(kind)   // the process dies: no finish
        let boot = marker(at: when + 60)
        #expect(boot.recoverDeath() == death(kind))
        #expect(boot.lastDeath() == death(kind))
        #expect(boot.recoverDeath() == nil)   // reported once
    }

    @Test func recoveringWithNothingInterruptedFindsNothing() {
        #expect(marker().recoverDeath() == nil)
    }

    @Test func beginAlwaysStartsAndNeverReportsADeath() {
        let marker = marker()
        _ = marker.begin(.warmUp)
        _ = marker.begin(.edit)   // an edit sent while the warm-up still runs in this process
        #expect(marker.lastDeath() == nil)
        #expect(marker.openMarkerCount == 2)
    }

    @Test func anEditDuringAWarmUp_warmUpFinishesFirst_aDeathIsTheEdit() {
        let marker = marker()
        let warm = marker.begin(.warmUp)
        _ = marker.begin(.edit)
        marker.finish(warm)
        #expect(self.marker(at: when + 60).recoverDeath()?.kind == .edit)
    }

    @Test func anEditDuringAWarmUp_editFinishesFirst_aDeathIsTheWarmUp() {
        let marker = marker()
        _ = marker.begin(.warmUp)
        let edit = marker.begin(.edit)
        marker.finish(edit)
        #expect(self.marker(at: when + 60).recoverDeath()?.kind == .warmUp)
    }

    @Test func whenSeveralCompilesDiedTheEarliestIsReported() {
        let first = CompileMarker(folder: folder, now: { when })
        _ = first.begin(.warmUp)
        let later = CompileMarker(folder: folder, now: { when + 5 })
        _ = later.begin(.edit)
        #expect(marker(at: when + 60).recoverDeath() == death(.warmUp))
    }

    @Test func aDamagedMarkerCountsAsADeadCompileOfUnknownKind() throws {
        let marker = marker()
        _ = marker.begin(.edit)
        let file = try #require(marker.openMarkerFiles.first)
        try Data("not json".utf8).write(to: file)
        let found = try #require(self.marker(at: when + 60).recoverDeath())
        #expect(found.kind == nil)
    }

    @Test func theDeathRecordSurvivesALaterGoodCompile() {
        _ = marker().begin(.edit)
        let boot = marker(at: when + 60)
        _ = boot.recoverDeath()
        boot.finish(boot.begin(.edit))
        #expect(boot.lastDeath() != nil)
    }

    @Test(arguments: CompileMarker.Kind.allCases) func leavingTheAppIsNotADeathForAnyKind(kind: CompileMarker.Kind) {
        let marker = marker()
        _ = marker.begin(kind)
        marker.suspend()   // iOS may kill the app while it is away
        let next = self.marker(at: when + 60)
        #expect(next.recoverDeath() == nil)
        #expect(next.lastDeath() == nil)
    }

    @Test func leavingTheAppParksEveryOpenCompileAndComingBackRestoresThemAll() {
        let marker = marker()
        _ = marker.begin(.warmUp)
        _ = CompileMarker(folder: folder, now: { when + 5 }).begin(.edit)
        marker.suspend()
        #expect(marker.openMarkerCount == 0)
        marker.resume()
        #expect(marker.openMarkerCount == 2)
        #expect(self.marker(at: when + 60).recoverDeath() == death(.warmUp))   // died in the foreground
    }

    @Test func aCompileFinishedWhileAwayLeavesNothingToResume() {
        let marker = marker()
        let token = marker.begin(.rebuild)
        marker.suspend()
        marker.finish(token)
        marker.resume()
        #expect(marker.openMarkerCount == 0)
        #expect(self.marker(at: when + 60).recoverDeath() == nil)
    }
}
