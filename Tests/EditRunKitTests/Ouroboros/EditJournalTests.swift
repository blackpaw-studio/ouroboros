// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

private struct Boom: Error {}

private extension EditJournalIO {
    static func failing(remove: Bool = false, write: Bool = false, read: Bool = false) -> EditJournalIO {
        var io = EditJournalIO.live
        if remove { io.remove = { _ in throw Boom() } }
        if write { io.write = { _, _ in throw Boom() } }
        if read { io.read = { _ in throw Boom() } }
        return io
    }
}

/// The journal file alone. What a journal found on reopening leads to is `BootPlanTests` and `RecoveryRunTests`.
@Suite struct EditJournalTests {
    /// Version 0 is saved and current.
    private func withVersion(_ body: (CalculatorFixture) throws -> Void) throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try f.withVersions(1)
        try body(f)
    }

    private func journal(_ f: CalculatorFixture, io: EditJournalIO) -> EditJournalStore {
        EditJournalStore(file: f.journalFile, versions: f.store, io: io)
    }

    // MARK: Begin and mark

    @Test func theJournalNamesTheNextVersionAndItsLogEntry() throws {
        try withVersion { f in
            let begun = try f.journal.begin(prompt: "p", logEntryID: "17")
            #expect(begun == EditJournal(kind: .edit, phase: .editing, target: 1, prompt: "p", previous: 0, logEntryID: "17"))
            try f.journal.markSwapping()
            #expect(f.journal.read() == begun.at(.swapping))
            try f.journal.markProving()
            #expect(f.journal.read() == begun.at(.proving))
        }
    }

    @Test func everythingAGoBackNeedsSurvivesARoundTrip() throws {
        try withVersion { f in
            let goBack = EditJournal(kind: .goBack, phase: .proving, target: 3, prompt: "", replacedData: 42, logEntryID: "8")
            try f.journal.write(goBack)
            #expect(f.journal.read() == goBack)
        }
    }

    /// One written before re-checks were counted.
    @Test func anOlderJournalStillReads() throws {
        try withVersion { f in
            try Data(#"{"kind":"goBack","phase":"proving","target":3,"prompt":"","previous":1,"keptData":42}"#.utf8).write(to: f.journalFile)
            let old = try #require(f.journal.read())
            #expect(old.target == 3 && old.keptData == 42 && old.recheckCount == 0 && old.didDraw)
            try f.journal.countRecheck()
            #expect(f.journal.read()?.recheckCount == 1 && f.journal.read()?.keptData == 42)
        }
    }

    @Test func beginRefusesWhileAnotherJournalIsPending() throws {
        try withVersion { f in
            let begun = try f.journal.begin(prompt: "one")
            #expect(throws: EditJournalError.recoveryPending) { try f.journal.begin(prompt: "two") }
            #expect(f.journal.read() == begun)
            for other in ["garbled", #"{"checkpointID":1,"phase":"editing","prompt":"p"}"#] {
                try Data(other.utf8).write(to: f.journalFile)
                #expect(throws: EditJournalError.recoveryPending) { try f.journal.begin(prompt: "two") }
            }
            #expect(throws: EditJournalError.recoveryPending) { try journal(f, io: .failing(read: true)).begin(prompt: "two") }
        }
    }

    /// A failed edit would have nothing to go back to.
    @Test func beginRefusesWithoutAWholeVersionToGoBackTo() throws {
        let empty = try CalculatorFixture(); defer { empty.cleanUp() }
        #expect(throws: EditJournalError.noGoodVersion) { try empty.journal.begin(prompt: "p") }
        try withVersion { f in
            try Data("rotten".utf8).write(to: f.files.app(0).appendingPathComponent("Calc"))
            #expect(throws: EditJournalError.noGoodVersion) { try f.journal.begin(prompt: "p") }
            #expect(!f.isJournalOnDisk)
        }
    }

    @Test func aFailedMarkLeavesTheJournalAsItWas() throws {
        try withVersion { f in
            let begun = try f.journal.begin(prompt: "p")
            #expect(throws: Boom.self) { try journal(f, io: .failing(write: true)).markSwapping() }
            #expect(f.journal.read() == begun)
        }
    }

    @Test func markingWithNoJournalThrows() throws {
        try withVersion { f in
            #expect(throws: EditJournalError.noJournal) { try f.journal.markSwapping() }
            #expect(throws: EditJournalError.noJournal) { try f.journal.markProving() }
        }
    }

    // MARK: Clearing

    @Test func clearFallsBackToSayingDoneWhenTheFileCantBeDeleted() throws {
        try withVersion { f in
            try f.journal.begin(prompt: "p")
            try journal(f, io: .failing(remove: true)).clear()
            #expect(f.journal.read()?.phase == .done)
            #expect(BootPlan.make(try f.disk().facts(isLive: false)) == [.clearJournal], "a leftover journal must never undo a good edit")
            try f.journal.begin(prompt: "nor block the next one")
        }
    }

    @Test func clearThrowsWhenTheJournalCantBeRemovedOrOverwritten() throws {
        try withVersion { f in
            try f.journal.begin(prompt: "p")
            #expect(throws: EditJournalError.couldNotClear) { try journal(f, io: .failing(remove: true, write: true)).clear() }
            #expect(f.journal.read()?.phase == .editing)
        }
    }

    @Test func clearingWhenThereIsNoJournalIsFine() throws {
        try withVersion { f in
            try f.journal.clear()
            try f.journal.begin(prompt: "p")
            try f.journal.clear()
            try f.journal.clear()
            #expect(f.journal.read() == nil)
        }
    }

    // MARK: Reading

    @Test(arguments: ["not json", "", "{}", #"{"checkpointID":"seven","phase":"editing"}"#, #"{"kind":"edit","phase":"flying","target":1,"prompt":"p"}"#])
    func whatIsntAJournalIsCorrupt(garbage: String) throws {
        try withVersion { f in
            try Data(garbage.utf8).write(to: f.journalFile)
            #expect(try f.journal.contents() == .corrupt)
            #expect(f.journal.read() == nil)
        }
    }

    /// Byte for byte what the first version wrote.
    @Test(arguments: [StepOneJournal.Phase.editing, .swapping, .done])
    func aStepOneJournalIsRecognised(phase: StepOneJournal.Phase) throws {
        try withVersion { f in
            try Data(#"{"checkpointID":4,"phase":"\#(phase.rawValue)","prompt":"add a key"}"#.utf8).write(to: f.journalFile)
            #expect(try f.journal.contents() == .stepOne(StepOneJournal(checkpointID: 4, phase: phase, prompt: "add a key")))
            #expect(f.journal.read()?.phase.rawValue == phase.rawValue, "the gate record still names the phase")
        }
    }

    @Test func aReadErrorIsNotTakenForAMissingOrCorruptJournal() throws {
        try withVersion { f in
            try f.journal.begin(prompt: "p")
            #expect(throws: Boom.self) { try journal(f, io: .failing(read: true)).contents() }
        }
    }

    // MARK: Did the agent change anything?

    @Test func sourceChangedIsFalseWhenTheAgentBuiltWithoutChangingTheSource() throws {
        try withVersion { f in
            try f.journal.begin(prompt: "p")
            #expect(try f.journal.sourceChanged() == false)
            try f.setSource(f.source())
            #expect(try f.journal.sourceChanged() == false, "rewriting identical text isn't a change")
        }
    }

    @Test func sourceChangedSeesEditsAddsDeletesAndReorders() throws {
        let changes: [(VersionFixture) throws -> Void] = [
            { try $0.setSource("// new") },
            { _ = try $0.projects.addFile($0.project.id, name: "Tip.swift", contents: "") },
            { _ = try $0.projects.deleteFile($0.project.id, name: "ContentView.swift") },
            { _ = try $0.projects.reorderFiles(projectID: $0.project.id, order: ["ContentView.swift", "App.swift"]) },
        ]
        for change in changes {
            try withVersion { f in
                try f.journal.begin(prompt: "p")
                try change(f.files)
                #expect(try f.journal.sourceChanged())
            }
        }
    }

    /// An edit that only adds an image, a data file or a compiler setting still changes the build.
    @Test func sourceChangedSeesAnImageADataFileAndASettingAlone() throws {
        let changes: [(VersionFixture) throws -> Void] = [
            { try $0.projects.assetStore(for: $0.project.id).write(name: "logo.png", data: Data([0x89, 0x50, 0x4E, 0x47])) },
            { try $0.projects.assetStore(for: $0.project.id).write(name: "tips.json", data: Data("[]".utf8)) },
            {
                var build = try $0.projects.load($0.project.id).build
                build.customFlags = ["TIPS"]
                _ = try $0.projects.setBuildSettings($0.project.id, build)
            },
        ]
        for change in changes {
            try withVersion { f in
                try f.journal.begin(prompt: "p")
                try change(f.files)
                #expect(try f.journal.sourceChanged())
            }
        }
    }

    /// The agent's notes are not part of the build.
    @Test func sourceChangedIgnoresNotesAlone() throws {
        try withVersion { f in
            try f.journal.begin(prompt: "p")
            let notes = f.files.projects.directory(f.files.project.id).appendingPathComponent("agent/\(ProjectNotes.fileName)")
            try FileManager.default.createDirectory(at: notes.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("remember this".utf8).write(to: notes)
            #expect(try f.journal.sourceChanged() == false)
        }
    }

    @Test func sourceChangedWithNoJournalThrows() throws {
        try withVersion { f in #expect(throws: EditJournalError.noJournal) { try f.journal.sourceChanged() } }
    }
}
