// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// Going to a saved version, and what happens to the data.
@MainActor @Suite struct SwapDriverGoBackTests {
    typealias Host = SwapTestHost
    private static let chosen = Data("version 0".utf8)

    /// Versions 0 to 2, with 2 open.
    private func open(_ versions: Int = 3) async throws -> Host {
        let host = try Host(versions: versions)
        #expect(await host.open())
        host.log = []; host.screens = []
        return host
    }

    // MARK: With the data as it is

    @Test func goingBackSwitchesBehindTheChosenPictureAndKeepsTheData() async throws {
        let host = try await open()
        #expect(await host.go(to: 0, picture: Self.chosen) == .swapped)
        #expect(host.log == ["capture", "cover", "stop", "launch old(swapping)"], "nothing stops before the cover is up, and nothing is built")
        #expect(host.screens == [.shield, .opaque(.still(Self.chosen)), .guest])
        #expect(host.current == 0 && host.installed == "old" && host.session == EditSession())
        #expect(try host.source() == "source 0" && host.files.tape() == "1+1")
        try host.expectAgreement()
        #expect(host.files.store.usable().count == 3, "the later versions stay")

        #expect(await host.go(to: 2) == .swapped, "and forward again")
        #expect(host.current == 2 && host.installed == "two")
        try host.expectAgreement()
    }

    @Test func itIsCheckedLikeANewVersion() async throws {
        let host = try await open()
        host.checksRun = false
        let going = Task { await host.driver.go(to: 0) }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        #expect(host.phase == .proving && host.current == 2 && host.driver.state.activity == .checking)
        await host.pass(SwapCover.Deadline.check.duration)
        #expect(await host.value(of: going) == .swapped && host.current == 0)
    }

    @Test func theVersionThatIsOpenNeedsNoSwitch() async throws {
        let host = try await open()
        #expect(await host.go(to: 2) == .swapped)
        #expect(host.log.isEmpty && !host.files.isJournalOnDisk)
    }

    // MARK: With its own data

    @Test func aVersionThatFailsOnTheCurrentDataGetsItsOwnOnce() async throws {
        let host = try await open()
        try host.giveOwnData("own", to: 0)
        host.guests[2] = .crashes
        #expect(await host.go(to: 0) == .swapped)
        #expect(host.tapes == ["1+1", "1+1", "own"], "the current data first")
        #expect(try host.files.tape() == "own" && host.current == 0)
        try host.expectAgreement()
        let replaced = host.files.store.replacedData
        #expect(text(replaced.latest(usedBy: 2).flatMap(replaced.data)) == "1+1", "what it replaced is kept")
        #expect(text(host.files.store.data(for: .version(0))) == "own")
        #expect(host.driver.recoveryNotice == .usingEarlierData)
    }

    /// Both tries change the data before they crash.
    @Test(arguments: [Host.Guest.crashes, .hangs])
    func ifBothFailTheCurrentDataIsBackBeforeTheEarlierVersionLaunches(guest: Host.Guest) async throws {
        let host = try await open()
        try host.giveOwnData("own", to: 0)
        host.guests = [2: guest, 3: guest]
        host.deadlinesRun = guest == .hangs
        host.whileLaunching = { [unowned host] in if $0 == 2 || $0 == 3 { try? host.files.setTape("ruined") } }
        guard case .failed = await host.go(to: 0) else { Issue.record("it went"); return }

        #expect(host.launches == ["launch old(swapping)", "launch old(swapping)", "launch two(none)"], "never a third time")
        #expect(host.tapes == ["1+1", "1+1", "own", "1+1"])
        #expect(host.driver.state.screen == .guest && host.current == 2)
        #expect(try host.source() == "source 2" && host.files.tape() == "1+1")
        try host.expectAgreement()
    }

    /// It opened, so the data isn't what is wrong with it, and somebody may have typed since.
    @Test func afterItHasDrawnACrashUndoesItWithTheDataAsItIs() async throws {
        let host = try await open()
        try host.giveOwnData("own", to: 0)
        host.guests[2] = .diesInTheCheck
        host.whileLaunching = { [unowned host] in if $0 == 2 { try? host.files.setTape("1+1, 2+2") } }
        guard case .failed = await host.go(to: 0) else { Issue.record("it went"); return }
        #expect(host.launches == ["launch old(swapping)", "launch two(none)"])
        #expect(host.tapes.last == "1+1, 2+2" && host.current == 2)
        #expect(try host.files.tape() == "1+1, 2+2" && host.driver.recoveryNotice == nil)
        try host.expectAgreement()
    }

    @Test func aVersionWithNoOtherDataIsTriedOnce() async throws {
        for own in [nil, "1+1"] {
            let host = try await open()
            if let own { try host.giveOwnData(own, to: 0) }
            host.guests[2] = .crashes
            guard case .failed = await host.go(to: 0) else { Issue.record("it went"); return }
            #expect(host.launches.count == 2, "the same data again can't help")
            #expect(host.current == 2 && host.installed == "two")
        }
    }

    /// The newest data it is known to have worked with, not the older copy from its first launch.
    @Test func itsOwnDataIsTheNewestCopyItWorkedWith() async throws {
        let host = try await open()
        try host.giveOwnData("first launch", to: 2)
        try host.files.setTape("latest of 2")
        #expect(await host.go(to: 0) == .swapped)
        try host.files.setTape("ruined by 0")
        host.guests[3] = .crashes
        #expect(await host.go(to: 2) == .swapped)
        #expect(try host.files.tape() == "latest of 2")
    }

    @Test func aSigningFailureOrLeavingTheAppCausesNoDataRetry() async throws {
        for away in [false, true] {
            let host = try await open()
            try host.giveOwnData("own", to: 0)
            host.guests = away ? [2: .crashes, 3: .crashes] : [2: .failsToStart]
            host.whileLaunching = { [unowned host] in if away, $0 < 4 { host.isActive = false; host.isActive = true } }
            guard case .failed = await host.go(to: 0) else { Issue.record("it went"); return }
            #expect(!host.tapes.contains("own") && host.current == 2 && host.driver.state.screen == .guest)
            try host.expectAgreement()
        }
    }

    // MARK: When it isn't possible

    @Test func goingBackWaitsForTheEdit() async throws {
        let host = try await open()
        _ = host.apply(.submit("add a tip key"))
        guard case .notStarted = await host.go(to: 0) else { Issue.record("it went"); return }
        try host.disk.journal.begin(prompt: "add a tip key")
        guard case .notStarted = await host.go(to: 0) else { Issue.record("it went"); return }
        #expect(host.log.isEmpty && host.phase == .editing && host.session.phase == .writing)
    }

    @Test func aVersionThatIsGoneOrDamagedLeavesTheCalculatorRunning() async throws {
        let host = try await open()
        try host.loseStoredApp()
        for number in [0, 7] {
            guard case .notStarted = await host.go(to: number) else { Issue.record("it went"); return }
            #expect(host.launches.isEmpty && !host.log.contains("stop") && host.driver.state.screen == .guest)
            #expect(host.current == 2 && !host.files.isJournalOnDisk)
        }
    }

    @Test func aGuestThatWontStopKeepsRunning() async throws {
        let host = try await open()
        host.stops = false
        guard case .notStarted = await host.go(to: 0) else { Issue.record("it went"); return }
        #expect(host.launches.isEmpty && host.driver.state.screen == .guest && host.current == 2)
        try host.expectAgreement()
    }

    @Test func aFailedInstallPutsTheRunningVersionBack() async throws {
        let host = try await open()
        var io = VersionStoreIO.live
        io.copyTree = { _, _, _ in throw Host.Boom() }
        host.start(storeIO: io)
        #expect(await host.open())
        guard case .failed = await host.go(to: 0) else { Issue.record("it went"); return }
        #expect(host.driver.state.screen == .guest && host.current == 2)
        try host.expectAgreement()
    }

    /// It runs and has passed its check. Only the store can't be written, so there is nothing to undo.
    @Test func aVersionThatCantBeSavedIsUnsavedUntilARetrySavesIt() async throws {
        let host = try await open(), isFull = Switch(false)
        var io = VersionStoreIO.live
        io.write = { data, url in
            if isFull.isOn, url.lastPathComponent == "state.json" { throw Host.Boom() }
            try VersionStoreIO.live.write(data, url)
        }
        host.start(storeIO: io)
        #expect(await host.open() && !host.driver.isUnsaved)
        isFull.isOn = true
        _ = await host.go(to: 0)
        #expect(host.driver.state.screen == .guest && host.driver.isUnsaved && host.current == 2)
        isFull.isOn = false
        #expect(await host.open() && !host.driver.isUnsaved && host.current == 0)
        try host.expectAgreement()
    }

    /// Here something is still to be undone, so it isn't called that.
    @Test func aRestoreThatIsStillDueIsNotCalledUnsaved() async throws {
        let host = try await open(), isFull = Switch(false)
        var io = EditJournalIO.live
        io.write = { if isFull.isOn { throw Host.Boom() }; try EditJournalIO.live.write($0, $1) }
        io.remove = { if isFull.isOn { throw Host.Boom() }; try EditJournalIO.live.remove($0) }
        host.start(journalIO: io)
        #expect(await host.open())
        host.guests[2] = .drawsThenWaits
        let going = Task { await host.driver.go(to: 0) }
        await host.wait { host.launches.last == "launch old(swapping)" }
        isFull.isOn = true
        host.events[2]?(.ended(reason: "couldn't be signed"))
        _ = await host.value(of: going)
        #expect(host.driver.isRecoveryPending && !host.driver.isUnsaved)
    }

    /// The note under the ring says why, as the host screen does: without the error's own text.
    @Test func anUndoThatFailsDuringACheckIsToldInPlainWords() async throws {
        let host = try await open(), isFull = Switch(false)
        var io = EditJournalIO.live
        io.write = { if isFull.isOn { throw Host.Boom() }; try EditJournalIO.live.write($0, $1) }
        io.remove = { if isFull.isOn { throw Host.Boom() }; try EditJournalIO.live.remove($0) }
        host.start(journalIO: io)
        #expect(await host.open())
        let before = try #require(host.current)
        host.checksRun = false
        let going = Task { await host.driver.go(to: 0) }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        isFull.isOn = true
        guard case .notStarted(let reason)? = await host.value(of: Task { await host.driver.go(to: before) }) else { Issue.record("it was undone"); return }
        _ = await host.value(of: going)
        #expect(reason.contains("Boom") && host.driver.state.screen == .host(.recoveryFailed(reason)), "\(reason)")
        #expect(GoBackRule.note(for: reason) == PlainReason.words(for: reason))
    }

    @Test func aRefusalIsToldAsItIs() {
        for reason in [SwapDriver<String>.coverFailed, SwapDriver<String>.editRunning, SwapDriver<String>.recoveryDue, "Version 3 couldn't be opened."] {
            #expect(GoBackRule.note(for: reason) == reason)
        }
    }

    @Test func itWaitsForASheetToClose() async throws {
        let host = try await open()
        host.canCover = false
        let going = Task { await host.driver.go(to: 0) }
        await host.idle()
        #expect(host.log.isEmpty)
        host.canCover = true
        #expect(await host.value(of: going) == .swapped)
    }

    /// The version that is open ended and couldn't be opened again.
    @Test func itWorksFromTheHostScreen() async throws {
        let host = try await open()
        host.guests[2] = .failsToStart
        host.events[1]?(.crashed)
        await host.wait { host.driver.state.screen == .host(.didNotStart) }
        host.log = []
        #expect(await host.go(to: 0, picture: Self.chosen) == .swapped)
        #expect(host.log == ["cover", "launch old(swapping)"] && host.current == 0)
        try host.expectAgreement()
    }

    // MARK: During a new version's check

    private func checkingAnEdit() async throws -> (Host, Task<SwapResult, Never>) {
        let host = try Host(versions: 3)
        let edit = try await host.readyToSwap()
        host.checksRun = false
        let swap = Task { await host.driver.swap(to: "new", edit: edit) }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        return (host, swap)
    }

    @Test func duringTheCheckItUndoesTheNewVersion() async throws {
        let (host, swap) = try await checkingAnEdit()
        #expect(await host.go(to: 2) == .swapped)
        #expect(await host.value(of: swap) == .undone)
        #expect(host.launches == ["launch new(swapping)", "launch two(none)"])
        #expect(host.session.phase == .idle && host.offered.isEmpty && host.kept.text == nil, "it was the person's choice, so nothing is offered")
        #expect(try host.source() == "source 2" && host.current == 2)
        try host.expectAgreement()
    }

    @Test func duringTheCheckAnEarlierVersionIsOpenedWithNothingInBetween() async throws {
        let (host, swap) = try await checkingAnEdit()
        host.checksRun = true
        #expect(await host.go(to: 0, picture: Self.chosen) == .swapped)
        #expect(await host.value(of: swap) == .undone)
        #expect(host.launches == ["launch new(swapping)", "launch old(swapping)"])
        #expect(host.screens.suffix(2) == [.opaque(.still(Self.chosen)), .guest])
        #expect(host.current == 0 && host.session.phase == .idle)
        try host.expectAgreement()
    }

    @Test func choosingTheVersionBeingCheckedChangesNothing() async throws {
        let (host, swap) = try await checkingAnEdit()
        #expect(await host.go(to: 3) == .swapped)
        #expect(host.driver.state.isChecking && host.launches.count == 1)
        await host.pass(SwapCover.Deadline.check.duration)
        #expect(await host.value(of: swap) == .swapped && host.current == 3)
    }

    @Test func ifTheCoverFailsTheNewVersionGoesOnBeingChecked() async throws {
        let (host, swap) = try await checkingAnEdit()
        host.coverCommits = false
        let going = Task { await host.driver.go(to: 2) }
        await host.wait { host.log.suffix(1).contains("cover") }
        await host.idle()
        #expect(host.driver.state.isChecking && !host.log.contains("stop"))
        await host.pass(SwapCover.Deadline.check.duration)
        guard case .notStarted? = await host.value(of: going) else { Issue.record("it went"); return }
        #expect(await host.value(of: swap) == .swapped && host.current == 3)
    }

    private func text(_ data: URL?) -> String? { data.flatMap { textOnDisk($0.appendingPathComponent("Documents/tape.json")) } }
}
