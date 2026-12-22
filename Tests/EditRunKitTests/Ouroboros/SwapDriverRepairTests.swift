// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

/// A new version that fails by its own fault: the last good one comes back, and the agent gets one try at the source.
@MainActor @Suite struct SwapDriverRepairTests {
    typealias Host = SwapTestHost
    private static let works = AgentRunner.Outcome.succeeded(launched: false)

    /// The first version of the edit has crashed, and the last good one is back.
    private func needingRepair(_ host: Host) async throws -> EditSession.EditID {
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        #expect(await host.swap(to: "new", edit: edit) == .needsRepair(.crashed))
        return edit
    }

    /// The agent has changed the failed source, and built it.
    private func repaired(_ host: Host, _ edit: EditSession.EditID) throws {
        try host.files.setSource("// repaired\n")
        #expect(try host.disk.journal.sourceChanged())
        _ = host.apply(.agentEnded(edit, Self.works, sourceChanged: true))
        #expect(host.session.phase == .readyToSwap)
    }

    /// What the owner does with the effects of an event it sent.
    private func restoring(_ host: Host, _ event: EditSession.Event) async {
        guard host.apply(event).contains(.restoreSource(host.session.editID)) else { return }
        await host.driver.restoreSource(host.session.editID)
        await host.settle()
    }

    // MARK: Getting one

    @Test(arguments: [Host.Guest.crashes, .hangs, .diesInTheCheck])
    func theLastGoodVersionComesBackWithTheFailedSourceLeftToRepair(guest: Host.Guest) async throws {
        let host = try Host()
        try host.files.setTape("12 + 30")
        let edit = try await host.readyToSwap()
        host.guests[2] = guest
        host.deadlinesRun = guest == .hangs

        #expect(await host.swap(to: "new", edit: edit) == .needsRepair(guest == .hangs ? .hung : .crashed))
        #expect(host.driver.state.screen == .guest && host.installed == "old" && host.current == 0)
        #expect(host.launches == ["launch new(swapping)", "launch old(editing)"], "a death from here on undoes the edit")
        #expect(host.tapes.last == "12 + 30")
        #expect(try host.source() == "// new\n")
        #expect(host.session.phase == .fixing && host.session.canCancel && host.kept.text == nil)
    }

    @Test func anEndWithNoCrashReportGetsNoRepair() async throws {
        for during in [Host.Guest.isKilled, .drawsThenWaits] {
            let host = try Host()
            let original = try host.source()
            let edit = try await host.readyToSwap()
            host.guests[2] = during
            if during == .drawsThenWaits {
                host.checksRun = false
                host.whileLaunching = { [unowned host] attempt in
                    if attempt == 2 { Task { await host.idle(); host.events[2]?(.drawn); host.events[2]?(.killed) } }
                }
            }
            #expect(await host.swap(to: "new", edit: edit) == .failed(reason: "killed"))
            #expect(host.session.phase == .failed(.swapFailed))
            #expect(try host.source() == original)
            try host.expectAgreement()
        }
    }

    @Test func aVersionThatCouldNotBeStartedGetsNoRepair() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .failsToStart
        #expect(await host.swap(to: "new", edit: edit) == .failed(reason: "couldn't be signed"))
        try host.expectAgreement()
    }

    @Test func leavingTheAppWhileItStartsGetsNoRepair() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests = [2: .crashes, 3: .crashes]
        host.whileLaunching = { [unowned host] attempt in if attempt < 4 { host.isActive = false; host.isActive = true } }
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("it was to be repaired"); return }
        try host.expectAgreement()
    }

    // MARK: What becomes of it

    @Test func theRepairedVersionIsCheckedAndKept() async throws {
        let host = try Host()
        let edit = try await needingRepair(host)
        try repaired(host, edit)
        #expect(await host.swap(to: "one", edit: edit, summary: "Fixed it.") == .swapped)
        #expect(host.current == 1 && host.installed == "one" && host.session.phase == .idle)
        #expect(host.files.store.record(for: .version(1))?.summary == "Fixed it.")
        #expect(try host.source() == "// repaired\n")
        try host.expectAgreement()
        #expect(!host.hasCandidate)
    }

    @Test(arguments: [Host.Guest.crashes, .diesInTheCheck, .isKilled])
    func aSecondFailureIsTheLast(guest: Host.Guest) async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await needingRepair(host)
        try repaired(host, edit)
        host.guests[4] = guest
        guard case .failed = await host.swap(to: "one", edit: edit) else { Issue.record("it isn't over"); return }
        #expect(host.session.phase == .failed(.swapFailed) && host.installed == "old" && host.driver.state.screen == .guest)
        #expect(try host.source() == original)
        try host.expectAgreement()
        #expect(!host.hasCandidate)
    }

    @Test func theSameSourceAgainIsNoRepairAndNorIsTheOneFromBeforeTheEdit() async throws {
        let host = try Host()
        let original = try host.source()
        _ = try await needingRepair(host)
        #expect(try !host.disk.journal.sourceChanged())
        try host.files.setSource(original)
        #expect(try !host.disk.journal.sourceChanged())
        try host.files.setSource("// repaired\n")
        #expect(try host.disk.journal.sourceChanged())
    }

    @Test func cancelDuringTheRepairRestoresWithTheCalculatorStillRunning() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await needingRepair(host)
        try host.files.setSource("// half\n")
        #expect(host.apply(.cancel) == [.cancelAgent(edit)])
        host.log = []
        await restoring(host, .agentEnded(edit, .cancelled, sourceChanged: true))
        #expect(host.session.phase == .idle && host.log.isEmpty, "nothing was stopped or launched")
        #expect(try host.source() == original)
        try host.expectAgreement()
        #expect(!host.hasCandidate)
    }

    /// The last good version runs on what is there. The copy from before the edit outlives the failed version it came with.
    @Test func dataTheFirstVersionDestroyedIsKeptThroughTheRepair() async throws {
        let host = try Host()
        host.whileLaunching = { [unowned host] in if $0 == 2 { try? host.files.setTape("") } }
        let edit = try await needingRepair(host)
        try repaired(host, edit)
        #expect(await host.swap(to: "one", edit: edit) == .swapped)
        let replaced = host.files.store.replacedData
        let kept = replaced.latest(usedBy: 0).flatMap { replaced.data($0) }
        #expect(kept.flatMap { try? String(contentsOf: $0.appendingPathComponent("Documents/tape.json"), encoding: .utf8) } == "1+1")
    }

    // MARK: Before the agent starts

    @Test func cancelWhileTheLastGoodVersionComesBack() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        host.whileLaunching = { [unowned host] attempt in if attempt == 3 { _ = host.apply(.cancel) } }
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("a repair was asked for"); return }
        #expect(host.session.phase == .idle && host.driver.state.screen == .guest)
        #expect(try host.source() == original)
        try host.expectAgreement()
    }

    @Test func leavingTheAppWhileTheLastGoodVersionComesBackInterruptsTheEdit() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        host.whileLaunching = { [unowned host] attempt in if attempt == 3 { host.isActive = false; host.isActive = true } }
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("a repair was asked for"); return }
        #expect(host.session.phase == .failed(.interrupted) && host.kept.text == "add a tip key")
        #expect(try host.source() == original)
        try host.expectAgreement()
    }

    /// It may be what the failed version left in the data, so that is put right first.
    @Test func aLastGoodVersionThatWontStartComesFirst() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        host.guests = [2: .crashes, 3: .crashes]
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("a repair was asked for"); return }
        #expect(host.session.phase == .failed(.swapFailed) && host.driver.state.screen == .guest)
        #expect(try host.source() == original)
        try host.expectAgreement()
    }

    @Test func withoutAWholeCopyOfTheLastGoodVersionThereIsNoRepair() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        try host.loseStoredApp()
        host.guests[2] = .crashes
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("a repair was asked for"); return }
        #expect(host.log.contains("rebuild") && host.session.phase == .failed(.swapFailed))
        #expect(try host.source() == original)
        try host.expectAgreement()
    }

    // MARK: The app dies

    @Test func aDeathDuringTheRepairUndoesTheEditAndOffersItAgain() async throws {
        let host = try Host()
        let original = try host.source()
        _ = try await needingRepair(host)
        try host.files.setSource("// half\n")
        host.restart()
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: "add a tip key"))
        #expect(try host.source() == original)
        #expect(await host.open())
        try host.expectAgreement()
        #expect(host.offered == ["add a tip key"] && host.session.phase == .idle)
        #expect(!host.hasCandidate)
    }

    /// The first version had drawn, which says nothing about this one.
    @Test func aDeathAsTheRepairedVersionStartsUndoesIt() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        host.guests[2] = .diesInTheCheck
        #expect(await host.swap(to: "new", edit: edit) == .needsRepair(.crashed))
        try repaired(host, edit)
        try host.disk.recordSwap(to: host.files.files.makeApp(build: Host.builds["one"]!), summary: "")
        #expect(host.disk.journal.read()?.didDraw == false)
        try host.installBuild("one")
        host.restart()
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: "add a tip key"))
        #expect(host.installed == "old")
        #expect(try host.source() == original)
        #expect(await host.open())
        try host.expectAgreement()
    }

    /// A version that is checked again after the app died belongs to no edit, so nothing asks for a repair.
    @Test func aDeathInItsCheckChecksItAgainButNeverRepairsIt() async throws {
        let host = try Host()
        let edit = try await needingRepair(host)
        try repaired(host, edit)
        try host.disk.recordSwap(to: host.files.files.makeApp(build: Host.builds["one"]!), summary: "")
        try host.installBuild("one")
        try host.disk.journal.markProving()
        host.restart()
        host.guests = [1: .crashes]
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(await host.open())
        #expect(host.installed == "old" && host.session.phase == .idle && host.offered == ["add a tip key"])
        try host.expectAgreement()
    }

    @Test func theJournalAllowsOneRepairOnly() async throws {
        let host = try Host()
        _ = try await needingRepair(host)
        #expect(throws: (any Error).self) { try host.disk.journal.beginRepair() }
        #expect(host.phase == .editing)
    }
}
