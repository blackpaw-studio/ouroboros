// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// What 0.1 (tag `step1-device-test`) and 0.2 (commit 29f0a80) wrote, letter for letter. An update has to read all of it.
@Suite struct OlderRecordsTests {
    /// A 0.2 install with two versions, its files written by hand instead of by this code.
    private func withVersion0_2(_ body: (VersionFixture) throws -> Void) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...1 { try f.add(n) }
        for n in 0...1 {
            let hash = try #require(f.store.readableRecord(for: .version(n))).executableHash
            let record = n == 0
                ? #"{"prompt":"","summary":"","date":803000000.25,"buildNumber":0,"executableHash":"\#(hash)","isAdopted":true}"#
                : #"{"prompt":"add a tip key","summary":"Added a tip key.","date":803000100,"parent":0,"buildNumber":1,"executableHash":"\#(hash)"}"#
            try Data(record.utf8).write(to: f.entry(n).appendingPathComponent("version.json"))
        }
        try Data(#"{"current":1,"next":2}"#.utf8).write(to: f.stateFile)
        try body(f)
    }

    @Test func versionsFrom0_2AreAllThere() throws {
        try withVersion0_2 { f in
            let versions = f.reopened().listed(), seed = try f.seed("source 0")
            #expect(versions.map(\.number) == [0, 1] && f.reopened().current(installedBuild: nil) == 1)
            #expect(versions.map(\.request) == [Version.beforeHistory, "add a tip key"])
            #expect(versions[1].record.parent == 0 && versions[1].record.date == Date(timeIntervalSinceReferenceDate: 803_000_100))
            #expect(versions.allSatisfy { $0.record.isOriginal == nil && f.store.record(for: .version($0.number)) != nil })
            #expect(try f.store.nextNumber() == 2 && f.store.goBackTarget(checked: nil) == 0)
            #expect(f.store.original(matching: seed) == 0)
        }
    }

    /// A version that isn't the original is written as 0.2 wrote it, so going back to that app works too.
    @Test func anOrdinaryVersionSaysNothingOfTheOriginal() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.add(0)
        #expect(textOnDisk(f.entry(0).appendingPathComponent("version.json"))?.contains("isOriginal") == false)
    }

    @Test(arguments: [
        (#"{"kind":"edit","phase":"editing","target":4,"prompt":"add a key","previous":3,"logEntryID":"17"}"#, EditJournal.Phase.editing, 0),
        (#"{"kind":"edit","phase":"proving","target":4,"prompt":"add a key","previous":3,"hasDrawn":true,"rechecks":1,"isRepair":true}"#, .proving, 1),
        (#"{"kind":"goBack","phase":"swapping","target":1,"prompt":"","previous":3,"replacedData":42,"keptData":41}"#, .swapping, 0),
        (#"{"kind":"retryData","phase":"swapping","target":3,"prompt":"","previous":3,"keptData":41}"#, .swapping, 0),
        (#"{"kind":"openAnyway","phase":"swapping","target":4,"prompt":""}"#, .swapping, 0),
    ])
    func journalsFrom0_2StillRead(json: String, phase: EditJournal.Phase, rechecks: Int) throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Data(json.utf8).write(to: f.journalFile)
        let journal = try #require(f.journal.read())
        #expect(journal.phase == phase && journal.recheckCount == rechecks)
        guard case .inFlight = try f.journal.contents() else { Issue.record("not read as a journal"); return }
    }

    @Test(arguments: ["editing", "swapping", "done"])
    func journalsFrom0_1StillRead(phase: String) throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try Data(#"{"checkpointID":4,"phase":"\#(phase)","prompt":"add a key"}"#.utf8).write(to: f.journalFile)
        guard case .stepOne(let old) = try f.journal.contents() else { Issue.record("not read as one from 0.1"); return }
        #expect(old.checkpointID == 4 && old.prompt == "add a key" && old.phase.rawValue == phase)
    }

    @Test func logEntriesFrom0_2AreAllThere() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OlderRecords-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let outcomes: [(String, ChangeLogOutcome)] = [
            (#"{"kept":{"version":1}}"#, .kept(version: 1)), (#"{"failed":{"reason":"It didn't build."}}"#, .failed(reason: "It didn't build.")),
            (#"{"answered":{}}"#, .answered), (#"{"cancelled":{"reason":"You cancelled it."}}"#, .cancelled(reason: "You cancelled it.")),
            (#"{"interrupted":{"compile":"edit"}}"#, .interrupted(compile: "edit")), (#"{"interrupted":{}}"#, .interrupted(compile: nil)),
            (#"{"running":{}}"#, .running),
        ]
        try FileManager.default.createDirectory(at: root.appendingPathComponent("entries"), withIntermediateDirectories: true)
        for (n, outcome) in outcomes.enumerated() {
            let json = #"{"id":"0000000000001-\#(n)","prompt":"p\#(n)","startedAt":"2026-12-16T21:00:00Z","endedAt":"2026-12-16T21:01:00Z","outcome":\#(outcome.0),"summary":"s","neededRepair":true}"#
            try Data(json.utf8).write(to: root.appendingPathComponent("entries/0000000000001-\(n).json"))
        }
        let entries = try ChangeLogStore(root: root).entries()
        #expect(entries.map(\.outcome) == outcomes.map(\.1).reversed())
        #expect(entries.allSatisfy { $0.neededRepair == true && $0.summary == "s" && $0.endedAt != nil })
    }
}
