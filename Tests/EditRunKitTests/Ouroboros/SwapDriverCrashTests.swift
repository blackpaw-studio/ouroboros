// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// A good version that stops working, and opening what is installed when nothing saved is left.
@MainActor @Suite struct SwapDriverCrashTests {
    typealias Host = SwapTestHost

    private func open(_ versions: Int = 3) async throws -> Host {
        let host = try Host(versions: versions)
        #expect(await host.open())
        host.log = []; host.screens = []
        return host
    }

    private func crash(_ host: Host, after seconds: TimeInterval = 0, _ event: SwapLaunchEvent = .crashed) async {
        host.date += seconds
        host.events[host.driver.state.attempt]?(event)
        await host.settle()
    }

    // MARK: Crashes

    @Test func oneCrashOpensItAgainBehindACover() async throws {
        let host = try await open()
        await crash(host)
        #expect(host.screens == [.opaque(.placeholder), .guest] && host.launches == ["launch two(none)"])
        #expect(host.current == 2)
    }

    @Test func aSecondCrashWithinAMinuteGoesBackOneVersion() async throws {
        let host = try await open()
        await crash(host)
        await crash(host, after: 59)
        #expect(host.launches == ["launch two(none)", "launch one(swapping)"])
        #expect(!host.screens.contains { if case .host = $0 { true } else { false } })
        #expect(host.current == 1 && host.driver.state.screen == .guest)
        #expect(host.driver.leftVersion == LeftVersion(number: 2, backTo: 1, hadDrawn: true))
        #expect(try host.files.tape() == "1+1")
        try host.expectAgreement()
    }

    @Test func crashesFurtherApartOnlyOpenItAgain() async throws {
        let host = try await open()
        for _ in 0..<3 { await crash(host, after: 61) }
        #expect(host.launches == Array(repeating: "launch two(none)", count: 3) && host.current == 2)
        #expect(host.driver.leftVersion == nil)
    }

    @Test func atVersionZeroTheSecondCrashEndsOnTheHostScreen() async throws {
        let host = try await open(1)
        await crash(host)
        await crash(host, after: 1)
        #expect(host.driver.state.screen == .host(.stopped) && host.launches.count == 1 && host.current == 0)
        #expect(await host.open(), "Relaunch still works")
    }

    @Test func theVersionGoneBackToGetsItsOwnDataToo() async throws {
        let host = try await open()
        try host.giveOwnData("own", to: 1)
        await crash(host)
        host.guests[3] = .crashes
        await crash(host, after: 1)
        #expect(host.launches.count == 3 && host.tapes.last == "own" && host.current == 1)
        #expect(host.driver.recoveryNotice == .usingEarlierData && host.driver.leftVersion?.number == 2, "both are said")
    }

    @Test func butNotOnceItHasDrawn() async throws {
        let host = try await open()
        try host.giveOwnData("own", to: 1)
        await crash(host)
        host.guests[3] = .diesInTheCheck
        host.whileLaunching = { [unowned host] in if $0 == 3 { try? host.files.setTape("1+1, 2+2") } }
        await crash(host, after: 1)
        #expect(host.launches.count == 2 && !host.tapes.contains("own") && host.current == 2)
        #expect(try host.files.tape() == "1+1, 2+2")
    }

    /// Otherwise the two would take turns for ever.
    @Test func ifThatFailsTooTheCrashingVersionIsPutBackButNotOpened() async throws {
        let host = try await open()
        await crash(host)
        host.guests[3] = .crashes
        await crash(host, after: 1)
        #expect(host.driver.state.screen == .host(.stopped) && host.launches.count == 2)
        #expect(host.current == 2 && host.installed == "two")
        #expect(host.driver.leftVersion == nil, "no version is back")
        try host.expectAgreement()
    }

    @Test func choosingAVersionEndsTheNoticeAndIsNotCalledACrash() async throws {
        let host = try await open()
        await crash(host)
        await crash(host, after: 1)
        #expect(host.driver.leftVersion != nil)
        #expect(await host.go(to: 2) == .swapped && host.driver.leftVersion == nil)
        #expect(await host.go(to: 0) == .swapped && host.driver.leftVersion == nil)
    }

    @Test func dismissingTheNoticeClearsBothParts() async throws {
        let host = try await open()
        try host.giveOwnData("own", to: 1)
        await crash(host)
        host.guests[3] = .crashes
        await crash(host, after: 1)
        host.driver.noticeSeen()
        #expect(host.driver.leftVersion == nil && host.driver.recoveryNotice == nil)
    }

    @Test func anEndWhileTheAppIsAwayIsNeverCounted() async throws {
        let host = try await open()
        for _ in 0..<3 {
            host.isActive = false
            host.events[host.driver.state.attempt]?(.ended(reason: nil))
            await host.idle()
            host.isActive = true
            await host.settle()
        }
        #expect(host.driver.state.screen == .guest && host.current == 2 && host.launches.count == 3)
    }

    /// Nearly everyone leaves the app at some point. What counts is where it was when the version ended.
    @Test func havingLeftTheAppBeforeDoesntExcuseACrash() async throws {
        let host = try await open()
        for _ in 0..<2 {
            host.isActive = false; host.isActive = true
            await crash(host, after: 1)
        }
        #expect(host.launches == ["launch two(none)", "launch one(swapping)"] && host.current == 1)
    }

    /// iOS ended it while the app was away, and the app hears of that only when it is back.
    @Test func anEndWhileAwayThatIsHeardOfLaterIsNeverCounted() async throws {
        let host = try await open()
        for _ in 0..<3 {
            host.isActive = false; host.isActive = true
            await crash(host, after: 1, .ended(reason: "killed", hasCrashReport: false, wasActive: false))
        }
        #expect(host.driver.state.screen == .guest && host.current == 2 && host.launches.count == 3)
    }

    // MARK: Memory

    /// The compiler takes so much that iOS ends the calculator, or it can't get what it needs and crashes.
    @Test(arguments: [SwapLaunchEvent.killed, .crashed])
    func endsDuringAWarmUpNeverGoBackAndDontGoOnForEver(event: SwapLaunchEvent) async throws {
        let host = try await open()
        host.isCompiling = true
        await crash(host, event)
        #expect(host.launches == ["launch two(none)"] && host.driver.state.screen == .guest)
        await crash(host, after: 1, event)
        #expect(host.launches.count == 1 && host.driver.state.screen == .host(.stopped))
        #expect(host.current == 2 && !host.files.isJournalOnDisk)
        #expect(await host.open(), "Relaunch still works")
    }

    @Test func oneDuringAWarmUpDoesntMakeTheNextCrashTheSecond() async throws {
        let host = try await open()
        host.isCompiling = true
        await crash(host)
        host.isCompiling = false
        await crash(host, after: 1)
        #expect(host.launches.count == 2 && host.current == 2)
        await crash(host, after: 1)
        #expect(host.current == 1)
    }

    /// It left no crash report, so nothing says that its code is to blame.
    @Test func aKillIsNotACrashWheneverItComes() async throws {
        let host = try await open()
        await crash(host, .killed)
        await crash(host, after: 1, .killed)
        #expect(host.launches.count == 1 && host.driver.state.screen == .host(.stopped) && host.current == 2)
    }

    @Test(arguments: [true, false])
    func aGoodVersionThatIsKilledBeforeItDrawsKeepsItsData(isCompiling: Bool) async throws {
        let host = try Host(versions: 3)
        let edit = try await host.readyToSwap()
        host.guests = isCompiling ? [2: .crashes, 3: .crashes] : [2: .crashes, 3: .isKilled]
        host.whileLaunching = { [unowned host] in
            if $0 == 2 { try? host.files.setTape("1+1, 2+2") }
            host.isCompiling = isCompiling && $0 == 3
        }
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("it swapped"); return }
        #expect(host.tapes.suffix(2) == ["1+1, 2+2", "1+1, 2+2"] && host.current == 2)
        #expect(host.driver.state.screen == .guest && host.driver.recoveryNotice == nil)
    }

    /// The compiler has the processor too, so 15 s without drawing says nothing.
    @Test func norDoesOneThatHangsBesideAWarmUp() async throws {
        let host = try Host(versions: 3)
        let edit = try await host.readyToSwap()
        host.guests = [2: .crashes, 3: .hangs]
        host.deadlinesRun = true
        host.whileLaunching = { [unowned host] in
            if $0 == 2 { try? host.files.setTape("1+1, 2+2") }
            host.isCompiling = $0 == 3
        }
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.driver.state.screen == .host(.didNotStart) && host.current == 2)
        #expect(try host.files.tape() == "1+1, 2+2")
    }

    /// Going back while the warm-up runs: the version gets another launch, and only one.
    @Test func aVersionLostInItsCheckDuringAWarmUpIsCheckedOnceMore() async throws {
        for isLostAgain in [false, true] {
            let host = try await open()
            host.isCompiling = true
            host.checksRun = false
            let going = Task { await host.driver.go(to: 0) }
            for attempt in isLostAgain ? [2, 3] : [2] {
                await host.wait { host.driver.state.isChecking && host.driver.state.attempt == attempt }
                host.events[attempt]?(.killed)
            }
            host.checksRun = true
            let result = await host.value(of: going)
            #expect(host.current == (isLostAgain ? 2 : 0) && (result == .swapped) == !isLostAgain)
            #expect(host.launches.filter { $0.hasPrefix("launch old") }.count == 2, "it gets one more launch, not two")
            try host.expectAgreement()
        }
    }

    /// Ending beside the compiler twice says nothing about the tape, so it isn't swapped for the version's older one.
    @Test func aVersionLostTwiceBeforeItDrawsDuringAWarmUpGetsNoOtherData() async throws {
        let host = try await open()
        try host.giveOwnData("own", to: 0)
        try host.files.setTape("1+1, 2+2")
        host.isCompiling = true
        host.guests = [2: .crashes, 3: .crashes]
        guard case .failed = await host.go(to: 0) else { Issue.record("it was kept"); return }
        #expect(host.current == 2 && host.driver.recoveryNotice == nil && !host.tapes.contains("own"))
        #expect(try host.files.tape() == "1+1, 2+2")
        try host.expectAgreement()
    }

    @Test func aGoodVersionThatCantBeSignedStopsAtTheHostScreen() async throws {
        let host = try Host(versions: 3)
        host.guests[1] = .failsToStart
        #expect(await host.open() == false)
        #expect(host.driver.state.screen == .host(.didNotStart) && host.launches.count == 1 && host.current == 2)
    }

    /// The edit goes on, also if it has only just been sent and hasn't written its journal yet.
    @Test(arguments: [true, false])
    func duringAnEditTheSecondCrashStopsAtTheHostScreen(hasJournal: Bool) async throws {
        let host = try await open()
        _ = host.apply(.submit("add a tip key"))
        if hasJournal { try host.disk.journal.begin(prompt: "add a tip key") }
        await crash(host)
        await crash(host, after: 1)
        #expect(host.driver.state.screen == .host(.stopped))
        #expect(host.phase == (hasJournal ? .editing : nil) && host.current == 2 && host.session.phase == .writing)
    }

    // MARK: The last good version won't start after a failed edit

    /// The new version emptied the saved file, and the old one crashes on that.
    private func failingEdit(_ host: Host) async throws {
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes; host.guests[3] = .crashes
        let earlier = host.whileLaunching
        host.whileLaunching = { [unowned host] in if $0 == 2 { try? host.files.setTape("") }; earlier($0) }
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("it swapped"); return }
    }

    @Test func itGetsTheDataFromBeforeTheEdit() async throws {
        let host = try Host(versions: 3)
        try await failingEdit(host)
        #expect(host.launches == ["launch new(swapping)", "launch two(editing)", "launch two(swapping)"])
        #expect(host.tapes == ["1+1", "1+1", "", "1+1"])
        #expect(host.driver.state.screen == .guest && host.current == 2 && host.session.phase == .failed(.swapFailed))
        #expect(try host.files.tape() == "1+1" && !host.hasCandidate)
        #expect(host.driver.recoveryNotice == .usingEarlierData)
        try host.expectAgreement()
    }

    @Test func ifThatDoesntHelpItGoesBackOneVersion() async throws {
        let host = try Host(versions: 3)
        host.guests[4] = .crashes
        try await failingEdit(host)
        #expect(host.launches.suffix(2) == ["launch two(swapping)", "launch one(swapping)"])
        #expect(host.driver.state.screen == .guest && host.current == 1)
        #expect(host.driver.leftVersion == LeftVersion(number: 2, backTo: 1, hadDrawn: false))
        try host.expectAgreement()
    }

    // MARK: Opening what is installed anyway

    /// The app died mid-swap with the new build installed, the version before it is damaged, and it can't be built.
    private func stuck() async throws -> Host {
        let host = try Host()
        host.rebuildFails = true
        try host.dieInTheCheck { try host.files.garbleJournal(); try host.loseStoredApp() }
        guard case .failed = await host.driver.recoverAtBoot() else { Issue.record("it recovered"); return host }
        #expect(host.driver.canOpenAnyway && host.installed == "new")
        host.log = []
        return host
    }
    private func aside(_ host: Host) -> URL { host.files.journalFile.deletingLastPathComponent().appendingPathComponent("edit-journal.damaged") }

    @Test func openingAnywaySavesWhatIsInstalledOnlyOnceItHasRun() async throws {
        let host = try await stuck()
        host.checksRun = false
        let opening = Task { await host.driver.openAnyway() }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        #expect(host.driver.isRecoveryPending && host.driver.state.activity == .checking)
        #expect(throws: EditJournalError.recoveryPending) { try host.disk.journal.begin(prompt: "too early") }
        #expect(textOnDisk(aside(host)) == "garbled", "what the journal said is kept")

        await host.pass(SwapCover.Deadline.check.duration)
        #expect(await host.value(of: opening) == true && !host.driver.isRecoveryPending && !host.driver.canOpenAnyway)
        #expect(host.current == 1 && host.installed == "new" && host.log == ["cover", "launch new(swapping)"])
        #expect(try host.source() == "// new\n" && host.driver.recoveryNotice == .changeKept, "the failed version still had its source")
        try host.expectAgreement()
        #expect(textOnDisk(aside(host)) == "garbled")
        try host.disk.journal.begin(prompt: "now it can")
    }

    /// The session is still there: its edit crashed and couldn't be undone.
    private func stuckInTheEdit() async throws -> Host {
        let host = try Host()
        host.rebuildFails = true
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        try host.loseStoredApp()
        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("it swapped"); return host }
        #expect(host.driver.canOpenAnyway && host.session.canRetry && !host.session.canSubmit)
        return host
    }

    private func pill(_ host: Host) -> EditStatus? {
        EditPillContent.make(phase: host.session.phase, activity: host.driver.state.activity, recoveryNotice: host.driver.recoveryNotice,
                             leftVersion: host.driver.leftVersion, interruptedPrompt: nil, isRecoveryPending: host.driver.isRecoveryPending)?.status
    }

    @Test func openingTheEditAnywayLetsTheNextOneStartWithNoRetry() async throws {
        let host = try await stuckInTheEdit()
        host.checksRun = false
        let opening = Task { await host.driver.openAnyway() }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        #expect(pill(host)?.title == "Checking this version…" && !host.session.canSubmit)
        host.checksRun = true
        await host.pass(SwapCover.Deadline.check.duration)

        #expect(await host.value(of: opening) == true && host.current == 1)
        #expect(host.session.canSubmit && !host.driver.isRecoveryPending && host.kept.text == nil)
        #expect(pill(host)?.title == "Your last change was kept" && pill(host)?.actions == [.dismiss])
        try host.expectAgreement()
        try host.disk.journal.begin(prompt: "the next edit can start")
    }

    @Test func afterAFailedTryTooTheNextEditCanStart() async throws {
        let host = try await stuckInTheEdit()
        host.guests[3] = .diesInTheCheck
        #expect(await host.openAnyway() == false)
        #expect(host.driver.canOpenAnyway && host.session.canRetry && !host.session.canSubmit)
        #expect(await host.openAnyway())
        #expect(host.session.phase == .idle && !host.driver.isRecoveryPending && host.current == 1)
    }

    /// What is installed is the version from before, so the request is still to be done.
    @Test func openingTheVersionFromBeforeAnywayOffersTheRequestAgain() async throws {
        let host = try await stuckInTheEdit()
        try host.installBuild("old")
        #expect(await host.openAnyway())
        #expect(host.session.phase == .failed(.interrupted) && host.session.canRetry && host.kept.text == "add a tip key")
        #expect(host.installed == "old" && host.driver.recoveryNotice != .changeKept)
    }

    /// The journal is the only other place it is in, and the app may die at any moment.
    @Test func openingAnywayOffersThePromptBeforeItReplacesTheJournal() async throws {
        let host = try Host()
        host.rebuildFails = true
        try host.dieInTheCheck { try host.disk.journal.markFailed(); try host.loseStoredApp() }
        _ = await host.driver.recoverAtBoot()
        #expect(host.driver.canOpenAnyway && host.offered.isEmpty)
        #expect(await host.openAnyway())
        #expect(host.offered == ["add a tip key"] && host.journalsWhenOffered == [.edit])
    }

    /// It was offered in case the app died. Quitting with the pill still up must not offer a change that is there already.
    @Test func aRequestWhoseChangeWasKeptIsForgotten() async throws {
        let host = try Host()
        host.rebuildFails = true
        try host.dieInTheCheck { try host.disk.journal.markFailed(); try host.loseStoredApp() }
        _ = await host.driver.recoverAtBoot()
        host.checksRun = false
        let opening = Task { await host.driver.openAnyway() }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        #expect(host.kept.text == "add a tip key", "until it is kept a death would lose it")
        await host.pass(SwapCover.Deadline.check.duration)
        #expect(await host.value(of: opening) == true && host.driver.recoveryNotice == .changeKept)
        #expect(host.kept.text == nil)
    }

    /// The change may be in what is installed, so its entry in the log must still be found if the app dies again.
    @Test func openingAnywayKeepsTheLogEntryOfTheEdit() async throws {
        let host = try await openingAnywayAfterADeath(logEntryID: "e1")
        let journal = try #require(try host.disk.journal.read())
        #expect(journal.kind == .openAnyway && journal.logEntryID == "e1")
        await host.pass(SwapCover.Deadline.check.duration)
        await host.settle()
    }

    /// Up to the check of what is being opened anyway.
    private func openingAnywayAfterADeath(logEntryID: String?) async throws -> Host {
        let host = try Host()
        host.rebuildFails = true
        try host.dieInTheCheck(logEntryID: logEntryID) { try host.disk.journal.markFailed(); try host.loseStoredApp() }
        _ = await host.driver.recoverAtBoot()
        host.checksRun = false
        Task { await host.driver.openAnyway() }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        return host
    }

    @Test func aRequestWhoseChangeIsNotInWhatWasKeptIsStillOffered() async throws {
        let host = try Host()
        host.rebuildFails = true
        try host.dieInTheCheck { try host.disk.journal.markFailed(); try host.loseStoredApp() }
        _ = await host.driver.recoverAtBoot()
        try host.installBuild("old")
        #expect(await host.openAnyway())
        #expect(host.driver.recoveryNotice != .changeKept && host.kept.text == "add a tip key")
    }

    @Test func withNoSourceOfThatBuildTheOneOnDiskIsSavedAndSaidSo() async throws {
        let host = try await stuck()
        try FileManager.default.removeItem(at: host.files.files.candidate)
        #expect(await host.openAnyway())
        #expect(host.driver.recoveryNotice == .sourceMayBeUnfinished && host.current == 1)
        try host.expectAgreement()
    }

    @Test func ifItDoesntRunTheHostScreenIsBackAndNothingIsSaved() async throws {
        let host = try await stuck()
        host.guests[1] = .diesInTheCheck
        #expect(await host.openAnyway() == false)
        guard case .host(.recoveryFailed) = host.driver.state.screen else { Issue.record("\(host.driver.state.screen)"); return }
        #expect(host.driver.canOpenAnyway && host.driver.isRecoveryPending && host.current == 0)
        #expect(textOnDisk(aside(host)) == "garbled" && host.files.isJournalOnDisk)

        #expect(await host.openAnyway(), "it can be tried again")
        #expect(host.current == 1)
    }

    @Test func itIsOfferedOnlyWhenNothingElseCanHelp() async throws {
        let host = try await stuck()
        host.rebuildFails = false
        #expect(await host.open(), "Relaunch built it again")
        #expect(!host.driver.canOpenAnyway)
        #expect(await host.openAnyway() == false)

        let other = try Host()
        let edit = try await other.readyToSwap()
        other.guests[2] = .hangs
        other.deadlinesRun = true
        other.stops = false
        _ = await other.swap(to: "new", edit: edit)
        #expect(other.driver.isRecoveryPending && !other.driver.canOpenAnyway, "a guest that won't exit may exit later")
    }
}
