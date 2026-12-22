// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// Going back, other data and opening anyway, each dying at every disk step it makes, then reopened.
extension RecoveryRunTests {
    private static let before = "1+1"

    private func tape(_ folder: URL?) -> String? { folder.flatMap { textOnDisk($0.appendingPathComponent("Documents/tape.json")) } }

    /// Everything the driver does on disk to go back to version 1. The version changes the data each time it runs.
    private func goBack(_ disk: CalculatorDisk, _ f: CalculatorFixture, onItsOwnData: Bool) throws {
        try disk.journal.beginGoingBack(to: 1)
        try disk.goBack()
        try f.setTape("ran once")
        if onItsOwnData {
            #expect(try disk.giveVersionItsData())
            #expect(try f.tape() == "own")
            try f.setTape("ran on its own")
            #expect(try disk.giveVersionItsData() == false, "never a third time")
        }
        try disk.journal.markProving()
        try disk.keepVersionInFlight()
    }

    /// It ends as it was, or at the version gone back to once that had drawn. The data is as that version left it, unless other
    /// data was tried: then it is exactly as it was before.
    @Test(arguments: [false, true])
    func dyingAnywhereWhileGoingBackEndsAtOneVersionOrTheOther(onItsOwnData: Bool) async throws {
        var ends: Set<Int> = []
        try await dyingAtEveryStep({ f in
            try f.withVersions()
            try f.files.put("own", at: "Documents/tape.json", in: f.files.entry(1).appendingPathComponent("data"))
        }) { f, dying, steps in
            try? goBack(f.disk(dying), f, onItsOwnData: onItsOwnData)
            let left = f.journal.read()?.replacedData == nil ? try f.tape() : Self.before
            if dying.died, steps % 3 == 0 { _ = await reopen(f, DyingDisk(stepsBeforeDeath: steps / 3), offered: Box([])) }
            guard case .ready(let ready) = await reopen(f, offered: Box([])) else { Issue.record("failed after \(steps)"); return }
            let end = try #require(f.store.current(installedBuild: nil))
            #expect(ready.prompt == nil && (ready.notice == nil || ready.notice == .usingEarlierData && end == 1 && onItsOwnData), "after \(steps)")
            ends.insert(end)
            let row = end == 3 ? Row(name: "as it was", setUp: { _ in }, tape: left ?? "none")
                : Row(name: "gone back", setUp: { _ in }, version: 1, build: 11, source: "source 1", tape: onItsOwnData ? "ran on its own" : "ran once")
            try expectAgreement(f, row, "after \(steps)")
            let replaced = f.store.replacedData
            if end == 1 || left != Self.before { #expect(tape(replaced.latest(usedBy: 3).flatMap(replaced.data)) == Self.before, "kept, after \(steps)") }
            #expect(tape(f.store.data(for: .version(1))) == "own", "a version keeps its own copy")
        }
        #expect(ends == [1, 3])
    }

    /// The last good version crashes on what the failed edit left, and gets the data from before it.
    @Test func dyingAnywhereWhileTheCurrentVersionGetsItsDataLosesNeitherCopy() async throws {
        try await dyingAtEveryStep({ f in
            try Self.emptied(f)
            _ = await reopen(f, offered: Box([]))   // undone: version 3 is back, on the emptied tape
        }) { f, dying, steps in
            let disk = f.disk(dying)
            if (try? disk.giveCurrentItsData()) == true {
                #expect(try f.tape() == Self.before)
                try? disk.journal.markProving()
                if (try? disk.keepVersionInFlight()) != nil { disk.dropFailedVersion() }
            }
            let hadBegun = f.journal.read()?.kind == .retryData
            guard case .ready = await reopen(f, offered: Box([])) else { Issue.record("failed after \(steps)"); return }
            let found = try f.tape()
            #expect(found == "" || found == Self.before, "after \(steps)")
            let copies = f.store.replacedData.stamps().map { tape(f.store.replacedData.data($0)) } + [tape(f.store.data(for: .candidate))]
            #expect(found == Self.before || copies.contains(Self.before), "after \(steps)")
            try expectAgreement(f, Row(name: "current", setUp: { _ in }, tape: found ?? "none"), "after \(steps)")

            // Once, or a copy that takes the app down would be tried for ever.
            if hadBegun, found == "" {
                #expect(try f.disk().giveCurrentItsData() == false, "after \(steps)")
            } else if found == "" {
                #expect(try f.disk().giveCurrentItsData(), "after \(steps)")
                #expect(try f.tape() == Self.before && f.journal.read()?.kind == .retryData)
            }
        }
    }

    @Test func theCurrentVersionGetsNoDataUnlessAnEditOfItJustFailed() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.emptied(f)
        #expect(throws: (any Error).self, "not while it is in flight") {
            guard try f.disk().giveCurrentItsData() else { throw DiskDied() }
        }
        _ = await reopen(f, offered: Box([]))
        try f.setTape(Self.before)
        #expect(try f.disk().giveCurrentItsData() == false, "the same data can't help")
        try f.setTape("newer")
        f.disk().dropFailedVersion()   // the version has drawn since
        #expect(try f.disk().giveCurrentItsData() == false && f.tape() == "newer")
    }

    // MARK: Opening anyway

    /// The new version is installed, the journal is garbled, and the last good version's app is lost.
    private nonisolated static func stuck(_ f: CalculatorFixture) throws {
        try swapped(f)
        try f.garbleJournal()
        try Data("rotten".utf8).write(to: f.files.app(3).appendingPathComponent("Calc"))
    }

    private func reopenWithNoRebuild(_ f: CalculatorFixture) async -> RecoveryRun.Outcome {
        await RecoveryRun(disk: f.disk(), stopGuest: { true }, rebuild: { throw DiskDied() }, offer: { _ in }).run(isLive: false)
    }

    @Test func dyingAnywhereWhileOpeningAnywayLosesNoJournalAndSavesOneVersion() async throws {
        try await dyingAtEveryStep(Self.stuck) { f, dying, steps in
            let disk = f.disk(dying)
            if (try? disk.journal.beginOpeningAnyway()) != nil, (try? disk.journal.markProving()) != nil { _ = try? disk.keepVersionInFlight() }

            let folder = f.journalFile.deletingLastPathComponent()
            let journals = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("edit-journal") }
            #expect(journals.contains { textOnDisk(folder.appendingPathComponent($0)) == "garbled" }, "after \(steps)")

            // Replacing the failed version is two renames. A death between them loses the only copy of its source.
            let hasSource = f.store.source(ofBuild: 14) != nil
            // Until something is undone the one on disk is still the new version's.
            let hadDrawn = f.journal.read().map { $0.kind == .openAnyway && $0.phase == .proving } ?? false
            if f.store.current(installedBuild: nil) == 3 {
                // If it had drawn it is checked once more. Either way nothing is saved yet.
                switch await reopenWithNoRebuild(f) {
                case .ready(let ready): #expect(hadDrawn && ready.isUnproven, "after \(steps)")
                case .damaged: #expect(!hadDrawn, "after \(steps)")
                case .failed(let reason): Issue.record("\(reason), after \(steps)")
                }
                #expect(f.store.current(installedBuild: nil) == 3, "after \(steps)")
                try f.journal.beginOpeningAnyway()
                #expect(try f.disk().keepVersionInFlight() == (hasSource ? .changeKept : .sourceMayBeUnfinished), "after \(steps)")
            } else {
                guard case .ready = await reopenWithNoRebuild(f) else { Issue.record("stuck after \(steps)"); return }
            }
            try expectAgreement(f, Row(name: "saved", setUp: { _ in }, version: 4, build: 14,
                                       source: hasSource || hadDrawn ? "source 4" : "source 3", tape: "1+1, 2+2", count: 4), "after \(steps)")
        }
    }

    /// An install was cut short, so the untouched copy isn't of what is installed. A saved version of that build is.
    @Test func whatIsInstalledMayBeASavedVersionAlready() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.stuck(f)
        try f.install(12)
        let pristine = try #require(f.installer.calculatorState(bundleId: VersionFixture.bundleID).pristine)
        try FileManager.default.removeItem(at: pristine)
        try f.journal.beginOpeningAnyway()
        try f.disk().keepVersionInFlight()
        try expectAgreement(f, Row(name: "saved", setUp: { _ in }, version: 2, build: 12, source: "source 2", tape: "1+1, 2+2", count: 3), "once")
    }

    @Test func journalsSetAsideNeverReplaceEachOther() throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try f.withVersions()
        for text in ["first", "second"] {
            try Data(text.utf8).write(to: f.journalFile)
            try f.journal.beginOpeningAnyway()
            try f.journal.beginOpeningAnyway()   // a second try of the same
            try f.journal.clear()
        }
        let folder = f.journalFile.deletingLastPathComponent()
        #expect(textOnDisk(folder.appendingPathComponent("edit-journal.damaged")) == "first")
        #expect(textOnDisk(folder.appendingPathComponent("edit-journal-2.damaged")) == "second")
        #expect(!isOnDisk(folder.appendingPathComponent("edit-journal-3.damaged")))
    }
}
