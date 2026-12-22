// SPDX-License-Identifier: Apache-2.0
import Foundation
import os

/// What was running, and whether the app was in front, kept on disk while an edit or the first build runs. The edit
/// journal says an edit was cut short but not why: being quit, or ended by iOS while suspended, isn't being killed by a
/// compile. The warm-up has its own marker (`WarmUpMarker`).
public struct GateNote: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case edit, firstBuild }

    public let kind: Kind
    public let startedAt: Date
    public var appState: GateRecord.AppState = .active
    /// The compiler cache as the compile that is running now found it. Nil while nothing compiles.
    public var compiling: GateRecord.Cache?
    /// Its death is in the log already.
    public var isRecorded = false

    public init(kind: Kind, startedAt: Date) { self.kind = kind; self.startedAt = startedAt }
}

public struct GateNoteStore: Sendable {
    private let file: URL

    public init(file: URL) { self.file = file }

    public func read() -> GateNote? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(GateNote.self, from: $0) }
    }

    /// A note that can't be written is removed: an older one would describe the wrong state.
    public func write(_ note: GateNote) {
        do { try RecoveryFile.write(JSONEncoder().encode(note), to: file) } catch { remove() }
    }

    public func remove() { try? FileManager.default.removeItem(at: file) }

    /// The journal stays behind when recovery fails, so the next boot finds the same death again. The note stays to say it
    /// has been counted, until the next edit writes its own.
    public func markRecorded() {
        var note = read() ?? GateNote(kind: .edit, startedAt: .distantPast)
        note.isRecorded = true
        write(note)
    }
}

/// Keeps the note while something runs. Callable from any thread, so a compile is noted before it starts: the compiler
/// may take the process down before another thread gets to it.
public final class GateNoteKeeper: Sendable {
    private struct Current { var note: GateNote?; var appState = GateRecord.AppState.inactive }
    private let store: GateNoteStore
    private let current = OSAllocatedUnfairLock(initialState: Current())

    public init(store: GateNoteStore) { self.store = store }

    public func begin(_ kind: GateNote.Kind, at time: Date) {
        current.withLock { current in
            var note = GateNote(kind: kind, startedAt: time)
            note.appState = current.appState
            current.note = note
            store.write(note)
        }
    }

    public func appState(_ state: GateRecord.AppState) {
        current.withLock { $0.appState = state }
        change { $0.appState = state }
    }

    /// `nil` once the compile is over.
    public func compiling(_ cache: GateRecord.Cache?) { change { $0.compiling = cache } }

    public func end() {
        current.withLock { current in
            guard current.note != nil else { return }
            current.note = nil
            store.remove()
        }
    }

    /// Nothing while nothing runs: what is on disk then was left by the last process.
    private func change(_ change: @Sendable (inout GateNote) -> Void) {
        current.withLock { current in
            guard var note = current.note else { return }
            change(&note)
            current.note = note
            store.write(note)
        }
    }
}

extension GateRecord {
    /// What the last process left behind, if it died during an edit or the first build and that isn't recorded yet. Takes
    /// the journal's phase and nothing else from it.
    public static func death(note: GateNote?, journal: EditJournal?, noticedAt: Date) -> GateRecord? {
        // With no note, only an edit's journal is one of an edit: a reset's has no request, and neither has going to a version.
        let isEdit = note != nil || journal?.prompt.isEmpty == false
        let journal = journal?.phase == .done || !isEdit ? nil : journal
        guard note?.isRecorded != true, note != nil || journal != nil else { return nil }
        let isFirstBuild = note?.kind == .firstBuild && journal == nil
        let phase = isFirstBuild ? "first build" : (journal?.phase ?? .editing).rawValue
        let wasKilled = note.map { $0.appState == .active } ?? true
        return GateRecord(died: isFirstBuild ? .firstBuild : wasKilled ? .hostDied : .edit, startedAt: note?.startedAt ?? noticedAt,
                          noticedAt: noticedAt, phase: phase, appState: note?.appState, compiling: note.map { $0.compiling != nil },
                          cache: note?.compiling, wasKilled: wasKilled)
    }

    /// A warm-up the app didn't survive, dated by the death file. One cut short in the background leaves no death file.
    public static func warmUpDied(_ death: WarmUpMarker.Death) -> GateRecord {
        GateRecord(died: .warmUp, startedAt: death.startedAt, noticedAt: death.noticedAt, phase: "warm-up", appState: .active,
                   compiling: true, cache: death.cache, wasKilled: true)
    }
}

extension GateRecord.GuestExit.Reason {
    /// `hasCrashFile` is whether the calculator's own crash handler wrote why. A kill gives it no chance to.
    public init(_ reason: GuestSession.ExitReason, hasCrashFile: Bool) {
        self = switch reason {
        case .crashed: hasCrashFile ? .crashed : .killed
        case .stopped: .stopped
        case .replaced: .replaced
        case .launchFailed: .launchFailed
        }
    }
}
