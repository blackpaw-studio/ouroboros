// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

@Suite struct VersionStoreTests {
    // MARK: Saving, killed at every step

    /// Runs `work` again and again, dying one disk step later each time, until it survives. `check` sees the disk after
    /// each death.
    private func killAtEveryStep(setUp: (VersionFixture) throws -> Void, work: (VersionStore, VersionFixture) throws -> Void,
                                 check: (VersionFixture) throws -> Void, atLeast fewest: Int = 4) throws {
        var steps = 0
        while true {
            let f = try VersionFixture()
            defer { f.cleanUp() }
            try setUp(f)
            let disk = DyingDisk(stepsBeforeDeath: steps)
            try? work(f.reopened(io: disk.io), f)
            guard disk.died else { break }
            try check(f)
            steps += 1
            try #require(steps < 100)
        }
        #expect(steps >= fewest, "the work was really interrupted")
    }

    @Test func aSaveKilledAtAnyStepLeavesTheOldVersionAndNoHalfCandidate() throws {
        try killAtEveryStep(setUp: { try $0.add(0); try $0.setSource("source 1") }, work: { store, f in
            try store.saveCandidate(f.draft(build: 1, parent: 0))
        }, check: { f in
            let reopened = f.reopened()
            reopened.sweep()
            #expect(reopened.current(installedBuild: 0) == 0)
            #expect(reopened.usable().map(\.number) == [0])
            #expect(!isOnDisk(f.candidate) || reopened.record(for: .candidate)?.prompt == "prompt 1")
            #expect(f.leftovers().isEmpty)
        })
    }

    @Test func replacingAStaleCandidateNeverLeavesAHalfOne() throws {
        try killAtEveryStep(setUp: { try $0.add(0); try $0.store.saveCandidate($0.draft(build: 1, parent: 0)) }, work: { store, f in
            try store.saveCandidate(f.draft(build: 2, parent: 0))
        }, check: { f in
            #expect(!isOnDisk(f.candidate) || ["prompt 1", "prompt 2"].contains(f.reopened().record(for: .candidate)?.prompt))
        })
    }

    @Test func aPromoteKilledAtAnyStepIsOldOrNewAndCanBeRepeated() throws {
        try killAtEveryStep(setUp: { f in
            try f.add(0)
            try f.add(1)
            try f.setSource("source 2")
            try f.store.saveCandidate(f.draft(build: 2, parent: 1))
        }, work: { store, _ in try store.promote(as: 2) }, check: { f in
            let reopened = f.reopened()
            let current = try #require(reopened.current(installedBuild: 2))
            #expect([1, 2].contains(current))
            #expect(reopened.record(for: .version(current)) != nil)

            try reopened.promote(as: 2)
            reopened.sweep()
            #expect(reopened.usable().map(\.number) == [0, 1, 2] && reopened.current(installedBuild: nil) == 2)
            #expect(!isOnDisk(f.candidate))
            #expect(f.leftovers().isEmpty)
        }, atLeast: 3)
    }

    // MARK: Promoting

    @Test func promotingTwiceGivesOneVersion() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.add(0)
        try f.store.saveCandidate(f.draft(build: 1, parent: 0))
        try f.store.promote(as: 1)
        try f.store.promote(as: 1)
        #expect(f.store.usable().map(\.number) == [0, 1])
        #expect(try f.store.nextNumber() == 2)
    }

    @Test func aPromoteNeverOverwritesAVersion() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.add(0)
        try f.add(1)
        try f.store.saveCandidate(f.draft(build: 9, parent: 1))
        #expect(throws: VersionStoreError.numberTaken(1)) { try f.store.promote(as: 1) }
        #expect(f.store.record(for: .version(1))?.prompt == "prompt 1")
        #expect(f.store.record(for: .candidate)?.prompt == "prompt 9")
    }

    @Test func promotingWithNothingSavedFails() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        #expect(throws: VersionStoreError.notFound(.candidate)) { try f.store.promote(as: 0) }
        #expect(f.store.current(installedBuild: nil) == nil)
    }

    @Test func aDiscardedCandidateLeavesItsNumberFree() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.add(0)
        try f.store.saveCandidate(f.draft(build: 1, parent: 0))
        try f.store.discardCandidate()
        try f.store.discardCandidate()
        #expect(!isOnDisk(f.candidate))
        #expect(try f.store.nextNumber() == 1)
    }

    // MARK: A promote that never finished

    /// The store with versions 0 and 1, and 2 moved into place by a promote that couldn't write the state.
    private func withLeftover(_ body: (VersionFixture) throws -> Void) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.add(0)
        try f.add(1)
        try f.store.saveCandidate(f.draft(build: 2, parent: 1))
        #expect(f.store.location(of: 2) == .unfinished(.candidate))
        f.promoteOnFullDisk(as: 2)
        try #require(!isOnDisk(f.candidate) && isOnDisk(f.entry(2)))
        try body(f)
    }

    /// With `state.json` lost as well, the entry itself still says it was never finished.
    @Test(arguments: [false, true])
    func anUnfinishedPromoteIsNotHistoryAndCanBeRejected(stateLost: Bool) throws {
        try withLeftover { f in
            if stateLost { try FileManager.default.removeItem(at: f.stateFile) }
            #expect(f.store.usable().map(\.number) == [0, 1])
            #expect(f.store.current(installedBuild: 2) == 1)
            #expect(try f.store.nextNumber() == 2)
            #expect(f.store.location(of: 2) == .unfinished(.version(2)))
            #expect(f.store.location(of: 1) == .saved)
            #expect(f.store.location(of: 7) == nil)
            #expect(textOnDisk(try f.store.app(for: .version(2)).appendingPathComponent("Calc")) == "binary 2", "its check can run again")
            #expect(throws: VersionStoreError.notFound(.version(2))) { try f.store.setCurrent(2) }

            try f.store.discardCandidate()
            #expect(!isOnDisk(f.entry(2)))
            #expect(f.store.location(of: 2) == nil)
            #expect(f.store.usable().map(\.number) == [0, 1])
            #expect(f.leftovers().isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func anUnfinishedPromoteCanBeFinished(stateLost: Bool) throws {
        try withLeftover { f in
            if stateLost { try FileManager.default.removeItem(at: f.stateFile) }
            try f.store.promote(as: 2)
            #expect(f.store.location(of: 2) == .saved)
            try FileManager.default.removeItem(at: f.stateFile)
            #expect(f.store.usable().map(\.number) == [0, 1, 2], "a finished one survives losing the state later")
        }
    }

    @Test func goingBackDoesNotMakeALeftoverHistory() throws {
        for stateLost in [false, true] {
            try withLeftover { f in
                if stateLost { try FileManager.default.removeItem(at: f.stateFile) }
                try f.store.setCurrent(0)
                #expect(f.store.usable().map(\.number) == [0, 1])
                #expect(f.store.location(of: 2) == .unfinished(.version(2)))
            }
        }
    }

    /// Nobody called `discardCandidate`, and the next edit goes ahead under any free number.
    @Test(arguments: [(2, false), (2, true), (3, false), (3, true)])
    func aForgottenLeftoverNeverBecomesHistory(number: Int, stateLost: Bool) throws {
        try withLeftover { f in
            if stateLost { try FileManager.default.removeItem(at: f.stateFile) }
            try f.store.saveCandidate(f.draft(build: 30, parent: 1))
            #expect(f.store.location(of: 2) == .unfinished(.candidate))
            #expect(!isOnDisk(f.entry(2)), "there is never more than one unfinished version")
            try f.store.promote(as: number)
            #expect(f.store.usable().map(\.record.prompt) == ["prompt 0", "prompt 1", "prompt 30"])
            #expect(f.numbersOnDisk() == [0, 1, number])
        }
    }

    @Test func aPromoteStopsWhenAForgottenLeftoverCannotBeRemoved() throws {
        try withLeftover { f in
            // As if an older build had saved the candidate without clearing the leftover.
            try FileManager.default.copyItem(at: f.entry(1), to: f.candidate)
            let leftover = f.entry(2).path
            var io = VersionStoreIO.live
            io.move = { if $0.path == leftover { throw DiskDied() }; try VersionStoreIO.live.move($0, $1) }
            #expect(throws: DiskDied.self) { try f.reopened(io: io).promote(as: 3) }
            #expect(f.store.usable().map(\.number) == [0, 1])
        }
    }

    @Test func aPromoteKilledAtAnyStepCanBeAbandoned() throws {
        try killAtEveryStep(setUp: { f in
            try f.add(0)
            try f.store.saveCandidate(f.draft(build: 1, parent: 0))
        }, work: { store, _ in try store.promote(as: 1) }, check: { f in
            let reopened = f.reopened()
            reopened.sweep()
            let finished = reopened.location(of: 1) == .saved
            try reopened.discardCandidate()
            #expect(reopened.current(installedBuild: 1) == (finished ? 1 : 0))
            #expect(f.numbersOnDisk() == (finished ? [0, 1] : [0]))
            try FileManager.default.removeItem(at: f.stateFile)
            #expect(reopened.usable().map(\.number) == (finished ? [0, 1] : [0]), "the sweep settled it for good")
        }, atLeast: 2)
    }

    @Test func goingBackKilledAtAnyStepIsOldOrNew() throws {
        try killAtEveryStep(setUp: { for n in 0...2 { try $0.add(n) } }, work: { store, _ in try store.setCurrent(0) }, check: { f in
            #expect([0, 2].contains(f.reopened().current(installedBuild: nil)))
            #expect(f.reopened().usable().map(\.number) == [0, 1, 2])
        }, atLeast: 1)
    }

    @Test func aDiscardKilledAtAnyStepCanBeRepeated() throws {
        try killAtEveryStep(setUp: { try $0.add(0); try $0.store.saveCandidate($0.draft(build: 1, parent: 0)) },
                            work: { store, _ in try store.discardCandidate() }, check: { f in
            #expect(!isOnDisk(f.candidate) || f.reopened().record(for: .candidate) != nil)
            try f.reopened().discardCandidate()
            f.reopened().sweep()
            #expect(!isOnDisk(f.candidate) && f.leftovers().isEmpty)
            #expect(f.reopened().usable().map(\.number) == [0])
        }, atLeast: 2)
    }

    @Test func replacingADataCopyKilledAtAnyStepIsOldNewOrNoneAndCanBeRepeated() throws {
        try killAtEveryStep(setUp: { f in
            try f.store.saveCandidate(f.draft(build: 0))
            try f.store.saveData(from: try f.makeContainer(["tape": "old"]))
        }, work: { store, f in try store.saveData(from: try f.makeContainer(["tape": "new"])) }, check: { f in
            let tape = { f.reopened().data(for: .candidate).map { textOnDisk($0.appendingPathComponent("tape")) } }
            #expect([nil, "old", "new"].contains(tape()))
            #expect(f.reopened().record(for: .candidate) != nil)
            f.reopened().sweep()
            try f.reopened().saveData(from: try f.makeContainer(["tape": "new"]))
            #expect(tape() == "new")
            #expect(f.leftovers().isEmpty)
        }, atLeast: 3)
    }

    // MARK: Repairing

    /// Version 3 of 0 to 3, with data and a picture, current and damaged in the given way.
    private func withDamagedCurrent(_ damage: (VersionFixture) throws -> Void, _ body: (VersionFixture) throws -> Void) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...2 { try f.add(n) }
        try f.setSource("source 3")
        try f.store.saveCandidate(f.draft(build: 3, parent: 1))
        try f.store.saveData(from: try f.makeContainer(["tape": "tape 3"]))
        try f.store.savePicture(Data("picture 3".utf8), .full, for: .candidate)
        try f.store.promote(as: 3)
        try damage(f)
        try #require(f.store.record(for: .version(3)) == nil)
        try body(f)
    }

    private func expectWhole(_ f: VersionFixture, prompt: String = "prompt 3", parent: Int = 1) throws {
        let record = try #require(f.reopened().record(for: .version(3)))
        #expect(record.prompt == prompt && record.parent == parent)
        #expect(textOnDisk(try f.store.app(for: .version(3)).appendingPathComponent("Calc")) == "binary 3")
        #expect(f.store.data(for: .version(3)).flatMap { textOnDisk($0.appendingPathComponent("tape")) } == "tape 3")
        #expect(f.store.picture(.full, for: .version(3)).flatMap(textOnDisk) == "picture 3")
        #expect(f.numbersOnDisk() == [0, 1, 2, 3])
        #expect(f.store.current(installedBuild: nil) == 3)
    }

    /// A draft of the same build that knows nothing about the version.
    private func bareDraft(_ f: VersionFixture, build: Int = 3) throws -> VersionDraft {
        VersionDraft(prompt: "unknown", summary: "", date: .distantPast, parent: 2, app: try f.makeApp(build: build))
    }

    @Test func repairingTheAppKeepsTheVersionsRecordDataAndPictures() throws {
        try withDamagedCurrent({ try FileManager.default.removeItem(at: $0.app(3)) }) { f in
            try f.setSource("unfinished edit")
            try f.store.repair(3, with: bareDraft(f))
            try expectWhole(f)
            try f.store.restoreSource(.version(3))
            #expect(try f.source() == "source 3", "the version's own source was kept")
        }
    }

    @Test func aDifferentBuildIsRefusedAndChangesNothing() throws {
        try withDamagedCurrent({ try Data("x".utf8).write(to: $0.app(3).appendingPathComponent("Calc")) }) { f in
            #expect(throws: VersionStoreError.wrongBuild(3)) { try f.store.repair(3, with: bareDraft(f, build: 4)) }
            #expect(textOnDisk(f.app(3).appendingPathComponent("Calc")) == "x")
        }
    }

    @Test func anUnreadableRecordIsReplacedByTheDrafts() throws {
        try withDamagedCurrent({ try Data("{".utf8).write(to: $0.entry(3).appendingPathComponent("version.json")) }) { f in
            try f.store.repair(3, with: bareDraft(f))
            try expectWhole(f, prompt: "unknown", parent: 2)
        }
    }

    @Test func aLostSourceIsTakenFromTheProjectOnlyWhenAsked() throws {
        try withDamagedCurrent({ try FileManager.default.removeItem(at: $0.entry(3).appendingPathComponent("source")) }) { f in
            #expect(throws: VersionStoreError.damaged(.version(3))) { try f.store.repair(3, with: bareDraft(f)) }
            try f.store.repair(3, with: bareDraft(f), replacingSource: true)
            try expectWhole(f)
            #expect(try !f.store.sourceChanged(since: .version(3)))
        }
    }

    @Test func aCurrentVersionThatIsGoneAltogetherCanBeRepaired() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...2 { try f.add(n) }
        try FileManager.default.removeItem(at: f.entry(2))
        try f.store.repair(2, with: f.draft(build: 2, parent: 1), replacingSource: true)
        #expect(f.store.usable().map(\.number) == [0, 1, 2])
    }

    @Test func onlyASavedVersionCanBeRepaired() throws {
        try withLeftover { f in
            try FileManager.default.removeItem(at: f.entry(0))
            for n in [0, 2, 9] {  // lost and not current, unfinished, never existed
                #expect(throws: VersionStoreError.notFound(.version(n))) { try f.store.repair(n, with: f.draft(build: n), replacingSource: true) }
            }
        }
    }

    @Test func aRepairKilledAtAnyStepKeepsTheRestAndCanBeRepeated() throws {
        try killAtEveryStep(setUp: { f in
            try f.add(0)
            try f.store.saveCandidate(f.draft(build: 1, parent: 0))
            try f.store.saveData(from: try f.makeContainer(["tape": "tape"]))
            try f.store.promote(as: 1)
            try FileManager.default.removeItem(at: f.app(1))
            try FileManager.default.removeItem(at: f.entry(1).appendingPathComponent("source/order.json"))
        }, work: { store, f in try store.repair(1, with: f.draft(build: 1, parent: 7), replacingSource: true) }, check: { f in
            f.reopened().sweep()
            #expect(f.reopened().current(installedBuild: nil) == 1)
            try f.reopened().repair(1, with: f.draft(build: 1, parent: 7), replacingSource: true)
            #expect(f.reopened().record(for: .version(1))?.parent == 0)
            #expect(f.reopened().data(for: .version(1)).flatMap { textOnDisk($0.appendingPathComponent("tape")) } == "tape")
            #expect(f.leftovers().isEmpty)
        })
    }

    /// Only its source is damaged. The app is the only copy there is, and is already the right one.
    @Test func repairingTheSourceNeverRisksTheAppAndKeepsWhatWasLeftOfTheSource() throws {
        try killAtEveryStep(setUp: { f in
            try f.add(0)
            try FileManager.default.removeItem(at: f.entry(0).appendingPathComponent("source/order.json"))
            try f.setSource("the project's")
        }, work: { store, f in
            try store.repair(0, with: VersionDraft(prompt: "", summary: "", date: .distantPast, parent: nil, app: f.app(0)), replacingSource: true)
        }, check: { f in
            f.reopened().sweep()
            #expect(textOnDisk(f.app(0).appendingPathComponent("Calc")) == "binary 0")
            #expect(f.sourcesLeft(of: 0).contains("source 0"))
        }, atLeast: 2)
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.add(0)
        for lost in ["the first repair", "the second"] {
            try FileManager.default.removeItem(at: f.entry(0).appendingPathComponent("source/order.json"))
            try f.setSource(lost)
            try f.store.repair(0, with: f.draft(build: 0), replacingSource: true)
        }
        try f.store.restoreSource(.version(0))
        #expect(try f.source() == "the second")
        #expect(f.sourcesLeft(of: 0) == ["source 0", "the first repair", "the second"])
    }

    @Test func goingBackFromADamagedVersionStillUsesWhatItWasMadeFrom() throws {
        try withDamagedCurrent({ try FileManager.default.removeItem(at: $0.app(3)) }) { f in
            #expect(f.store.readableRecord(for: .version(3))?.prompt == "prompt 3")
            #expect(f.store.previous(of: 3) == 1)
        }
    }

    // MARK: Nothing is removed

    @Test func sixtyPromotesKeepAllSixtyVersions() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0..<60 { try f.add(n) }
        try f.store.setCurrent(5)
        f.store.sweep()
        #expect(f.store.usable().map(\.record.prompt) == (0..<60).map { "prompt \($0)" })
        #expect(f.leftovers().isEmpty)
    }

    @Test func numbersAreNotReusedAfterALostStateOrVersion() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...2 { try f.add(n) }
        try FileManager.default.removeItem(at: f.stateFile)
        #expect(try f.store.nextNumber() == 3)
        // The newest entry gone altogether: the state still remembers its number was used.
        try f.add(3)
        try FileManager.default.removeItem(at: f.entry(3))
        #expect(try f.store.nextNumber() == 4)
        try f.store.saveCandidate(f.draft(build: 99))
        #expect(throws: VersionStoreError.numberTaken(1)) { try f.store.promote(as: 1) }
    }

    /// `state.json` is older than the versions, as after putting a copy of that one file back. The next edit clears what an
    /// interrupted promote left, and a finished version isn't that.
    @Test func aStateFromBeforeAVersionNeverCostsThatVersion() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...2 { try f.add(n) }
        try f.setState(current: 0, next: 1)
        f.store.sweep()
        #expect(f.store.usable().map(\.number) == [0, 1, 2])
        try f.store.discardCandidate()
        let next = try f.store.nextNumber()
        try f.store.saveCandidate(f.draft(build: 30, parent: 0))
        try f.store.promote(as: next)
        #expect(f.store.usable().map(\.record.prompt) == ["prompt 0", "prompt 1", "prompt 2", "prompt 30"])
    }

    /// Every write fails with a full disk, whatever the store is asked to do.
    @Test func aFullDiskRemovesNoVersion() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...3 { try f.add(n) }
        let container = try f.makeContainer(["tape": "1+1"]), full = f.reopened(io: .full)
        full.sweep()
        try? full.saveCandidate(f.draft(build: 4, parent: 3))
        try? full.saveData(from: container)
        try? full.promote(as: 4)
        try? full.setCurrent(1)
        try? full.discardCandidate()
        try? FileManager.default.removeItem(at: f.app(3))
        try? full.repair(3, with: f.draft(build: 3, parent: 2), replacingSource: true)
        f.reopened().sweep()
        #expect(f.store.usable().map(\.number) == [0, 1, 2] && f.numbersOnDisk() == [0, 1, 2, 3])
        try f.store.repair(3, with: f.draft(build: 3, parent: 2))
        #expect(f.store.record(for: .version(3))?.prompt == "prompt 3", "there is room again")
    }

    // MARK: Damage

    @Test(arguments: ["wrong hash", "no app", "bad record", "linked app", "linked entry",
                      "no source", "no order.json", "no meta.json", "no settings.json", "no ContentView.swift"])
    func aDamagedVersionIsHiddenAndNeverHandedOut(_ damage: String) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.add(0)
        try f.add(1)
        let fm = FileManager.default
        let app = f.entry(1).appendingPathComponent("app/\(VersionFixture.bundleID).app")
        let aside = f.root.appendingPathComponent("aside")
        switch damage {
        case "wrong hash": try Data("other".utf8).write(to: app.appendingPathComponent("Calc"))
        case "no app": try fm.removeItem(at: app)
        case "bad record": try Data("{".utf8).write(to: f.entry(1).appendingPathComponent("version.json"))
        case "linked app":
            try fm.moveItem(at: app, to: aside)
            try fm.createSymbolicLink(at: app, withDestinationURL: aside)
        case "no source": try fm.removeItem(at: f.entry(1).appendingPathComponent("source"))
        case _ where damage.hasPrefix("no "): try fm.removeItem(at: f.entry(1).appendingPathComponent("source/\(damage.dropFirst(3))"))
        default:
            try fm.moveItem(at: f.entry(1), to: aside)
            try fm.createSymbolicLink(at: f.entry(1), withDestinationURL: aside)
        }
        #expect(f.store.usable().map(\.number) == [0])
        #expect(throws: VersionStoreError.damaged(.version(1))) { try f.store.app(for: .version(1)) }
        #expect(throws: VersionStoreError.damaged(.version(1))) { try f.store.setCurrent(1) }
        #expect(f.store.current(installedBuild: nil) == 1, "the state still says which version is running")
        f.store.sweep()
        #expect(isOnDisk(f.entry(1)), "nothing removes it")
    }

    @Test func aLostStateIsWorkedOutFromTheInstalledBuildElseTheNewest() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...3 { try f.add(n) }
        for lost in [Data("junk".utf8), nil] {
            if let lost { try lost.write(to: f.stateFile) } else { try FileManager.default.removeItem(at: f.stateFile) }
            #expect(f.store.current(installedBuild: 2) == 2)
            #expect(f.store.current(installedBuild: 77) == 3)
            #expect(f.store.current(installedBuild: nil) == 3)
        }
        try Data("other".utf8).write(to: f.entry(3).appendingPathComponent("app/\(VersionFixture.bundleID).app/Calc"))
        #expect(f.store.current(installedBuild: 3) == 2, "a damaged version is never chosen")
    }

    @Test func anAppWithoutAPlainExecutableIsNotSaved() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let draft = try f.draft(build: 0)
        let executable = draft.app.appendingPathComponent("Calc")
        try FileManager.default.removeItem(at: executable)
        try FileManager.default.createSymbolicLink(atPath: executable.path, withDestinationPath: "/bin/ls")
        #expect(throws: VersionStoreError.unusableApp) { try f.store.saveCandidate(draft) }
        #expect(!isOnDisk(f.candidate) && f.leftovers().isEmpty)
    }

    // MARK: Contents

    @Test func aVersionGivesBackItsAppAndSource() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.add(0)
        try f.add(1)
        let record = try #require(f.store.record(for: .version(1)))
        #expect(record.prompt == "prompt 1" && record.summary == "summary 1" && record.parent == 0 && record.buildNumber == 1)
        #expect(textOnDisk(try f.store.app(for: .version(1)).appendingPathComponent("Calc")) == "binary 1")

        #expect(try f.store.sourceChanged(since: .version(0)))
        try f.store.restoreSource(.version(0))
        #expect(try f.source() == "source 0")
        #expect(try !f.store.sourceChanged(since: .version(0)))
    }

    @Test func goingBackKeepsEveryVersionAndTheNextNumber() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...3 { try f.add(n) }
        try f.store.setCurrent(1)
        #expect(f.reopened().current(installedBuild: 3) == 1)
        #expect(f.store.usable().map(\.number) == [0, 1, 2, 3])
        #expect(try f.store.nextNumber() == 4)
    }

    @Test func picturesAndDataFollowTheCandidateIntoItsVersion() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer(["Documents/tape.json": "tape"])
        try f.store.saveCandidate(f.draft(build: 0))
        try f.store.saveData(from: container)
        try f.put("newer", at: "Documents/tape.json", in: container)
        try f.store.saveData(from: container)
        try f.store.savePicture(Data("blank".utf8), .full, for: .candidate)
        try f.store.promote(as: 0)
        #expect(throws: VersionStoreError.notFound(.candidate)) { try f.store.savePicture(Data("late".utf8), .full, for: .candidate) }
        #expect(!isOnDisk(f.candidate))
        try f.store.savePicture(Data("drawn".utf8), .full, for: .version(0))

        #expect(textOnDisk(try #require(f.store.picture(.full, for: .version(0)))) == "drawn")
        #expect(f.store.picture(.thumbnail, for: .version(0)) == nil)
        let data = try #require(f.store.data(for: .version(0)))
        #expect(textOnDisk(data.appendingPathComponent("Documents/tape.json")) == "newer")
        #expect(f.leftovers().isEmpty)
    }

    @Test func aFailedDataCopyLeavesNoHalfCopy() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.store.saveCandidate(f.draft(build: 0))
        let container = try f.makeContainer(["Documents/tape.json": "tape"])
        var io = VersionStoreIO.live
        io.copyTree = { _, destination, _ in try VersionStoreIO.live.createDirectory(destination); throw DiskDied() }
        #expect(throws: DiskDied.self) { try f.reopened(io: io).saveData(from: container) }
        #expect(f.store.data(for: .candidate) == nil)
        #expect(f.leftovers().isEmpty)
    }
}

private extension VersionFixture {
    /// The calculator's code in every copy of a version's source, whole or damaged.
    func sourcesLeft(of n: Int) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: entry(n).path)) ?? []
        return Set(names.filter { $0.hasPrefix("source") }.compactMap { textOnDisk(entry(n).appendingPathComponent("\($0)/ContentView.swift")) })
    }

    /// Whole version folders, finished or not.
    func numbersOnDisk() -> [Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: storeRoot.appendingPathComponent("versions").path)) ?? []
        return names.compactMap(Int.init).sorted()
    }
}
