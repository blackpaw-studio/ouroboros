// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// Every row of the reopening table on a real disk with the real installer: reopen, die at every step of the recovery,
/// often die again, then reopen once more. However it went, the source, the installed app and the store agree.
@Suite struct RecoveryRunTests {
    struct Row: CustomTestStringConvertible, Sendable {
        let name: String
        /// Leaves the disk as a death would have.
        let setUp: @Sendable (CalculatorFixture) throws -> Void
        /// What is current, installed and in the project afterwards.
        var version = 3
        var build = 13
        var source = "source 3"
        var tape = "1+1"
        var prompt: String? = nil
        var notice: RecoveryNotice? = nil
        /// How many versions there are afterwards.
        var count = 4
        var testDescription: String { name }
    }

    // MARK: The rows

    private nonisolated static func edited(_ f: CalculatorFixture) throws {
        try f.withVersions()
        try f.journal.begin(prompt: "add a key")
        try f.setSource("source 4")
    }

    /// The swap is recorded and the new build, 14, is installed. It has changed the data.
    nonisolated static func swapped(_ f: CalculatorFixture) throws {
        try edited(f)
        try f.disk().recordSwap(to: f.files.makeApp(build: 14), summary: "Added a key.")
        try f.disk().saveDataBeforeFirstLaunch()
        try f.install(14)
        try f.setTape("1+1, 2+2")
    }

    /// Going back to version 1, with its own data copy in place of the current data.
    nonisolated static func wentBack(_ f: CalculatorFixture, _ phase: EditJournal.Phase, onItsOwnData: Bool = true, exchanged: Bool = true) throws {
        try f.withVersions()
        let old = try f.files.makeContainer(["Documents/tape.json": "old"])
        let kept = try f.store.replacedData.stageCopy(of: f.container, usedBy: 3)
        let stamp = onItsOwnData ? try f.store.replacedData.stage(old, for: f.container) : nil
        try f.setTape("1+1, changed by version 1")
        try f.journal.write(EditJournal(kind: .goBack, phase: phase, target: 1, prompt: "", previous: 3, replacedData: stamp, keptData: kept))
        try f.setSource("source 1")
        try f.install(11)
        if exchanged, let stamp { try f.store.replacedData.exchange(stamp, with: f.container) }
    }

    private nonisolated static func stepOne(_ f: CalculatorFixture, _ phase: StepOneJournal.Phase, installs: Bool = false) throws {
        try f.asStepOne()
        let checkpoint = try f.beginStepOneEdit()
        try f.setSource("source 4")
        if phase == .swapping { try f.keepStepOnePrevious(13) }
        if installs { try f.install(14) }
        try f.writeStepOneJournal(phase, checkpoint: checkpoint)
    }

    nonisolated static let rows: [Row] = [
        Row(name: "no journal") { try $0.withVersions() },
        Row(name: "editing", setUp: { try edited($0) }, prompt: "add a key"),
        Row(name: "editing, the new version already saved", setUp: {
            try edited($0)
            try $0.store.saveCandidate($0.files.draft(build: 14, parent: 3))
        }, prompt: "add a key"),
        Row(name: "swapping, nothing installed yet", setUp: {
            try edited($0)
            try $0.disk().recordSwap(to: $0.files.makeApp(build: 14), summary: "")
        }, prompt: "add a key"),
        Row(name: "swapping, half installed", setUp: {
            try swapped($0)
            try FileManager.default.removeItem(at: $0.installedApp)
        }, tape: "1+1, 2+2", prompt: "add a key"),
        Row(name: "swapping, installed", setUp: { try swapped($0) }, tape: "1+1, 2+2", prompt: "add a key"),
        Row(name: "proving", setUp: { try swapped($0); try $0.journal.markProving() },
            version: 4, build: 14, source: "source 4", tape: "1+1, 2+2", count: 5),
        Row(name: "proving, promoted but not yet current", setUp: {
            try swapped($0)
            try $0.journal.markProving()
            $0.files.promoteOnFullDisk(as: 4)
        }, version: 4, build: 14, source: "source 4", tape: "1+1, 2+2", count: 5),
        Row(name: "proving, promoted", setUp: { try swapped($0); try $0.journal.markProving(); try $0.store.promote(as: 4) },
            version: 4, build: 14, source: "source 4", tape: "1+1, 2+2", count: 5),
        Row(name: "swapping, promoted", setUp: { try swapped($0); try $0.store.promote(as: 4) },
            version: 4, build: 14, source: "source 4", tape: "1+1, 2+2", count: 5),
        Row(name: "going back, its data in place", setUp: { try wentBack($0, .swapping) }),
        Row(name: "going back, its data only staged", setUp: { try wentBack($0, .swapping, exchanged: false) }),
        Row(name: "going back, its data in place, undone after it had drawn", setUp: {
            try wentBack($0, .proving)
            try $0.journal.markFailed()
        }, notice: .entriesSetAside),
        Row(name: "going back, on the current data", setUp: { try wentBack($0, .swapping, onItsOwnData: false) }, tape: "1+1, changed by version 1"),
        Row(name: "going back, proving", setUp: { try wentBack($0, .proving) }, version: 1, build: 11, source: "source 1", tape: "old"),
        Row(name: "going back, state.json lost", setUp: {
            try wentBack($0, .swapping)
            try FileManager.default.removeItem(at: $0.files.stateFile)
        }),
        Row(name: "going back, proving, state.json lost", setUp: {
            try wentBack($0, .proving)
            try FileManager.default.removeItem(at: $0.files.stateFile)
        }, version: 1, build: 11, source: "source 1", tape: "old"),
        Row(name: "corrupt while editing", setUp: { try edited($0); try $0.garbleJournal() }, notice: .requestLost),
        Row(name: "corrupt while swapping", setUp: { try swapped($0); try $0.garbleJournal() }, tape: "1+1, 2+2", notice: .requestLost),

        Row(name: "step 1, no journal", setUp: { try $0.asStepOne() }, version: 0, count: 1),
        Row(name: "step 1, editing", setUp: { try stepOne($0, .editing) }, version: 0, prompt: "add a key", count: 1),
        Row(name: "step 1, swapping before the install", setUp: { try stepOne($0, .swapping) }, version: 0, prompt: "add a key", count: 1),
        Row(name: "step 1, swapping after the install", setUp: { try stepOne($0, .swapping, installs: true) },
            version: 0, prompt: "add a key", count: 1),
        Row(name: "step 1, swapping half installed", setUp: {
            try stepOne($0, .swapping, installs: true)
            try FileManager.default.removeItem(at: $0.installedApp)
        }, version: 0, prompt: "add a key", count: 1),
        Row(name: "step 1, done", setUp: { try stepOne($0, .done, installs: true) }, version: 0, build: 14, source: "source 4", count: 1),
    ]

    /// Opens the disk as a new process does, and keeps a version that had only to draw again.
    func reopen(_ f: CalculatorFixture, _ dying: DyingDisk? = nil, offered: Box<[String]>, rebuilds: Box<Int> = Box(0)) async -> RecoveryRun.Outcome {
        let disk = f.disk(dying)
        disk.sweep()
        let outcome = await RecoveryRun(disk: disk, stopGuest: { true }, rebuild: {
            rebuilds.value += 1
            return try f.files.makeApp(build: 20 + rebuilds.value)
        }, offer: { prompt in
            // Keeping it is a write too: a process that has died keeps nothing.
            if let dying, (try? dying.step()) == nil { return }
            offered.value.append(prompt)
        }).run(isLive: false)
        guard case .ready(let ready) = outcome, ready.isUnproven else { return outcome }
        do { try disk.keepVersionInFlight() } catch { return .failed("\(error)") }
        return outcome
    }

    /// Only ever touched by one test at a time.
    final class Box<Value>: @unchecked Sendable { var value: Value; init(_ value: Value) { self.value = value } }

    func expectAgreement(_ f: CalculatorFixture, _ row: Row, _ context: String) throws {
        let comment = Comment(rawValue: "\(row.name), \(context)")
        #expect(f.store.current(installedBuild: nil) == row.version, comment)
        #expect(f.store.record(for: .version(row.version)) != nil, comment)
        #expect(f.store.usable().count == row.count, comment)
        #expect(f.installedBuild() == row.build, comment)
        #expect(f.installedBinary() == f.storedBinary(row.version), comment)
        #expect(try f.source() == row.source && f.store.sourceChanged(since: .version(row.version)) == false, comment)
        #expect(try f.tape() == row.tape, comment)
        #expect(f.journal.read() == nil && !f.isJournalOnDisk, comment)
    }

    /// Runs `work` on a fresh copy of what `setUp` makes, dying one disk step later each time, until it survives.
    func dyingAtEveryStep(_ setUp: (CalculatorFixture) async throws -> Void,
                                  _ work: (CalculatorFixture, DyingDisk, _ steps: Int) async throws -> Void) async throws {
        let original = try CalculatorFixture(); defer { original.cleanUp() }
        try await setUp(original)
        for steps in 0..<100 {
            let f = try CalculatorFixture(copying: original); defer { f.cleanUp() }
            let dying = DyingDisk(stepsBeforeDeath: steps)
            try await work(f, dying, steps)
            if !dying.died { return }
        }
        Issue.record("it never got to the end")
    }

    // MARK: The tests

    @Test(arguments: rows)
    func everyRowEndsWithEverythingAgreeing(row: Row) async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try row.setUp(f)
        let offered = Box<[String]>([]), rebuilds = Box(0)
        guard case .ready(let ready) = await reopen(f, offered: offered, rebuilds: rebuilds) else { Issue.record("failed"); return }

        try expectAgreement(f, row, "once")
        #expect(ready.prompt == row.prompt && offered.value == [row.prompt].compactMap { $0 })
        #expect(ready.notice == row.notice)
        #expect(rebuilds.value == 0, "nothing is compiled")

        #expect(await reopen(f, offered: offered) == .ready(.init()), "there is nothing left to do")
        try expectAgreement(f, row, "twice")
        _ = try f.journal.begin(prompt: "the next edit can start")
    }

    @Test(arguments: rows)
    func dyingAtAnyStepAndAgainEndsTheSame(row: Row) async throws {
        try await dyingAtEveryStep(row.setUp) { f, dying, steps in
            let offered = Box<[String]>([]), rebuilds = Box(0)
            _ = await reopen(f, dying, offered: offered, rebuilds: rebuilds)
            // Every third is enough to have died twice in every phase, and a third of the time.
            if dying.died, steps % 3 == 0 { _ = await reopen(f, DyingDisk(stepsBeforeDeath: steps), offered: offered, rebuilds: rebuilds) }
            guard case .ready = await reopen(f, offered: offered, rebuilds: rebuilds) else { Issue.record("failed after \(steps)"); return }

            try expectAgreement(f, row, "after dying at step \(steps)")
            #expect(Set(offered.value) == Set([row.prompt].compactMap { $0 }), "after dying at step \(steps)")
            #expect(rebuilds.value == 0)
        }
    }

    /// The version in flight doesn't draw this time, so it ends as a failed swap does, also when the app dies in between.
    @Test func aProvingVersionThatFailsIsUndone() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.swapped(f)
        try f.journal.markProving()
        guard case .ready(let ready) = await RecoveryRun(disk: f.disk(), stopGuest: { true }, rebuild: { throw DiskDied() }, offer: { _ in })
            .run(isLive: false) else { Issue.record("failed"); return }
        #expect(ready.isUnproven && ready.prompt == nil && f.store.current(installedBuild: nil) == 3)

        try f.journal.markSwapping()
        let offered = Box<[String]>([])
        _ = await reopen(f, offered: offered)
        try expectAgreement(f, Row(name: "undone", setUp: { _ in }, tape: "1+1, 2+2"), "once")
        #expect(offered.value == ["add a key"])
    }

    /// The candidate's copy of the data is from just before the failed edit: the newest one the old version worked with.
    @Test func aFailedVersionIsKeptUntilTheLastGoodOneHasDrawn() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.swapped(f)
        f.disk().dropFailedVersion()
        #expect(isOnDisk(f.files.candidate), "not while the journal still needs it")

        _ = await reopen(f, offered: Box([]))
        let data = try #require(f.store.data(for: .candidate))
        #expect(textOnDisk(data.appendingPathComponent("Documents/tape.json")) == "1+1")

        f.disk().dropFailedVersion()
        #expect(!isOnDisk(f.files.candidate))
    }

    // MARK: The data from before a failed edit

    /// Every copy of the tape as it was before the edit, wherever it is.
    private func copies(_ f: CalculatorFixture) -> Int {
        let unfinished = [VersionPlace.candidate, .version(4)].compactMap { f.store.data(for: $0) }
        let replaced = f.store.replacedData.stamps().compactMap { f.store.replacedData.data($0) }
        return (unfinished + replaced).count { textOnDisk($0.appendingPathComponent("Documents/tape.json")) == "1+1" }
    }

    private func keptTape(_ f: CalculatorFixture, for version: Int) -> String? {
        f.store.replacedData.latest(usedBy: version).flatMap { f.store.replacedData.data($0) }
            .flatMap { textOnDisk($0.appendingPathComponent("Documents/tape.json")) }
    }

    /// The new version emptied the saved file before it crashed.
    nonisolated static func emptied(_ f: CalculatorFixture) throws {
        try swapped(f)
        try f.setTape("")
    }

    @Test(arguments: ["swapping", "proving", "moved by its promote"])
    func theDataFromBeforeAFailedEditOutlivesItAtAnyStep(point: String) async throws {
        try await dyingAtEveryStep({ f in
            try Self.emptied(f)
            if point == "moved by its promote" { f.files.promoteOnFullDisk(as: 4) }
            if point != "swapping" { try f.journal.markProving(); try f.journal.markSwapping() }
        }) { f, dying, steps in
            for disk in [dying, nil] {
                _ = await reopen(f, disk, offered: Box([]))
                #expect(copies(f) == 1, "recovering, after \(steps)")
                f.disk(disk).dropFailedVersion()   // the last good version has drawn
                #expect(copies(f) == 1, "dropping, after \(steps)")
            }
            #expect(!isOnDisk(f.files.candidate) && !isOnDisk(f.files.entry(4)), "after \(steps)")
            #expect(keptTape(f, for: 3) == "1+1", "after \(steps)")
            f.disk().sweep()
            #expect(keptTape(f, for: 3) == "1+1" && f.store.replacedData.stamps().count == 1, "after \(steps)")
        }
    }

    /// The rebuild takes the failed version's place before the last good version has drawn.
    @Test func theDataFromBeforeAFailedEditOutlivesARebuildAtAnyStep() async throws {
        try await dyingAtEveryStep({ f in
            try Self.emptied(f)
            try Data("rotten".utf8).write(to: f.files.app(3).appendingPathComponent("Calc"))
        }) { f, dying, steps in
            for disk in [dying, nil] {
                _ = await reopen(f, disk, offered: Box([]))
                #expect(copies(f) == 1, "after \(steps)")
            }
            f.disk().dropFailedVersion()
            #expect(f.store.current(installedBuild: nil) == 5 && keptTape(f, for: 5) == "1+1", "after \(steps)")
        }
    }

    @Test func dataTheFailedEditDidntChangeIsNotKeptTwice() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.swapped(f)
        try f.setTape("1+1")
        try f.files.put("cached", at: "tmp/x", in: f.container)
        _ = await reopen(f, offered: Box([]))
        f.disk().dropFailedVersion()
        #expect(f.store.replacedData.stamps().isEmpty && !isOnDisk(f.files.candidate))
    }

    @Test func ifItsDataCantBeMovedTheFailedVersionStays() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.emptied(f)
        _ = await reopen(f, offered: Box([]))
        var full = VersionStoreIO.live
        full.write = { _, _ in throw DiskDied() }
        full.createDirectory = { _ in throw DiskDied() }
        f.disk(storeIO: full).dropFailedVersion()
        #expect(isOnDisk(f.files.candidate) && copies(f) == 1)

        f.disk().dropFailedVersion()
        #expect(!isOnDisk(f.files.candidate) && keptTape(f, for: 3) == "1+1", "the next time it can")
    }

    @Test func dataWhoseVersionIsUnknownIsKeptToo() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.emptied(f)
        _ = await reopen(f, offered: Box([]))
        for file in [f.files.stateFile, f.files.candidate.appendingPathComponent("version.json")] { try Data("rotten".utf8).write(to: file) }
        f.disk().dropFailedVersion()
        #expect(!isOnDisk(f.files.candidate) && copies(f) == 1)
    }

    /// It stayed because the disk was full. The next edit's version takes its place.
    @Test func aFailedVersionThatStayedLosesNoDataToTheNextEdit() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.emptied(f)
        _ = await reopen(f, offered: Box([]))
        try f.journal.begin(prompt: "another")
        try f.disk().recordSwap(to: f.files.makeApp(build: 15), summary: "")
        #expect(keptTape(f, for: 3) == "1+1" && f.store.data(for: .candidate) == nil)
    }

    @Test func failedEditsAloneNeverKeepMoreThanTenCopies() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try f.withVersions()
        for n in 1...12 {
            try f.setTape("before \(n)")
            try f.journal.begin(prompt: "p")
            try f.disk().recordSwap(to: f.files.makeApp(build: 14), summary: "")
            try f.disk().saveDataBeforeFirstLaunch()
            try f.setTape("")
            _ = await reopen(f, offered: Box([]))
            f.disk().dropFailedVersion()
        }
        #expect(f.store.replacedData.stamps().count == ReplacedData.keptCount && keptTape(f, for: 3) == "before 12")
    }

    // MARK: Damage

    /// A first-version journal that can't be read doesn't say which build its checkpoint belongs to.
    @Test(arguments: [false, true])
    func aCorruptStepOneJournalIsRebuiltAndNeverAgainOnceSaved(installed: Bool) async throws {
        try await dyingAtEveryStep({ f in
            try Self.stepOne(f, installed ? .swapping : .editing, installs: installed)
            try f.garbleJournal()
        }) { f, dying, steps in
            let rebuilds = Box(0)
            _ = await reopen(f, dying, offered: Box([]), rebuilds: rebuilds)
            let saved = f.store.current(installedBuild: nil) != nil, before = rebuilds.value
            guard case .ready = await reopen(f, offered: Box([]), rebuilds: rebuilds) else { Issue.record("failed after \(steps)"); return }
            #expect(rebuilds.value == (saved ? before : before + 1), "after \(steps)")
            try expectAgreement(f, Row(name: "corrupt step 1", setUp: { _ in }, version: 0, build: 20 + rebuilds.value, count: 1), "after \(steps)")
        }
    }

    @Test func aStepOneSwapWithNoPreviousBuildIsRebuiltFromItsCheckpoint() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.stepOne(f, .swapping, installs: true)
        try FileManager.default.removeItem(at: f.documents.appendingPathComponent("Previous"))
        let rebuilds = Box(0)
        _ = await reopen(f, offered: Box([]), rebuilds: rebuilds)
        try expectAgreement(f, Row(name: "rebuilt", setUp: { _ in }, version: 0, build: 21, count: 1), "once")
        #expect(rebuilds.value == 1)
    }

    @Test(arguments: [StepOneJournal.Phase.editing, .swapping])
    func aDamagedStepOneCheckpointKeepsTheOldBuildAndSaysSo(phase: StepOneJournal.Phase) async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.stepOne(f, phase, installs: phase == .swapping)
        let snapshots = f.files.projects.directory(f.files.project.id).appendingPathComponent("agent/snapshots/0/ContentView.swift")
        try FileManager.default.removeItem(at: snapshots)
        guard case .ready(let ready) = await reopen(f, offered: Box([])) else { Issue.record("failed"); return }
        #expect(ready.notice == .sourceMayBeUnfinished && ready.prompt == "add a key")
        try expectAgreement(f, Row(name: "no checkpoint", setUp: { _ in }, version: 0, source: "source 4", count: 1), "once")
    }

    /// It may have had edits already, and version 0 has to say so for good, not only in the process that adopted it.
    @Test(arguments: [StepOneJournal.Phase.editing, .swapping])
    func whatWasThereBeforeVersionsIsRememberedAsThat(phase: StepOneJournal.Phase) async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.stepOne(f, phase, installs: phase == .swapping)
        _ = await reopen(f, offered: Box([]))
        #expect(f.store.record(for: .version(0))?.isAdopted == true)
        _ = await reopen(f, offered: Box([]))
        #expect(f.store.record(for: .version(0))?.isAdopted == true)
        #expect(f.store.usable().first?.request == Version.beforeHistory)
    }

    @Test func aFirstBuildIsTheCalculatorTheyStartedWith() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try f.install(10)
        _ = await reopen(f, offered: Box([]))
        let first = try #require(f.store.usable().first)
        #expect(first.number == 0 && first.request == Version.startedWith)
    }

    @Test func adoptingClearsWhatStepOneLeft() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.stepOne(f, .swapping, installs: true)
        _ = await reopen(f, offered: Box([]))
        #expect(f.files.snapshots.available().isEmpty)
        #expect(try f.installer.calculatorState(bundleId: VersionFixture.bundleID).stepOnePrevious == nil)
    }

    /// Damage that looking doesn't show: the file is there, but isn't text.
    @Test func aStoredSourceThatCantBeReadIsReplacedByTheOneOnDisk() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.swapped(f)
        try Data([0xFF, 0xFE, 0xFD]).write(to: f.files.entry(3).appendingPathComponent("source/ContentView.swift"))
        guard case .ready(let ready) = await reopen(f, offered: Box([])) else { Issue.record("failed"); return }
        #expect(ready.notice == .sourceMayBeUnfinished)
        try expectAgreement(f, Row(name: "bad source", setUp: { _ in }, source: "source 4", tape: "1+1, 2+2"), "once")
    }

    @Test func aDamagedLastGoodVersionIsMendedFromTheUntouchedCopy() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.edited(f)
        try Data("rotten".utf8).write(to: f.files.app(3).appendingPathComponent("Calc"))
        _ = await reopen(f, offered: Box([]))
        try expectAgreement(f, Row(name: "mended", setUp: { _ in }), "once")
    }

    /// The new version is installed, so no copy of the damaged build is left anywhere.
    @Test func aDamagedLastGoodVersionWithNoCopyIsRebuiltAtAnyStep() async throws {
        try await dyingAtEveryStep({ f in
            try Self.swapped(f)
            try Data("rotten".utf8).write(to: f.files.app(3).appendingPathComponent("Calc"))
        }) { f, dying, steps in
            let offered = Box<[String]>([]), rebuilds = Box(0)
            _ = await reopen(f, dying, offered: offered, rebuilds: rebuilds)
            guard case .ready = await reopen(f, offered: offered, rebuilds: rebuilds) else { Issue.record("failed after \(steps)"); return }
            try expectAgreement(f, Row(name: "rebuilt", setUp: { _ in }, version: 5, build: 20 + rebuilds.value, tape: "1+1, 2+2"), "after \(steps)")
            #expect(Set(offered.value) == ["add a key"] && f.store.record(for: .version(5))?.parent == 2)
        }
    }

    @Test func aRebuildThatFailsKeepsTheJournalForNextTime() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.swapped(f)
        try Data("rotten".utf8).write(to: f.files.app(3).appendingPathComponent("Calc"))
        let outcome = await RecoveryRun(disk: f.disk(), stopGuest: { true }, rebuild: { throw DiskDied() }, offer: { _ in }).run(isLive: false)
        guard case .damaged = outcome else { Issue.record("\(outcome)"); return }
        #expect(f.journal.read()?.phase == .swapping)
    }

    @Test func aLostStateIsWrittenAgainAndTheVersionsStay() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try f.withVersions()
        try FileManager.default.removeItem(at: f.files.stateFile)
        _ = await reopen(f, offered: Box([]))
        #expect(isOnDisk(f.files.stateFile))
        try expectAgreement(f, Row(name: "state", setUp: { _ in }), "once")
    }

    @Test func dataThatCantBeToldApartIsKeptAndSaidSo() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.wentBack(f, .swapping)
        let stamp = try #require(f.store.replacedData.stamps().first)
        let kept = try #require(f.store.replacedData.data(stamp))
        try FileManager.default.removeItem(at: kept.deletingLastPathComponent().appendingPathComponent("exchange.json"))
        guard case .ready(let ready) = await reopen(f, offered: Box([])) else { Issue.record("failed"); return }
        #expect(ready.notice == .earlierDataKept)
        #expect(textOnDisk(kept.appendingPathComponent("Documents/tape.json")) == "1+1")
    }

    @Test func aGuestThatWontExitIsNeverReplaced() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.swapped(f)
        let outcome = await RecoveryRun(disk: f.disk(), stopGuest: { false }, rebuild: { throw DiskDied() }, offer: { _ in }).run(isLive: false)
        #expect(outcome == .failed(RecoveryRun.didNotExit))
        #expect(f.installedBuild() == 14 && f.journal.read()?.phase == .swapping)
    }

    /// A file that is there but can't be read now may read fine at the next boot, so nothing is given up.
    @Test func anErrorThatMayPassKeepsEverythingForNextTime() async throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Self.edited(f)
        let file = f.files.entry(3).appendingPathComponent("source/ContentView.swift")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        guard case .failed = await reopen(f, offered: Box([])) else { Issue.record("not failed"); return }
        #expect(f.journal.read()?.phase == .editing)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let offered = Box<[String]>([])
        _ = await reopen(f, offered: offered)
        try expectAgreement(f, Row(name: "later", setUp: { _ in }), "once")
        #expect(offered.value == ["add a key"])
    }
}
