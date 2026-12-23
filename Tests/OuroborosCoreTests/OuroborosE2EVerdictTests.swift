// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation
import Testing
@testable import OuroborosCore

struct OuroborosE2EVerdictTests {
    typealias Edit = OuroborosE2EObservations.Edit

    private static func change(_ screen: Int, kind: Edit.Kind = .change, stored: Int = 7) -> Edit {
        Edit(kind: kind, result: .succeeded, message: nil, diagnosticCount: 0, screenEdit: screen, storedValue: stored,
             totalMs: 400)
    }

    /// (a) one change, (b) a broken edit then its fix, (c) ten more changes.
    private static func passingRun() -> OuroborosE2EObservations {
        let broken = Edit(kind: .broken, result: .failed, message: nil, diagnosticCount: 1, screenEdit: 1, storedValue: 7,
                          totalMs: nil)
        return OuroborosE2EObservations(expectedStoredValue: 7,
                                          edits: [change(1), broken, change(3, kind: .fix)] + (4...13).map { change($0) })
    }

    private func replacing(_ index: Int, with edit: Edit) -> OuroborosE2EObservations {
        var run = Self.passingRun()
        run.edits[index] = edit
        return run
    }

    @Test func oneLoaderErrorFailsTheRun() {
        let loaderError = Edit(kind: .change, result: .unavailable, message: "load: dlopen(Edit9.dylib): code signature invalid",
                               diagnosticCount: 0, screenEdit: 8, storedValue: 7, totalMs: nil)

        let verdict = OuroborosE2EVerdict.judge(replacing(8, with: loaderError))

        #expect(!verdict.passed)
        #expect(verdict.failures.contains { $0.contains("loader error") && $0.contains("code signature invalid") })
    }

    @Test func aLoaderErrorMarkedAsUnrunnableFailsTheRun() {
        let message = AgentUnrunnableBuild.reason("load: dlopen(Edit9.dylib): code signature invalid")
        let loaderError = Edit(kind: .change, result: .unavailable, message: message,
                               diagnosticCount: 0, screenEdit: 8, storedValue: 7, totalMs: nil)

        let verdict = OuroborosE2EVerdict.judge(replacing(8, with: loaderError))

        #expect(verdict.failures.contains { $0.contains("loader error") })
    }

    @Test func aCompleteRunPasses() {
        let verdict = OuroborosE2EVerdict.judge(Self.passingRun())

        #expect(verdict.passed, "\(verdict.failures)")
    }

    @Test func aStoredValueThatResetsFailsTheRun() {
        #expect(!OuroborosE2EVerdict.judge(replacing(5, with: Self.change(6, stored: 0))).passed)
    }

    @Test func aBrokenEditThatChangesTheScreenFailsTheRun() {
        let broken = Edit(kind: .broken, result: .failed, message: nil, diagnosticCount: 1, screenEdit: nil, storedValue: 7,
                          totalMs: nil)

        #expect(!OuroborosE2EVerdict.judge(replacing(1, with: broken)).passed)
    }

    @Test func aBrokenEditTheAgentNeverSawFailsTheRun() {
        let unseen = Edit(kind: .broken, result: .failed, message: nil, diagnosticCount: 0, screenEdit: 1, storedValue: 7,
                          totalMs: nil)

        #expect(!OuroborosE2EVerdict.judge(replacing(1, with: unseen)).passed)
    }

    @Test func aBrokenEditWithoutAFixFailsTheRun() {
        var run = Self.passingRun()
        run.edits.remove(at: 2)

        #expect(!OuroborosE2EVerdict.judge(run).passed)
    }

    @Test func aRunWithoutABrokenEditFails() {
        let run = OuroborosE2EObservations(expectedStoredValue: 7, edits: (1...12).map { Self.change($0) })

        let verdict = OuroborosE2EVerdict.judge(run)

        #expect(!verdict.passed)
        #expect(verdict.failures.contains { $0.contains("broken") })
    }

    @Test func fewerThanTwelveEditsOnScreenFailTheRun() {
        var run = Self.passingRun()
        run.edits.removeLast()

        #expect(!OuroborosE2EVerdict.judge(run).passed)
    }

    @Test func anEditThatDoesntMoveTheScreenOnFailsTheRun() {
        #expect(!OuroborosE2EVerdict.judge(replacing(5, with: Self.change(5))).passed)
    }

    // MARK: The app's probe

    private static func probed(_ screen: Int, before: [String: String], after: [String: String]) -> Edit {
        var edit = change(screen)
        edit.probeBefore = before
        edit.probeAfter = after
        return edit
    }

    @Test func aProbedValueThatChangesAcrossASwapFailsTheRunAndNamesIt() {
        let moved = Self.probed(6, before: ["map.lastViewpoint": "40.7,-73.9", "launch": "0x1"],
                                after: ["map.lastViewpoint": "0,0", "launch": "0x1"])

        let verdict = OuroborosE2EVerdict.judge(replacing(5, with: moved))

        #expect(!verdict.passed)
        #expect(verdict.failures.contains { $0.contains("map.lastViewpoint") && $0.contains("Build 6") })
        #expect(!verdict.failures.contains { $0.contains("launch") })
    }

    @Test func aProbedValueThatDisappearsAfterASwapFailsTheRun() {
        let gone = Self.probed(6, before: ["dataClient": "0x2"], after: [:])

        #expect(!OuroborosE2EVerdict.judge(replacing(5, with: gone)).passed)
    }

    @Test func probedValuesThatHoldAcrossEverySwapPass() {
        let held = Self.probed(6, before: ["establishments": "42"], after: ["establishments": "42"])

        let verdict = OuroborosE2EVerdict.judge(replacing(5, with: held))

        #expect(verdict.passed, "\(verdict.failures)")
    }

    @Test func theRequiredNumberOfEditsOnScreenComesFromTheScript() {
        let broken = Edit(kind: .broken, result: .failed, message: nil, diagnosticCount: 2, screenEdit: 2, storedValue: 7,
                          totalMs: nil)
        let run = OuroborosE2EObservations(expectedStoredValue: 7,
                                             edits: [Self.change(1), Self.change(2), broken, Self.change(4, kind: .fix)])

        #expect(OuroborosE2EVerdict.judge(run, requiredEditsOnScreen: 3).passed)
        #expect(!OuroborosE2EVerdict.judge(run, requiredEditsOnScreen: 4).passed)
    }
}
