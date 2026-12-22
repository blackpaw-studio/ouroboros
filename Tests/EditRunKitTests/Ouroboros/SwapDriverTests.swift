// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

@MainActor @Suite struct SwapDriverTests {
    typealias Host = SwapTestHost

    // MARK: A swap

    @Test func aGoodSwapCoversSavesThenLaunchesAndMakesTheNewVersionCurrent() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        #expect(await host.swap(to: "new", edit: edit, summary: "Added a key.") == .swapped)

        #expect(host.log == ["capture", "cover", "launch new(swapping)"])
        #expect(host.screens == [.shield, .opaque(.still(Data("picture".utf8))), .guest])
        #expect(host.session.phase == .idle && host.current == 1 && !host.hasCandidate)
        try host.expectAgreement()
        let record = try #require(host.files.store.record(for: .version(1)))
        #expect(record.prompt == "add a tip key" && record.summary == "Added a key." && record.parent == 0 && record.buildNumber == 14)
    }

    @Test func aBlankPictureIsTriedOnceMoreThenAPlaceholderCovers() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.pictures = [nil, nil]
        #expect(await host.swap(to: "new", edit: edit) == .swapped)
        #expect(host.log.filter { $0 == "capture" }.count == 2)
        #expect(host.screens == [.shield, .opaque(.placeholder), .guest])
    }

    // MARK: The old guest keeps running

    @Test(arguments: ["cover", "save", "journal"])
    func aFailureBeforeTheLaunchLeavesTheOldGuestRunningAndRestoresTheSource(step: String) async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        switch step {
        case "cover": host.coverCommits = false
        default:
            // Only the write fails: what is there can still be read and removed afterwards.
            var storeIO = VersionStoreIO.live, journalIO = EditJournalIO.live
            if step == "save" { storeIO.copyTree = { _, _, _ in throw Host.Boom() } } else { journalIO.write = { _, _ in throw Host.Boom() } }
            let session = host.session
            host.start(storeIO: storeIO, journalIO: journalIO)
            #expect(await host.open())
            host.session = session
            host.log = []
        }

        guard case .notStarted = await host.swap(to: "new", edit: edit) else { Issue.record("it swapped"); return }

        #expect(!host.log.contains { $0.hasPrefix("launch") || $0 == "stop" }, "\(host.log)")
        #expect(host.driver.state.screen == .guest && host.installed == "old" && host.current == 0)
        #expect(try host.source() == original)
        try host.expectAgreement()
        #expect(!host.hasCandidate)
        guard case .failed(.couldNotSwap) = host.session.phase else { Issue.record("\(host.session.phase)"); return }
    }

    @Test func cancelWhileThePictureIsTakenKeepsTheOldGuest() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.whileCapturing = { [unowned host] in _ = host.apply(.cancel) }
        #expect(await host.swap(to: "new", edit: edit) == .cancelled)
        #expect(!host.log.contains { $0.hasPrefix("launch") } && !host.hasCandidate)
        #expect(host.driver.state.screen == .guest)
        // The cancel's own effect is the owner's to run.
        await host.driver.restoreSource(edit)
        #expect(host.session.phase == .idle && host.phase == nil)
    }

    // MARK: A failed new version

    /// One that may be repaired is in `SwapDriverRepairTests`.
    @Test func aNewVersionThatFailsBringsBackThePreviousBuildAndTheSource() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        host.guests[2] = .isKilled

        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("it swapped"); return }

        #expect(host.log == ["capture", "cover", "launch new(swapping)", "stop", "launch old(none)"])
        #expect(!host.screens.dropLast().contains(.guest), "nothing was uncovered in between")
        #expect(host.driver.state.screen == .guest)
        #expect(try host.source() == original && host.current == 0)
        try host.expectAgreement()
        #expect(host.session.phase == .failed(.swapFailed) && host.offered.isEmpty, "the session offers Retry itself")
    }

    @Test func aLostStoredAppIsRebuiltFromTheRestoredSource() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        try host.loseStoredApp()
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.log.suffix(4) == ["launch new(swapping)", "stop", "rebuild", "launch rebuilt(none)"])
        #expect(host.driver.state.screen == .guest)
    }

    @Test func ifThePreviousVersionFailsTooTheHostScreenOffersRelaunch() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests = [2: .crashes, 3: .crashes, 4: .crashes]
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.driver.state.screen == .host(.didNotStart))
        #expect(host.session.phase == .failed(.swapFailed), "a new prompt is possible")
        #expect(await host.open())
    }

    /// Its files and data would be replaced under it.
    @Test func aFailedGuestThatWontExitIsNotReinstalledOverAndRelaunchFinishesTheRestore() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        host.guests[2] = .hangs
        host.deadlinesRun = true
        host.stops = false
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.installed == "new")
        guard case .host(.recoveryFailed) = host.driver.state.screen else { Issue.record("\(host.driver.state.screen)"); return }
        #expect(host.phase == .swapping && host.driver.isRecoveryPending && host.session.canRetry)

        host.stops = true
        host.deadlinesRun = false
        #expect(await host.open())
        #expect(host.installed == "old" && host.phase == nil && !host.driver.isRecoveryPending)
        #expect(try host.source() == original)
        #expect(host.session.phase == .failed(.swapFailed))
    }

    @Test func retryFromThePillAlsoBringsTheCalculatorBack() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        try host.loseStoredApp()
        host.rebuildFails = true
        _ = await host.swap(to: "new", edit: edit)
        guard case .host(.recoveryFailed) = host.driver.state.screen else { Issue.record("not the host screen"); return }

        host.rebuildFails = false
        #expect(host.apply(.retry) == [.restoreSource(edit)])
        await host.driver.restoreSource(edit)
        #expect(host.driver.state.screen == .guest && host.installed == "rebuilt")
        try host.expectAgreement()
    }

    // MARK: Late events and later exits

    @Test func lateEventsFromAnEarlierLaunchChangeNothing() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        _ = await host.swap(to: "new", edit: edit)
        let state = host.driver.state
        for event in [SwapLaunchEvent.drawn, .started, .ended(reason: "replaced")] { host.events[1]?(event) }
        #expect(host.driver.state == state)

        host.events[2]?(.crashed)
        #expect(host.driver.state.live == nil, "its own launch's end counts")
        await host.settle()
    }

    /// Leaving the app mid-swap must not count as 15 s without drawing.
    @Test func deadlinesOnlyRunWhileTheAppIsActive() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .drawsThenWaits
        host.deadlinesRun = true
        host.whileLaunching = { [unowned host] _ in host.isActive = false }
        let swap = Task { await host.driver.swap(to: "new", edit: edit) }
        await host.wait { host.events[2] != nil }
        for _ in 0..<500 { await Task.yield() }
        #expect(host.driver.state.screen != .guest && !host.log.contains("stop"))
        host.isActive = true
        host.events[2]?(.drawn)
        #expect(await host.value(of: swap) == .swapped)
    }

    /// iOS refuses to start a guest from the background.
    @Test func nothingIsLaunchedUntilTheAppIsActive() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.whileCapturing = { [unowned host] in host.isActive = false }
        let swap = Task { await host.driver.swap(to: "new", edit: edit) }
        await host.wait { host.phase == .swapping }
        await host.idle()
        #expect(!host.log.contains { $0.hasPrefix("launch") } && host.driver.state.screen != .guest)

        host.isActive = true
        #expect(await host.value(of: swap) == .swapped)
    }

    // MARK: A screen over the calculator

    /// Settings is open when the build finishes: the swap waits for it, however long that takes.
    @Test func aSwapWaitsUntilTheCoverCanFillTheWindow() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.canCover = false
        let swap = Task { await host.driver.swap(to: "new", edit: edit) }
        await host.idle()
        #expect(host.log.isEmpty && host.screens.isEmpty && host.driver.state.screen == .guest, "the old version is untouched")
        #expect(host.session.canCancel)

        host.canCover = true
        #expect(await host.value(of: swap) == .swapped)
    }

    /// The gate times a swap from here: waiting for a sheet to close or the app to come back is not the swap's time.
    @Test func aSwapStartsOnceNothingIsInItsWayAndAgainIfItWasBlocked() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.canCover = false
        let swap = Task { await host.driver.swap(to: "new", edit: edit) }
        await host.idle()
        #expect(host.starts == 0)

        host.whileCapturing = { [unowned host] in host.canCover = false; host.coverCommits = false }   // a screen opens as the cover goes up
        host.canCover = true
        await host.idle()
        #expect(host.starts == 1)

        host.whileCapturing = {}; host.coverCommits = true; host.canCover = true
        #expect(await host.value(of: swap) == .swapped)
        #expect(host.starts == 2)
    }

    @Test func cancelWhileWaitingForTheScreenToCloseEndsTheSwapAtOnce() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        host.canCover = false
        let swap = Task { await host.driver.swap(to: "new", edit: edit) }
        await host.idle()
        #expect(host.apply(.cancel) == [.restoreSource(edit)])
        await host.driver.restoreSource(edit)
        host.canCover = true

        #expect(await host.value(of: swap) == .cancelled)
        #expect(host.log.isEmpty && host.screens.isEmpty, "nothing was covered: \(host.log)")
        #expect(host.session.phase == .idle && host.phase == nil)
        #expect(try host.source() == original)
    }

    /// The screen opened just after the swap was asked for, so the cover couldn't be put up.
    @Test func aScreenOpenedAsTheCoverGoesUpMakesTheSwapWaitNotFail() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.whileCapturing = { [unowned host] in host.canCover = false; host.coverCommits = false }
        let swap = Task { await host.driver.swap(to: "new", edit: edit) }
        await host.wait { host.log.contains("cover") }
        await host.idle()
        #expect(host.driver.state.screen == .guest && host.session.phase == .readyToSwap)

        host.whileCapturing = {}
        host.coverCommits = true
        host.canCover = true
        #expect(await host.value(of: swap) == .swapped)
    }

    // MARK: Leaving the app mid-swap

    /// iOS may refuse or kill a guest whose host isn't in front. That says nothing about the build.
    @Test(arguments: [Host.Guest.crashes, .hangs])
    func aGuestLostWhileTheAppWasLeftIsLaunchedOnceMoreBehindTheCover(guest: Host.Guest) async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = guest
        host.deadlinesRun = guest == .hangs
        host.whileLaunching = { [unowned host] attempt in
            guard attempt == 2 else { host.deadlinesRun = false; return }
            host.isActive = false
            Task { await host.idle(); host.isActive = true }
        }
        #expect(await host.swap(to: "new", edit: edit) == .swapped)
        #expect(host.log == ["capture", "cover", "launch new(swapping)", "launch new(swapping)"])
        #expect(!host.screens.dropLast().contains(.guest))
        #expect(host.installed == "new" && host.session.phase == .idle && host.phase == nil)
    }

    @Test func aSecondLossGoesBackToThePreviousBuild() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        host.guests = [2: .crashes, 3: .crashes]
        host.whileLaunching = { [unowned host] _ in host.isActive = false; host.isActive = true }
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("it swapped"); return }
        #expect(host.log.filter { $0.hasPrefix("launch") } == ["launch new(swapping)", "launch new(swapping)", "launch old(none)"])
        #expect(try host.source() == original)
        #expect(host.driver.state.screen == .guest)
        guard case .failed(.couldNotSwap) = host.session.phase else { Issue.record("blamed: \(host.session.phase)"); return }
    }

    // MARK: Relaunch and a restore that is still due

    /// The session has moved on from the restore that failed, so `retry` would start the edit again with no agent.
    @Test func relaunchNeverStartsANewEdit() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        try host.loseStoredApp()
        host.rebuildFails = true
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.driver.isRecoveryPending)
        _ = host.apply(.retry)
        _ = host.apply(.restored(edit))
        #expect(host.session.phase == .failed(.swapFailed))

        host.rebuildFails = false
        #expect(await host.open())
        #expect(host.session.phase == .failed(.swapFailed) && host.session.editID == edit)
        #expect(host.installed == "rebuilt" && host.phase == nil && !host.driver.isRecoveryPending)
    }

    @Test func aRelaunchWhoseRestoreFailsSaysWhy() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .hangs
        host.deadlinesRun = true
        host.stops = false
        _ = await host.swap(to: "new", edit: edit)
        let first = host.driver.state.screen

        host.stops = true
        try host.loseStoredApp()
        host.rebuildFails = true
        #expect(await host.open() == false)
        guard case .host(.recoveryFailed(let reason)) = host.driver.state.screen else { Issue.record("no reason"); return }
        #expect(host.driver.state.screen != first && reason.hasPrefix("The previous version couldn't be put back"))
    }

    // MARK: A journal that can't be read

    /// Whether the swap had begun is unknown, so the source and the app both come back from the store.
    @Test(arguments: ["old", "new"])
    func aCorruptJournalAtBootRecoversFromTheStoreWithNoRebuild(installed: String) async throws {
        let host = try Host()
        let original = try host.source()
        _ = try await host.readyToSwap()
        try host.installBuild(installed)
        try host.files.garbleJournal()
        host.start()
        host.log = []
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(host.log.isEmpty, "nothing is compiled: \(host.log)")
        #expect(host.driver.recoveryNotice == .requestLost)
        #expect(try host.source() == original && host.installed == "old")
        try host.expectAgreement()
        #expect(await host.open())
    }

    /// What is running is the version from before the edit. It must not be stopped with nothing over it.
    @Test func aCorruptJournalWhileTheOldVersionRunsLeavesItRunning() async throws {
        let host = try Host()
        let original = try host.source()
        let edit = try await host.readyToSwap()
        try host.files.garbleJournal()
        _ = host.apply(.cancel)
        await host.driver.restoreSource(edit)
        #expect(host.log.isEmpty && host.driver.state.screen == .guest)
        #expect(try host.source() == original)
        #expect(host.session.phase == .idle)
        try host.expectAgreement()
    }

    // MARK: The fallback build

    @Test func aFallbackBuildThatNeverReturnsEndsOnTheHostScreenAndIsNeverInstalled() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        try host.loseStoredApp()
        host.rebuildHangs = true
        host.deadlinesRun = true
        let swap = Task { await host.driver.swap(to: "new", edit: edit) }
        await host.wait { host.log.contains("rebuild") }
        #expect(host.driver.isRebuilding)
        _ = await host.value(of: swap)
        guard case .host(.recoveryFailed) = host.driver.state.screen else { Issue.record("\(host.driver.state.screen)"); return }
        #expect(!host.driver.isRebuilding && host.phase == .swapping)

        host.rebuildHangs = false
        await host.idle()
        #expect(host.installed == "new" && host.current == 0, "it finished after the driver gave up on it")
        #expect(await host.open())
        #expect(host.installed == "rebuilt" && host.phase == nil)
    }

    // MARK: Dying part-way

    /// The host dies at each point of a swap. The next boot opens the old version with the old source.
    @Test(arguments: ["before the save", "after the save", "after the mark", "after the install", "during the reinstall"])
    func dyingBeforeTheNewVersionDrawsGoesBackAtTheNextBoot(point: String) async throws {
        let host = try Host()
        let original = try host.source()
        _ = try await host.readyToSwap()
        let app = try host.files.files.makeApp(build: 14)
        if point == "after the save" { try host.files.store.saveCandidate(host.files.files.draft(build: 14, parent: 0)) }
        if point.hasPrefix("after the mark") || point.hasSuffix("install") { try host.disk.recordSwap(to: app, summary: "") }
        if point == "after the install" { try host.installBuild("new") }
        if point == "during the reinstall" { try FileManager.default.removeItem(at: host.files.installedApp) }

        host.start()
        host.log = []
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: "add a tip key"))
        #expect(host.offered == ["add a tip key"])
        #expect(await host.open())

        #expect(host.installed == "old" && host.current == 0)
        #expect(try host.source() == original)
        try host.expectAgreement()
        #expect(host.log == ["cover", "launch old(none)"])
        #expect(!host.hasCandidate, "it has drawn, so the failed version can go")
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
    }

    /// The first version undid an edit that had drawn when the app died before the journal was cleared.
    @Test(arguments: ["after it drew", "after promote, before the journal clears"])
    func dyingAfterTheNewVersionDrewKeepsIt(point: String) async throws {
        let host = try Host()
        _ = try await host.readyToSwap()
        try host.disk.recordSwap(to: host.files.files.makeApp(build: 14), summary: "")
        try host.installBuild("new")
        if point == "after it drew" { try host.disk.journal.markProving() } else { try host.files.store.promote(as: 1) }

        host.start()
        host.log = []
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(await host.open())
        #expect(host.installed == "new" && host.current == 1 && host.offered.isEmpty)
        #expect(host.log == ["cover", point == "after it drew" ? "launch new(proving)" : "launch new(none)"])
        try host.expectAgreement()
    }

    /// The journal holds the only other copy, so a kill right after it goes would lose the request.
    @Test(arguments: ["interrupted", "swap failed", "at launch"])
    func thePromptIsOnDiskBeforeTheJournalGoes(when: String) async throws {
        let host = try Host(), kept = host.kept, seen = KeptPrompt()
        var io = EditJournalIO.live
        io.remove = { seen.text = kept.text; try EditJournalIO.live.remove($0) }
        host.start(journalIO: io)
        switch when {
        case "swap failed":
            let edit = try await host.readyToSwap()
            host.guests[2] = .isKilled
            _ = await host.swap(to: "new", edit: edit)
            #expect(host.session.phase == .failed(.swapFailed) && kept.text == nil, "this failure is on screen, so nothing is offered later")
        case "interrupted":
            #expect(await host.open())
            _ = host.apply(.submit("add a tip key"))
            try host.disk.journal.begin(prompt: "add a tip key")
            let edit = host.session.editID
            #expect(host.apply(.agentEnded(edit, .cancelled, sourceChanged: false)) == [.restoreSource(edit)])
            await host.driver.restoreSource(edit)
            #expect(host.session.phase == .failed(.interrupted) && kept.text == "add a tip key")
        default:
            try host.disk.journal.begin(prompt: "add a tip key")
            _ = await host.driver.recoverAtBoot()
        }
        #expect(seen.text == "add a tip key")
    }

    // MARK: A new version that has to draw again

    private func provingAtBoot() async throws -> Host {
        let host = try Host()
        _ = try await host.readyToSwap()
        try host.disk.recordSwap(to: host.files.files.makeApp(build: 14), summary: "")
        try host.installBuild("new")
        try host.disk.journal.markProving()
        host.start()
        host.log = []; host.screens = []
        return host
    }

    @Test(arguments: [Host.Guest.crashes, .hangs])
    func aVersionThatDoesntDrawAgainIsUndoneBehindTheCoverAndItsPromptOffered(guest: Host.Guest) async throws {
        let host = try await provingAtBoot()
        host.guests[1] = guest
        host.deadlinesRun = guest == .hangs
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(await host.open())
        #expect(host.log == ["cover", "launch new(proving)", "stop", "launch old(none)"])
        #expect(!host.screens.dropLast().contains(.guest))
        #expect(host.installed == "old" && host.current == 0 && host.offered == ["add a tip key"])
        try host.expectAgreement()
    }

    @Test func aVersionLostWhileTheAppWasLeftGetsItsSecondTryAtBootToo() async throws {
        let host = try await provingAtBoot()
        host.guests[1] = .crashes
        host.whileLaunching = { [unowned host] in if $0 == 1 { host.isActive = false; host.isActive = true } }
        _ = await host.driver.recoverAtBoot()
        #expect(await host.open())
        #expect(host.installed == "new" && host.current == 1)
        try host.expectAgreement()
    }

    /// The cover never went up, so nothing was launched. Relaunch must not open it as a version that is known to work.
    @Test func aVersionStillToDrawIsNotForgottenWhenTheCoverFails() async throws {
        let host = try await provingAtBoot()
        host.coverCommits = false
        _ = await host.driver.recoverAtBoot()
        #expect(await host.open() == false)
        host.coverCommits = true
        host.guests[1] = .crashes
        #expect(await host.open())
        #expect(host.installed == "old" && host.offered == ["add a tip key"])
        try host.expectAgreement()
    }

    @Test func aVersionThatCantBeSavedAtBootKeepsThePromptClosedUntilRetry() async throws {
        let host = try await provingAtBoot()
        var io = VersionStoreIO.live
        let full = Switch(true)
        io.write = { if full.isOn { throw Host.Boom() }; try VersionStoreIO.live.write($0, $1) }
        host.start(storeIO: io)
        _ = await host.driver.recoverAtBoot()
        #expect(await host.open())
        #expect(host.driver.isRecoveryPending && host.current == 0 && host.phase == .proving)

        full.isOn = false
        #expect(await host.open())
        #expect(!host.driver.isRecoveryPending && host.current == 1)
        #expect(host.log.filter { $0.hasPrefix("launch") }.count == 1, "it was never stopped")
        try host.expectAgreement()
    }

    @Test func aVersionThatCantBeSavedAfterItsSwapIsSavedByRetry() async throws {
        let host = try Host()
        var io = VersionStoreIO.live
        let full = Switch(false)
        io.move = { if full.isOn { throw Host.Boom() }; try VersionStoreIO.live.move($0, $1) }
        host.start(storeIO: io)
        let edit = try await host.readyToSwap()
        host.whileLaunching = { _ in full.isOn = true }
        #expect(await host.swap(to: "new", edit: edit) == .swapped)
        #expect(host.session.canRetry && host.driver.state.screen == .guest && host.current == 0)

        full.isOn = false
        #expect(host.apply(.retry) == [.clearJournal(edit)])
        await host.driver.clearJournal(edit)
        #expect(host.session.phase == .idle && host.current == 1)
        try host.expectAgreement()
    }

    // MARK: Retry after a failed save or repair

    /// The edit's own save failed, then its guest ended, and the save failed again after Relaunch.
    @Test(arguments: ["the session's Retry", "Relaunch"])
    func savingTheNewVersionAtLastOpensThePromptAgain(through: String) async throws {
        let host = try Host()
        var io = VersionStoreIO.live
        let full = Switch(false)
        io.move = { if full.isOn { throw Host.Boom() }; try VersionStoreIO.live.move($0, $1) }
        host.start(storeIO: io)
        let edit = try await host.readyToSwap()
        host.whileLaunching = { _ in full.isOn = true }
        #expect(await host.swap(to: "new", edit: edit) == .swapped)
        host.events[2]?(.ended(reason: "killed"))
        #expect(await host.open())
        #expect(host.driver.isRecoveryPending && host.session.canRetry && host.driver.state.screen == .guest)

        full.isOn = false
        if through == "Relaunch" { #expect(await host.open()) }
        #expect(host.apply(.retry) == [.clearJournal(edit)])
        await host.driver.clearJournal(edit)
        #expect(!host.driver.isRecoveryPending && host.session.phase == .idle && host.current == 1)
        try host.expectAgreement()
        try host.disk.journal.begin(prompt: "the next edit can start")
    }

    /// The repair before an edit failed, and the person dismissed that, so only the driver remembers it is still due.
    @Test func aDismissedRepairIsTriedAgainBesideTheRunningVersion() async throws {
        let host = try Host()
        var io = VersionStoreIO.live
        let full = Switch(false)
        io.copyTree = { if full.isOn { throw Host.Boom() }; try VersionStoreIO.live.copyTree($0, $1, $2) }
        host.start(storeIO: io)
        #expect(await host.open())
        try host.loseStoredApp()
        _ = host.apply(.submit("add a tip key"))
        let edit = host.session.editID
        full.isOn = true
        await host.driver.restoreSource(edit)
        _ = host.apply(.beginFailed(edit, reason: "damaged"))
        _ = host.apply(.dismiss)
        #expect(host.session.phase == .idle && host.driver.isRecoveryPending)

        host.log = []
        #expect(await host.open())
        #expect(host.driver.isRecoveryPending, "still full")
        full.isOn = false
        #expect(await host.open())
        #expect(!host.driver.isRecoveryPending && host.log.isEmpty && host.driver.state.screen == .guest, "it never stopped")
        try host.expectAgreement()
        try host.disk.journal.begin(prompt: "the next edit can start")
    }

    // MARK: The saved data

    private func tape(in data: URL?) -> String? { data.flatMap { textOnDisk($0.appendingPathComponent("Documents/tape.json")) } }

    @Test func theNewVersionKeepsACopyOfTheDataFromBeforeItsFirstLaunch() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        host.whileLaunching = { [unowned host] attempt in
            // The first launch writes before it is lost; the second must not take that for the data from before.
            try? host.files.setTape("changed by launch \(attempt)")
            if attempt == 2 { host.isActive = false; host.isActive = true }
        }
        #expect(await host.swap(to: "new", edit: edit) == .swapped)
        #expect(tape(in: host.files.store.data(for: .version(1))) == "1+1")
        #expect(try host.files.tape() == "changed by launch 3")
    }

    @Test func ifTheDataCantBeCopiedNothingIsInstalledAndTheOldVersionComesBack() async throws {
        let host = try Host()
        var io = VersionStoreIO.live
        io.copyTree = { source, destination, excluded in
            if source.path.contains("/Data/Application/") { throw Host.Boom() }
            try VersionStoreIO.live.copyTree(source, destination, excluded)
        }
        host.start(storeIO: io)
        let edit = try await host.readyToSwap()
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("it swapped"); return }
        #expect(!host.log.contains("launch new(swapping)") && host.driver.state.screen == .guest)
        #expect(try host.files.tape() == "1+1")
        try host.expectAgreement()
    }

    @Test func aFailedVersionStaysUntilTheOldOneHasDrawn() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests = [2: .crashes, 3: .crashes, 4: .crashes]
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.driver.state.screen == .host(.didNotStart))
        #expect(tape(in: host.files.store.data(for: .candidate)) == "1+1", "the old version may still need it")
        #expect(await host.open())
        #expect(!host.hasCandidate)
    }

    @Test func dataANewVersionDestroyedIsStillThereOnceTheOldOneIsBack() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .isKilled
        host.whileLaunching = { [unowned host] in if $0 == 2 { try? host.files.setTape("") } }
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.driver.state.screen == .guest && host.installed == "old" && !host.hasCandidate)
        let replaced = host.files.store.replacedData
        #expect(tape(in: replaced.latest(usedBy: 0).flatMap { replaced.data($0) }) == "1+1")
    }

    // MARK: Before the first edit

    @Test func whatTheFirstBuildInstalledBecomesVersionZero() async throws {
        let host = try Host()
        try FileManager.default.removeItem(at: host.files.files.storeRoot)
        host.start()
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(host.current == 0 && host.log.isEmpty)
        try host.expectAgreement()
    }

    /// The store's copy went bad while the calculator was open. Mending it must not disturb what is running.
    @Test func anEditThatCantStartMendsTheLastGoodVersionBesideTheRunningOne() async throws {
        let host = try Host()
        #expect(await host.open())
        try host.loseStoredApp()
        _ = host.apply(.submit("add a tip key"))
        #expect(throws: EditJournalError.noGoodVersion) { try host.disk.journal.begin(prompt: "add a tip key") }
        host.log = []
        await host.driver.restoreSource(host.session.editID)
        #expect(host.log.isEmpty && host.driver.state.screen == .guest)
        try host.expectAgreement()
        try host.disk.journal.begin(prompt: "now it can")
    }

    @Test func aFailedBootRecoveryLaunchesNothingUntilItSucceeds() async throws {
        let host = try Host()
        _ = try await host.readyToSwap()
        try host.disk.recordSwap(to: host.files.files.makeApp(build: 14), summary: "")
        try host.installBuild("new")
        try host.loseStoredApp()
        host.start()
        host.rebuildFails = true
        host.log = []
        guard case .failed = await host.driver.recoverAtBoot() else { Issue.record("not failed"); return }
        #expect(await host.open() == false)
        #expect(!host.log.contains { $0.hasPrefix("launch") } && host.phase == .swapping)
        guard case .host(.recoveryFailed) = host.driver.state.screen else { Issue.record("no reason shown"); return }

        host.rebuildFails = false
        #expect(await host.open())
        #expect(host.installed == "rebuilt" && !host.offered.isEmpty)
        try host.expectAgreement()
    }

    /// The journal belongs to the running edit by then.
    @Test func bootRecoveryDoesNothingOnceTheCalculatorIsOpen() async throws {
        let host = try Host()
        _ = try await host.readyToSwap()
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(try host.source() == "// new\n" && host.phase == .editing)
    }
}
