// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

/// The note beside the edit journal: what was running, and whether the app was in front, when the process ended.
@Suite struct GateNoteTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let journal = EditJournal(phase: .editing, target: 3, prompt: "SECRET")
    private var store: GateNoteStore {
        GateNoteStore(file: FileManager.default.temporaryDirectory.appendingPathComponent("note-\(UUID().uuidString)/gate-note.json"))
    }

    private func note(_ kind: GateNote.Kind = .edit, _ state: GateRecord.AppState = .active, compiling: GateRecord.Cache? = nil) -> GateNote {
        var note = GateNote(kind: kind, startedAt: t0)
        note.appState = state
        note.compiling = compiling
        return note
    }

    private func death(_ note: GateNote?, _ journal: EditJournal? = nil) -> GateRecord? {
        GateRecord.death(note: note, journal: journal, noticedAt: t0 + 60)
    }

    @Test func anActiveAppThatDiedWasKilled() throws {
        let record = try #require(death(note(compiling: .cold), journal))
        #expect(record.outcome == .hostDied(phase: "editing") && record.verdict.result == .fail)
        #expect(record.compiling == true && record.cache == .cold && record.appState == .active)
        #expect(record.startedAt == t0 && record.finishedAt == t0 + 60)
    }

    /// A reset builds without an agent, or goes to a saved version. Neither writes a note, and neither is what the gate judges.
    @Test func aDeathDuringAResetIsNotAnEdits() {
        var counted = note()   // an earlier edit's
        counted.isRecorded = true
        for phase: EditJournal.Phase in [.editing, .swapping, .proving] {
            for kind: EditJournal.Kind in [.edit, .goBack] {
                let reset = EditJournal(kind: kind, phase: phase, target: 3, prompt: "")
                #expect(death(nil, reset) == nil && death(counted, reset) == nil, "\(kind) \(phase)")
            }
        }
        #expect(death(nil, journal) != nil)
        #expect(death(note(), EditJournal(phase: .editing, target: 3, prompt: "")) != nil, "a note says what ran")
    }

    @Test func anAppThatWasAwayOrQuitIsNotAKill() throws {
        for state: GateRecord.AppState in [.background, .terminating, .inactive] {
            let record = try #require(death(note(.edit, state), journal))
            #expect(record.outcome == .appEnded(phase: "editing"), "\(state)")
            #expect(record.verdict.result == .noData && record.appState == state)
        }
    }

    @Test func theFirstBuildLeavesARecordWhenTheAppDiesDuringIt() throws {
        let record = try #require(death(note(.firstBuild, compiling: .cold)))
        #expect(record.kind == .firstBuild && record.outcome == .hostDied(phase: "first build"))
        #expect(record.verdict.result == .fail)
    }

    @Test func aDeadEditWhoseJournalIsDamagedIsStillRecorded() throws {
        #expect(try #require(death(note(), nil)).verdict.result == .fail)
    }

    /// With no note nobody knows whether the app was in front. A kill must not be hidden by that.
    @Test func aJournalWithoutANoteCountsAsAKill() throws {
        let record = try #require(death(nil, journal))
        #expect(record.verdict.result == .fail && record.appState == nil)
    }

    @Test func nothingLeftMeansNothingToRecord() {
        #expect(death(nil) == nil)
        #expect(death(nil, EditJournal(phase: .done, target: 0, prompt: "")) == nil)
    }

    /// A journal stays behind when recovery fails, and the next boot sees it again.
    @Test func aDeathIsRecordedOnce() throws {
        let store = store
        store.write(note())
        #expect(death(store.read(), journal) != nil)
        store.markRecorded()
        #expect(store.read() != nil)
        #expect(death(store.read(), journal) == nil)
    }

    @Test func aJournalRecordedWithoutANoteIsAlsoRecordedOnce() {
        let store = store
        store.markRecorded()
        #expect(death(store.read(), journal) == nil)
    }

    @Test func theNoteKeepsTheLatestStateAndGoesWhenTheWorkEnds() {
        let store = store
        store.write(note(.edit, .active))
        store.write(note(.edit, .background))
        #expect(store.read()?.appState == .background)
        store.remove()
        #expect(store.read() == nil)
    }

    @Test func noDeathRecordHoldsThePrompt() throws {
        let record = try #require(death(note(), journal))
        #expect(!String(decoding: try JSONEncoder().encode(record), as: UTF8.self).contains("SECRET"))
    }

    // MARK: Keeping it

    @Test func theKeeperWritesWhatRunsAndWhereTheAppIs() {
        let store = store, keeper = GateNoteKeeper(store: store)
        keeper.appState(.active)
        keeper.begin(.edit, at: t0)
        #expect(store.read() == note(.edit, .active))
        keeper.compiling(.cold)
        keeper.appState(.background)
        #expect(store.read() == note(.edit, .background, compiling: .cold))
        keeper.compiling(nil)
        #expect(store.read()?.compiling == nil)
        keeper.end()
        #expect(store.read() == nil)
    }

    @Test func workThatBeginsWhileTheAppIsAwaySaysSo() {
        let store = store, keeper = GateNoteKeeper(store: store)
        keeper.appState(.inactive)
        keeper.begin(.firstBuild, at: t0)
        #expect(store.read()?.appState == .inactive)
    }

    /// Before boot has recorded it, the note on disk is the last process's.
    @Test func withNothingRunningTheLastProcessesNoteIsLeftAlone() {
        let store = store
        store.write(note(.edit, .active))
        let keeper = GateNoteKeeper(store: store)
        keeper.appState(.background)
        keeper.compiling(.warm)
        keeper.end()
        #expect(store.read() == note(.edit, .active))
    }
}
