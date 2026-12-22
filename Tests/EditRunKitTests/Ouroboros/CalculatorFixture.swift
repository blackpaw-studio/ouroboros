// SPDX-License-Identifier: Apache-2.0
import Foundation
@testable import EditRunKit

/// A calculator with everything a recovery looks at: the project, the store, the journal, and an install with its data.
struct CalculatorFixture {
    let files: VersionFixture
    let journalFile: URL
    var journal: EditJournalStore { disk().journal }
    var store: VersionStore { files.store }
    var documents: URL { files.root.appendingPathComponent("Documents") }
    var installer: GuestInstaller { GuestInstaller(root: documents) }
    private var bundleID: String { VersionFixture.bundleID }

    init() throws { try self.init(files: VersionFixture()) }
    init(copying other: CalculatorFixture) throws { try self.init(files: VersionFixture(copying: other.files)) }

    private init(files: VersionFixture) throws {
        self.files = files
        journalFile = files.projects.directory(files.project.id).appendingPathComponent("agent/edit-journal.json")
        try FileManager.default.createDirectory(at: journalFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    func cleanUp() { files.cleanUp() }

    /// What a new process would open. With `dying`, every disk call counts towards its death.
    func disk(_ dying: DyingDisk? = nil, storeIO: VersionStoreIO = .live, journalIO liveJournal: EditJournalIO = .live) -> CalculatorDisk {
        var snapshots = files.snapshots
        var journalIO = liveJournal
        var installation = CalculatorInstallation.live(root: documents, bundleID: bundleID)
        if let dying {
            snapshots.afterSourcesApplied = { try dying.step() }
            journalIO.write = { try dying.step(); try EditJournalIO.live.write($0, $1) }
            journalIO.remove = { try dying.step(); try EditJournalIO.live.remove($0) }
            let live = installation, app = installedApp
            installation.install = { build in
                try dying.step()
                do { try dying.step() } catch {
                    try? FileManager.default.removeItem(at: app)   // the old app is gone and the new one isn't there yet
                    throw error
                }
                try live.install(build)
            }
            installation.removeStepOnePrevious = { try dying.step(); try live.removeStepOnePrevious() }
        }
        let versions = VersionStore(root: files.storeRoot, bundleID: bundleID, snapshots: snapshots, io: dying?.io ?? storeIO)
        return CalculatorDisk(versions: versions, journal: EditJournalStore(file: journalFile, versions: versions, io: journalIO),
                              installation: installation)
    }

    // MARK: Setting up

    var installedApp: URL { documents.appendingPathComponent("Applications/\(bundleID).app") }

    func install(_ build: Int) throws { _ = try installer.install(app: files.makeApp(build: build), bundleId: bundleID) }

    /// Versions from 0 with builds from 10. The last is installed, with a tape.
    /// `prepare` runs before each version is saved, to give it assets or settings of its own.
    func withVersions(_ count: Int = 4, prepare: ((VersionFixture, Int) throws -> Void)? = nil) throws {
        for n in 0..<count {
            try setSource("source \(n)")
            try prepare?(files, n)
            try store.saveCandidate(files.draft(build: 10 + n, parent: n > 0 ? n - 1 : nil))
            try store.promote(as: n)
        }
        try install(9 + count)
        try setTape("1+1")
    }

    /// A first-version install: no store, build 13 installed, source 3, and a tape.
    func asStepOne() throws {
        try setSource("source 3")
        try install(13)
        try setTape("1+1")
    }

    /// What the first version's `begin` did: a checkpoint of everything, then the journal.
    func beginStepOneEdit() throws -> Int {
        let id = try files.snapshots.takeNext(kind: .agent, label: "add a key", includesSettings: true)
        try writeStepOneJournal(.editing, checkpoint: id)
        return id
    }

    func writeStepOneJournal(_ phase: StepOneJournal.Phase, checkpoint: Int) throws {
        try JSONEncoder().encode(StepOneJournal(checkpointID: checkpoint, phase: phase, prompt: "add a key")).write(to: journalFile)
    }

    /// What the first version's swap did before it wrote the journal.
    func keepStepOnePrevious(_ build: Int) throws {
        try installer.takeSnapshot(of: files.makeApp(build: build), in: documents.appendingPathComponent("Previous"), bundleId: bundleID)
    }

    func garbleJournal() throws { try Data("garbled".utf8).write(to: journalFile) }

    func setSource(_ text: String) throws { try files.setSource(text) }
    func source() throws -> String { try files.source() }

    var container: URL { get throws { try installer.calculatorState(bundleId: bundleID).container ?? { throw DiskDied() }() } }
    func setTape(_ text: String) throws { try files.put(text, at: "Documents/tape.json", in: container) }
    func tape() throws -> String? { textOnDisk(try container.appendingPathComponent("Documents/tape.json")) }

    func installedBuild() -> Int? { try? installer.installed(bundleId: bundleID).buildNumber }
    /// The executable's text, which names its build.
    func installedBinary() -> String? { textOnDisk(installedApp.appendingPathComponent("Calc")) }
    func storedBinary(_ n: Int) -> String? { textOnDisk(files.app(n).appendingPathComponent("Calc")) }
    var isJournalOnDisk: Bool { isOnDisk(journalFile) }
}
