// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// The 10 s check: what counts towards it, and what a version that ends in it leads to.
@MainActor @Suite struct SwapDriverCheckTests {
    typealias Host = SwapTestHost
    private static let check = SwapCover.Deadline.check.duration

    /// A swap whose new version, launch 2, has drawn and is being checked.
    private func checking(_ host: Host) async throws -> Task<SwapResult, Never> {
        let edit = try await host.readyToSwap()
        host.checksRun = false
        let swap = Task { await host.driver.swap(to: "new", edit: edit) }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        return swap
    }

    // MARK: Until it is over

    @Test func untilTheCheckIsOverNothingIsKeptAndNoEditCanStart() async throws {
        let host = try Host()
        let swap = try await checking(host)
        #expect(host.phase == .proving && host.current == 0 && host.session.phase == .proving)
        #expect(!host.session.canSubmit && host.driver.state.screen == .guest && host.driver.state.activity == .checking)

        await host.pass(Self.check - SwapDriver<String>.deadlineTick)
        #expect(host.phase == .proving && host.current == 0)
        await host.pass(SwapDriver<String>.deadlineTick)
        #expect(await host.value(of: swap) == .swapped)
        #expect(host.current == 1 && host.session.phase == .idle && host.driver.state.activity == nil)
        try host.expectAgreement()
    }

    @Test func timeSpentAwayDoesNotCount() async throws {
        let host = try Host()
        let swap = try await checking(host)
        await host.pass(Self.check / 2)
        host.isActive = false
        await host.pass(Self.check * 2)
        #expect(host.phase == .proving && host.current == 0)
        host.isActive = true
        await host.pass(Self.check / 2)
        #expect(await host.value(of: swap) == .swapped && host.current == 1)
    }

    // MARK: A version that ends in it

    @Test func aDeathInTheCheckIsCoveredWithTheOldPictureBeforeTheOldVersionLaunches() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .diesInTheCheck
        #expect(await host.swap(to: "new", edit: edit) == .needsRepair(.crashed))

        #expect(host.log.filter { $0 != "stop" } == ["capture", "cover", "launch new(swapping)", "cover", "launch old(editing)"])
        let old = SwapCover.Screen.opaque(.still(Data("picture".utf8)))
        #expect(host.screens == [.shield, old, .guest, old, .guest])
    }

    /// iOS may have ended it, which says nothing about the code.
    @Test func aDeathWhileTheAppWasLeftIsOpenedAndCheckedAgain() async throws {
        let host = try Host()
        let swap = try await checking(host)
        host.isActive = false
        host.events[2]?(.ended(reason: "killed"))
        await host.idle()
        #expect(host.driver.state.screen != .guest && host.launches.count == 1, "covered, and nothing launches in the background")
        host.checksRun = true
        host.isActive = true
        #expect(await host.value(of: swap) == .swapped)
        #expect(host.launches == ["launch new(swapping)", "launch new(proving)"] && host.current == 1)
        try host.expectAgreement()
    }

    @Test func aCrashAfterComingBackIsItsOwn() async throws {
        let host = try Host()
        let swap = try await checking(host)
        host.isActive = false
        await host.idle()
        host.isActive = true
        host.events[2]?(.crashed)
        #expect(await host.value(of: swap) == .needsRepair(.crashed))
        #expect(host.launches == ["launch new(swapping)", "launch old(editing)"])
    }

    /// A sheet is open over the calculator, so the cover can't be confirmed until it closes.
    @Test func aDeathUnderASheetWaitsForItToClose() async throws {
        let host = try Host()
        let swap = try await checking(host)
        host.canCover = false
        host.coverCommits = false
        host.events[2]?(.crashed)
        await host.idle()
        #expect(host.launches.count == 1)
        guard case .opaque = host.driver.state.screen else { Issue.record("\(host.driver.state.screen)"); return }

        host.coverCommits = true
        host.canCover = true
        #expect(await host.value(of: swap) == .needsRepair(.crashed))
        #expect(host.driver.state.screen == .guest && host.installed == "old")
    }

    /// What the prompt tells the person, so it must be true: closing the sheet is what brings the calculator back.
    @Test func aCalculatorThatDiesUnderATallSheetIsHeldByIt() async throws {
        let host = try Host()
        #expect(await host.open())
        #expect(!host.driver.isHeldByASheet)
        host.canCover = false
        host.coverCommits = false
        host.events[1]?(.killed)
        await host.wait { host.driver.isHeldByASheet }
        #expect(host.driver.isHeldByASheet && !host.driver.isSettled && host.launches.count == 1)

        host.coverCommits = true
        host.canCover = true
        await host.driver.settled()
        #expect(!host.driver.isHeldByASheet && host.driver.state.screen == .guest)
    }

    /// Behind a small one the cover goes up, so it opens again by itself and there is nothing to close.
    @Test func aCalculatorThatDiesUnderASmallSheetIsNotHeld() async throws {
        let host = try Host()
        #expect(await host.open())
        host.canCover = false
        var wasHeld = false
        host.whileLaunching = { [unowned host] _ in wasHeld = wasHeld || host.driver.isHeldByASheet }
        host.events[1]?(.killed)
        await host.driver.settled()
        #expect(!wasHeld && !host.driver.isHeldByASheet && host.driver.state.screen == .guest && host.launches.count == 2)
    }

    @Test func aCoverThatNeverConfirmsEndsOnTheHostScreen() async throws {
        let host = try Host()
        let swap = try await checking(host)
        host.coverCommits = false
        host.events[2]?(.crashed)
        _ = await host.value(of: swap)
        #expect(host.driver.state.screen == .host(.stopped))
    }

    @Test func aVersionThatCantBeSignedIsNotBlamed() async throws {
        let host = try Host()
        let edit = try await host.readyToSwap()
        host.guests[2] = .failsToStart
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.session.phase == .failed(.couldNotSwap("couldn't be signed")))
        #expect(host.driver.state.screen == .guest)
        try host.expectAgreement()
    }

    // MARK: After the app died in it

    @Test func aVersionReopenedInItsCheckIsCheckedAgainBeforeItIsKept() async throws {
        let host = try Host()
        try host.dieInTheCheck()
        host.checksRun = false
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        let open = Task { await host.driver.open() }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        #expect(host.phase == .proving && host.current == 0 && host.session.phase == .idle)
        await host.pass(Self.check)
        #expect(await host.value(of: open) == true && host.current == 1)
        try host.expectAgreement()
    }

    @Test func ifItDiesThereTheOldVersionsPictureGoesUpAndThePromptIsOffered() async throws {
        let host = try Host()
        try host.dieInTheCheck { try host.files.store.savePicture(Data("version 0".utf8), .full, for: .version(0)) }
        _ = await host.driver.recoverAtBoot()
        host.guests[1] = .diesInTheCheck
        #expect(await host.open())
        #expect(host.screens == [.opaque(.placeholder), .guest, .opaque(.still(Data("version 0".utf8))), .guest])
        #expect(host.installed == "old" && host.offered == ["add a tip key"])
        try host.expectAgreement()
    }
}
