// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// What is typed while a version is being checked, or after, is there whatever becomes of that version.
@MainActor @Suite struct SwapDriverDataTests {
    typealias Host = SwapTestHost
    private static let typed = "1+1, 2+2"

    /// Going back from version 2 to 0, which is being checked. Version 0 has data of its own.
    private func goingBack(_ host: Host) async throws -> Task<SwapResult, Never> {
        try host.giveOwnData("own", to: 0)
        #expect(await host.open())
        host.log = []
        host.checksRun = false
        let driver = host.driver!   // not the host: one whose app dies never ends, and would keep its files on disk
        let going = Task { await driver.go(to: 0) }
        await host.wait { host.driver.state.isChecking }
        await host.idle()
        return going
    }

    private func text(_ data: URL?) -> String? { data.flatMap { textOnDisk($0.appendingPathComponent("Documents/tape.json")) } }
    /// Every tape in `replaced-data`.
    private func setAside(_ host: Host) -> [String?] {
        let replaced = host.files.store.replacedData
        return replaced.stamps().map { text(replaced.data($0)) }
    }

    // MARK: Undoing a go-back

    @Test func undoingAGoBackKeepsWhatWasTypedDuringItsCheck() async throws {
        let host = try Host(versions: 3)
        let going = try await goingBack(host)
        try host.files.setTape(Self.typed)
        #expect(await host.go(to: 2) == .swapped)
        _ = await host.value(of: going)
        #expect(host.tapes.last == Self.typed && host.current == 2)
        #expect(try host.files.tape() == Self.typed && host.driver.recoveryNotice == nil)
        try host.expectAgreement()
    }

    /// What was typed is what version 2 can't open, or version 0 changed the file.
    @Test(arguments: [Host.Guest.crashes, .hangs])
    func ifTheVersionFromBeforeWontStartOnItThenItGetsItsCopyAndThatIsSaid(guest: Host.Guest) async throws {
        let host = try Host(versions: 3)
        let going = try await goingBack(host)
        try host.files.setTape(Self.typed)
        host.guests[3] = guest
        host.deadlinesRun = guest == .hangs
        host.checksRun = true
        _ = await host.go(to: 2)
        _ = await host.value(of: going)
        #expect(host.launches == ["launch old(swapping)", "launch two(none)", "launch two(swapping)"])
        #expect(host.tapes.suffix(2) == [Self.typed, "1+1"] && host.current == 2)
        #expect(host.driver.recoveryNotice == .usingEarlierData)
        #expect(setAside(host).contains(Self.typed), "what was typed is kept")
        try host.expectAgreement()
    }

    /// The copy is only for the version that was just left, not for a failure long after.
    @Test func theCopyIsNotGivenBackOnceTheVersionHasStarted() async throws {
        let host = try Host(versions: 3)
        let going = try await goingBack(host)
        _ = await host.go(to: 2)
        _ = await host.value(of: going)
        try host.files.setTape(Self.typed)
        host.guests[4] = .crashes
        host.checksRun = true
        host.events[3]?(.crashed)
        await host.settle()
        #expect(!host.tapes.suffix(2).contains("1+1") && host.driver.recoveryNotice == nil)
        #expect(try host.files.tape() == Self.typed)
    }

    /// Also when the disk was too full to say that it had drawn.
    @Test(arguments: [true, false])
    func undoingOneThatRanOnItsOwnDataSaysWhatWasTypedIsSetAside(isRecorded: Bool) async throws {
        let host = try Host(versions: 3)
        let full = Switch(false)
        var journalIO = EditJournalIO.live
        journalIO.write = { if full.isOn { throw Host.Boom() }; try EditJournalIO.live.write($0, $1) }
        host.start(journalIO: journalIO)
        host.guests[2] = .crashes
        host.whileLaunching = { if $0 == 3 { full.isOn = !isRecorded } }
        let going = try await goingBack(host)
        #expect(host.phase == (isRecorded ? .proving : .swapping))
        full.isOn = false
        #expect(try host.files.tape() == "own")
        try host.files.setTape("own, 3+3")
        _ = await host.go(to: 2)
        _ = await host.value(of: going)
        #expect(try host.files.tape() == "1+1" && host.current == 2)
        #expect(host.driver.recoveryNotice == .entriesSetAside && setAside(host).contains("own, 3+3"))
        try host.expectAgreement()
    }

    // MARK: A version that passed its check but couldn't be saved

    /// It runs on for as long as it likes, then crashes, and won't start again. Version 0's own data must not replace what
    /// was typed since, also when the disk was too full to say that it had drawn.
    @Test(arguments: ["only the store", "everything"], [Host.Guest.crashes, .diesInTheCheck])
    func whatWasTypedInItSurvives(full part: String, again: Host.Guest) async throws {
        let host = try Host(versions: 3)
        let full = Switch(false)
        var io = VersionStoreIO.live, journalIO = EditJournalIO.live
        io.write = { if full.isOn { throw Host.Boom() }; try VersionStoreIO.live.write($0, $1) }
        if part == "everything" { journalIO.write = { if full.isOn { throw Host.Boom() }; try EditJournalIO.live.write($0, $1) } }
        host.start(storeIO: io, journalIO: journalIO)
        host.whileLaunching = { if $0 == 2 { full.isOn = true } }
        let going = try await goingBack(host)
        host.checksRun = true
        await host.pass(SwapCover.Deadline.check.duration)
        #expect(await host.value(of: going) == .swapped)
        #expect(host.driver.isRecoveryPending && host.current == 2, "it runs, but isn't saved")

        try host.files.setTape(Self.typed)
        host.guests[3] = again
        host.whileLaunching = { if $0 == 3 { full.isOn = false } }   // there is room again, so anything could be replaced
        host.events[2]?(.crashed)
        await host.settle()
        #expect(host.launches.count == 3 && host.launches.last == "launch two(none)")
        #expect(host.tapes.suffix(2) == [Self.typed, Self.typed])
        #expect(try host.files.tape() == Self.typed && host.driver.recoveryNotice == nil)
        try host.expectAgreement()
    }

    /// The app died in the check, and the version crashes at once when it is checked again.
    @Test func whatWasTypedBeforeTheAppDiedSurvivesToo() async throws {
        let host = try Host(versions: 3)
        let going = try await goingBack(host)
        try host.files.setTape(Self.typed)
        host.start()
        going.cancel()
        _ = await host.driver.recoverAtBoot()
        host.checksRun = true
        host.guests[1] = .crashes
        #expect(await host.open())
        #expect(!host.tapes.contains("own") && host.current == 2)
        #expect(try host.files.tape() == Self.typed)
        try host.expectAgreement()
    }
}
