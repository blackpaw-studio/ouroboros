// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// No room is left. The change fails and says why, and nothing that was saved before makes way for it.
@MainActor @Suite struct FullDiskTests {
    typealias Host = SwapTestHost

    private func saysToFreeSpace(_ phase: EditSession.Phase) -> Bool {
        EditStatus(phase: phase, message: nil)?.detail?.contains("free space") == true
    }

    private func expectEverythingKept(_ host: Host, _ location: SourceLocation = #_sourceLocation) {
        #expect(host.files.store.usable().map(\.record.prompt) == ["prompt 10", "prompt 11", "prompt 12"], sourceLocation: location)
    }

    @Test(arguments: ["the version", "its data", "the journal"])
    func anEditThatCantBeSavedSaysSoAndKeepsEveryVersion(noRoomFor what: String) async throws {
        let host = try Host(versions: 3)
        let full = Switch(false)
        var storeIO = VersionStoreIO.live, journalIO = EditJournalIO.live
        storeIO.copyTree = { source, destination, excluded in
            if full.isOn, what == (source.path.contains("/Data/Application/") ? "its data" : "the version") { throw VersionStoreIO.noSpace }
            try VersionStoreIO.live.copyTree(source, destination, excluded)
        }
        journalIO.write = { if full.isOn, what == "the journal" { throw VersionStoreIO.noSpace }; try EditJournalIO.live.write($0, $1) }
        host.start(storeIO: storeIO, journalIO: journalIO)
        let edit = try await host.readyToSwap()
        full.isOn = true
        if what == "its data" { host.whileLaunching = { _ in full.isOn = false } }

        switch await host.swap(to: "new", edit: edit) {
        case .notStarted, .failed: break
        case let other: Issue.record("\(other)")
        }
        guard case .failed(.couldNotSwap) = host.session.phase else { Issue.record("\(host.session.phase)"); return }
        #expect(saysToFreeSpace(host.session.phase), "\(host.session.phase)")
        #expect(host.driver.state.screen == .guest && host.installed == "two" && host.current == 2)
        #expect(try host.source() == "source 2" && host.files.tape() == "1+1")
        expectEverythingKept(host)
    }

    /// It runs and has passed its check. Only `state.json` can't be written.
    @Test func aNewVersionThatCantBeMadeCurrentSaysSoAndIsSavedOnceThereIsRoom() async throws {
        let host = try Host(versions: 3)
        let full = Switch(false)
        var io = VersionStoreIO.live
        io.write = { if full.isOn { throw VersionStoreIO.noSpace }; try VersionStoreIO.live.write($0, $1) }
        host.start(storeIO: io)
        let edit = try await host.readyToSwap()
        host.whileLaunching = { _ in full.isOn = true }
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.driver.state.screen == .guest && host.installed == "new")
        #expect(saysToFreeSpace(host.session.phase), "\(host.session.phase)")
        expectEverythingKept(host)

        full.isOn = false
        _ = host.apply(.retry)
        await host.driver.clearJournal(edit)
        #expect(host.current == 3 && host.files.store.usable().count == 4)
    }

    @Test func goingBackWithNoRoomSaysSo() async throws {
        let host = try Host(versions: 3)
        let full = Switch(false)
        var io = EditJournalIO.live
        io.write = { if full.isOn { throw VersionStoreIO.noSpace }; try EditJournalIO.live.write($0, $1) }
        host.start(journalIO: io)
        #expect(await host.open())
        full.isOn = true
        guard case .notStarted(let reason) = await host.go(to: 0) else { Issue.record("it went"); return }
        #expect(GoBackRule.note(for: reason).contains("free space"), "\(reason)")
        #expect(host.driver.state.screen == .guest && host.current == 2)
        expectEverythingKept(host)
    }

    // MARK: Before the AI starts

    private func journal(_ f: CalculatorFixture, free: Int?) -> EditJournalStore {
        var io = EditJournalIO.live
        io.freeSpace = { _ in free }
        return f.disk(journalIO: io).journal
    }

    /// No request is spent on a change that couldn't be saved.
    @Test func anEditDoesNotStartWithoutRoomToSaveIt() throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try f.withVersions(1)
        var refusal: (any Error)?
        do { try journal(f, free: 199_000_000).begin(prompt: "p") } catch { refusal = error }
        let reason = try #require(refusal).localizedDescription
        #expect(saysToFreeSpace(.failed(.couldNotStart(reason))), "\(reason)")
        #expect(!f.isJournalOnDisk && f.store.usable().count == 1)

        try journal(f, free: 200_000_000).begin(prompt: "p")
        #expect(f.isJournalOnDisk)
    }

    @Test func anEditStartsWhenTheFreeSpaceCantBeTold() throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try f.withVersions(1)
        try journal(f, free: nil).begin(prompt: "p")
        #expect(f.isJournalOnDisk)
    }

    /// A fresh install asks before it has written anything, so the journal's folder isn't there yet.
    @Test func theFreeSpaceIsKnownBeforeTheFolderExists() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("FullDisk-\(UUID().uuidString)/agent/edit-journal.json")
        #expect(try #require(EditJournalIO.live.freeSpace(missing)) > 0)
        #expect(!isOnDisk(missing.deletingLastPathComponent().deletingLastPathComponent()), "asking makes nothing")
    }

    // MARK: The request that was refused

    /// What the owner does for a request while there is no room.
    private func refuse(_ event: EditSession.Event, _ host: Host) {
        for case .begin(let id, let prompt, _) in host.apply(event) {
            do { try host.disk.journal.begin(prompt: prompt); Issue.record("it started") } catch {
                _ = host.apply(.beginFailed(id, reason: error.localizedDescription))
            }
        }
    }

    private func pill(_ host: Host, isUnsaved: Bool = false) -> EditStatus? {
        EditPillContent.make(phase: host.session.phase, recoveryNotice: host.driver.recoveryNotice, interruptedPrompt: host.kept.text,
                             isRecoveryPending: host.driver.isRecoveryPending, isPromptUnsaved: isUnsaved)?.status
    }

    /// An edit is refused, the person leaves to make room, and iOS ends the app meanwhile. `isRetry`: it had been interrupted before.
    @Test(arguments: [true, false])
    func aRefusedRequestIsOfferedAgainAfterARelaunch(isRetry: Bool) async throws {
        let host = try Host(versions: 2)
        var io = EditJournalIO.live
        io.freeSpace = { _ in 1_000 }
        host.start(journalIO: io)
        #expect(await host.open())
        if isRetry {
            _ = host.apply(.submit("add a tip key"))
            _ = host.apply(.agentEnded(host.session.editID, .cancelled, sourceChanged: false))
            _ = host.apply(.restored(host.session.editID))
            #expect(host.session.phase == .failed(.interrupted) && host.kept.text == "add a tip key")
        }
        refuse(isRetry ? .retry : .submit("add a tip key"), host)
        #expect(saysToFreeSpace(host.session.phase) && host.session.canRetry)
        #expect(host.kept.text == "add a tip key")
        #expect(!EditLifecycle.forgetsKeptPrompt(whenPromptClosesWith: "", session: host.session), "Retry is still offered for it")

        host.restart(away: true)
        #expect(await host.driver.recoverAtBoot() == .ready(interruptedPrompt: nil))
        #expect(await host.open())
        #expect(host.kept.text == "add a tip key" && pill(host)?.actions == [.retry, .dismiss])
        #expect(host.session == EditSession() && !host.files.isJournalOnDisk && host.current == 1, "nothing starts by itself")
    }

    @Test func dismissingARefusedRequestForgetsIt() async throws {
        let host = try Host(versions: 2)
        var io = EditJournalIO.live
        io.freeSpace = { _ in 1_000 }
        host.start(journalIO: io)
        refuse(.submit("add a tip key"), host)
        #expect(host.kept.text == "add a tip key")
        _ = host.apply(.dismiss)
        #expect(host.kept.text == nil && host.session.phase == .idle)
    }

    /// With this little room even the request may not fit.
    @Test func aRefusedRequestThatCouldNotBeKeptSaysSo() async throws {
        let host = try Host(versions: 2)
        var io = EditJournalIO.live
        io.freeSpace = { _ in 1_000 }
        host.start(journalIO: io)
        refuse(.submit("add a tip key"), host)
        let detail = try #require(pill(host, isUnsaved: true)?.detail)
        #expect(detail.contains("free space") && detail.contains("retry before closing the app"), "\(detail)")
        #expect(host.session.offeredPrompt == "add a tip key", "it is what is saved again later")
    }

    @Test func aFullDiskIsRecognisedHoweverItIsReported() {
        let wrapped = CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
        for error in [POSIXError(.ENOSPC), CocoaError(.fileWriteOutOfSpace), wrapped] as [any Error] {
            #expect(PlainReason.words(for: "It couldn't be saved: \(PlainReason.text(of: error))")?.contains("free space") == true)
        }
        #expect(PlainReason.words(for: "It couldn't be saved: \(PlainReason.text(of: POSIXError(.EACCES)))") == "It couldn't be saved.")
    }
}
