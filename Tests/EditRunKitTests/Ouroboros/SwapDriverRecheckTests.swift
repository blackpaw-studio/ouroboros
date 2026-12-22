// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// A version whose app went down during its check is checked once more. If that takes the app down too, it is undone.
@MainActor @Suite struct SwapDriverRecheckTests {
    typealias Host = SwapTestHost

    /// Opens the app after its last process ended, up to the point where the version is being checked again.
    private func checkAgain(_ host: Host, _ location: SourceLocation = #_sourceLocation) async {
        host.checksRun = false
        host.log = []
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil), sourceLocation: location)
        let driver = host.driver!
        Task { await driver.open() }
        await host.wait(location) { host.driver.state.isChecking }
        await host.idle()
        #expect(host.launches.count == 1, sourceLocation: location)
    }

    // MARK: An edit

    @Test func aVersionThatTakesTheAppDownTwiceIsUndoneAndItsPromptOffered() async throws {
        let host = try Host()
        try host.dieInTheCheck()
        var counted: Int?
        host.whileLaunching = { [unowned host] _ in counted = host.disk.journal.read()?.recheckCount }
        await checkAgain(host)
        #expect(counted == 1, "it is counted before it is launched")

        host.restart()
        host.checksRun = true
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: "add a tip key"))
        #expect(await host.open())
        #expect(host.launches.last == "launch old(none)" && host.offered == ["add a tip key"])
        try host.expectAgreement()
    }

    /// The app died in the first check and the version in the second. The request is offered, with what happened.
    @Test func aVersionThatStopsInItsSecondCheckSaysSo() async throws {
        let host = try Host()
        try host.dieInTheCheck()
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        host.guests[1] = .diesInTheCheck
        #expect(await host.open())
        #expect(host.offered == ["add a tip key"] && host.driver.recoveryNotice == .stoppedInCheck && host.current == 0)
        try host.expectAgreement()
    }

    /// Nobody asked for an edit then, so there is none to speak of.
    @Test func aGoBackThatStopsInItsSecondCheckSaysNothingOfAChange() async throws {
        let host = try Host(versions: 3)
        try host.disk.journal.beginGoingBack(to: 0)
        try host.disk.goBack()
        try host.disk.journal.markProving()
        host.restart()
        _ = await host.driver.recoverAtBoot()
        host.guests[1] = .diesInTheCheck
        #expect(await host.open())
        #expect(host.current == 2 && host.driver.recoveryNotice == nil)
    }

    /// However often the app was left or quit in between.
    @Test func leavingTheAppDoesntUseUpTheSecondCheck() async throws {
        let host = try Host()
        try host.dieInTheCheck()
        for away in [true, true, false, true] {
            host.restart(away: away)
            await checkAgain(host)
        }
        host.restart()
        guard case .ready(let prompt?) = await host.driver.recoverAtBoot() else { Issue.record("it is checked for ever"); return }
        #expect(prompt == "add a tip key" && host.installed == "old")
    }

    /// The cover couldn't go up, or the guest was lost while the app was away. Neither is the app going down again.
    @Test func openingItAgainInTheSameProcessIsntCounted() async throws {
        let host = try Host()
        try host.dieInTheCheck()
        _ = await host.driver.recoverAtBoot()
        host.coverCommits = false
        #expect(await host.open() == false)
        host.coverCommits = true
        host.guests[1] = .crashes
        host.whileLaunching = { [unowned host] in if $0 == 1 { host.isActive = false; host.isActive = true } }
        #expect(await host.open())
        #expect(host.launches.count == 2 && host.current == 1)
        try host.expectAgreement()
    }

    // MARK: Everything else that is checked

    @Test func aGoBackThatTakesTheAppDownTwiceIsUndoneToo() async throws {
        let host = try Host(versions: 3)
        try host.disk.journal.beginGoingBack(to: 0)
        try host.disk.goBack()
        try host.disk.journal.markProving()
        host.restart()
        await checkAgain(host)
        try host.files.setTape("1+1, 2+2")
        host.restart()
        host.checksRun = true
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(await host.open())
        #expect(host.launches.last == "launch two(none)" && host.current == 2)
        #expect(try host.files.tape() == "1+1, 2+2")
        try host.expectAgreement()
    }

    /// The current version won't start on its data, and the copy from before takes the app down. Trying that again whenever it
    /// doesn't start would go on for ever, so it goes back one version instead.
    @Test(arguments: [true, false])
    func otherDataThatTakesTheAppDownIsNeverTriedAgain(hadDrawn: Bool) async throws {
        let host = try Host(versions: 3)
        try host.disk.journal.beginGoingBack(to: 0)
        try host.disk.goBack()
        try host.files.setTape("bad")
        host.restart()
        _ = await host.driver.recoverAtBoot()   // undone: version 2 is back, on the bad data
        #expect(try host.disk.giveCurrentItsData() && host.files.tape() == "1+1")
        if hadDrawn {
            try host.disk.journal.markProving()
            host.restart()
            await checkAgain(host)
        }
        host.restart()
        host.checksRun = true
        host.log = []
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(try host.files.tape() == "bad")
        host.guests = [1: .crashes, 2: .crashes]
        #expect(await host.open())
        #expect(host.launches == ["launch two(none)", "launch two(none)", "launch one(swapping)"] && host.current == 1)
        let replaced = host.files.store.replacedData
        let copies = replaced.stamps().map { stamp in
            replaced.data(stamp).flatMap { textOnDisk($0.appendingPathComponent("Documents/tape.json")) }
        }
        #expect(copies.contains("1+1"), "that copy is kept all the same")
        try host.expectAgreement()
    }

    @Test func whatWasOpenedAnywayIsCheckedOnceMore() async throws {
        let host = try Host()
        host.rebuildFails = true
        try host.dieInTheCheck { try host.files.garbleJournal(); try host.loseStoredApp() }
        _ = await host.driver.recoverAtBoot()
        try host.disk.journal.beginOpeningAnyway()
        try host.disk.journal.markProving()
        host.restart()
        await checkAgain(host)
        #expect(host.current == 0, "nothing is saved until it has run for long enough")

        host.restart()
        guard case .failed = await host.driver.recoverAtBoot() else { Issue.record("it recovered"); return }
        #expect(host.driver.canOpenAnyway && host.current == 0)
        host.checksRun = true
        #expect(await host.openAnyway(), "whoever asks for it gets it")
        #expect(host.current == 1 && host.installed == "new")
        try host.expectAgreement()
    }
}
