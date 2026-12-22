// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The record of a change in flight: an edit, or going back to another version. It says only what was being done and how
/// far it got. What to go back to is the last good version, which `VersionStore` names.
public struct EditJournal: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case edit, goBack
        /// The last good version wouldn't start after a change that failed, and is trying the data from before it.
        case retryData
        /// Nothing saved could be put back, so what is installed is running to see whether it can be saved.
        case openAnyway
    }

    public enum Phase: String, Codable, Sendable {
        /// The agent is working, or its build is waiting for the swap. Only the source has changed.
        case editing
        /// The swap has begun, so the installed app and its data may be the new version's.
        case swapping
        /// The version has drawn, but hasn't run for long enough to be kept.
        case proving
        /// Finished. Written only when the journal file couldn't be deleted; it means "nothing to recover".
        case done
    }

    public let kind: Kind
    public private(set) var phase: Phase
    /// The number an edit's new version gets, or the version to go back to. Never the current version's: a journal whose
    /// target is current has finished. Only for `retryData` it always is.
    public let target: Int
    public let prompt: String
    /// The last good version when this began, for when `state.json` is lost: what is installed may be `target` by then.
    public let previous: Int?
    /// The `ReplacedData` stamp, once other data has been staged for the version. It gets no second try of that.
    public private(set) var replacedData: Int?
    /// The `ReplacedData` stamp of a copy of the data from before the change. Undoing puts it back.
    public private(set) var keptData: Int?
    /// Its version has drawn, so something may have been typed since. Nil in older journals and until then.
    private var hasDrawn: Bool?
    /// How often the version has been checked again after the app went down with it. Nil in older journals and until then.
    private var rechecks: Int?
    /// This edit's one repair has begun. Nil in older journals and until then.
    private var isRepair: Bool?
    /// This attempt's entry in the change log.
    public let logEntryID: String?

    public init(kind: Kind = .edit, phase: Phase, target: Int, prompt: String, previous: Int? = nil, replacedData: Int? = nil,
                keptData: Int? = nil, logEntryID: String? = nil) {
        self.kind = kind; self.phase = phase; self.target = target; self.prompt = prompt; self.previous = previous
        self.replacedData = replacedData; self.keptData = keptData; self.logEntryID = logEntryID
    }

    var didDraw: Bool { hasDrawn == true || phase == .proving }

    func at(_ phase: Phase) -> EditJournal {
        changed { $0.hasDrawn = didDraw || phase == .proving ? true : nil; $0.phase = phase }
    }
    var recheckCount: Int { rechecks ?? 0 }
    func checkedAgain() -> EditJournal { changed { $0.rechecks = recheckCount + 1 } }
    /// Its version is about to be launched on the data staged as `stamp`.
    func replacingData(_ stamp: Int) -> EditJournal { changed { $0.replacedData = stamp; $0.phase = .swapping } }
    func keepingData(_ stamp: Int) -> EditJournal { changed { $0.keptData = stamp } }

    var hasRepair: Bool { isRepair == true }
    /// Back to the agent. What the failed version did, drawing and being checked again, says nothing about the next one.
    func repairing() -> EditJournal {
        changed { $0.isRepair = true; $0.phase = .editing; $0.hasDrawn = nil; $0.rechecks = nil }
    }

    private func changed(_ change: (inout EditJournal) -> Void) -> EditJournal {
        var copy = self
        change(&copy)
        return copy
    }
}

public enum EditJournalError: LocalizedError, Equatable, Sendable {
    /// A journal from an earlier change is still there. Recover it first, or what it says would be lost.
    case recoveryPending
    case noJournal
    /// This edit has had its one repair.
    case alreadyRepaired
    /// The last good version isn't saved whole, so a failed edit would have nothing to go back to. A recovery mends it.
    case noGoodVersion
    /// The journal could neither be deleted nor marked done. The caller must say so and retry.
    case couldNotClear
    /// A new version might not fit, so no AI request is spent on it.
    case notEnoughSpace

    public var errorDescription: String? { self == .notEnoughSpace ? "There isn't enough space for a new version." : nil }
}

/// The disk calls the journal makes, so a test can make one fail.
public struct EditJournalIO: Sendable {
    public var read: @Sendable (URL) throws -> Data
    public var write: @Sendable (Data, URL) throws -> Void
    public var remove: @Sendable (URL) throws -> Void
    /// Bytes free for the volume a file is on; nil when that can't be told.
    public var freeSpace: @Sendable (URL) -> Int?

    public static let live = EditJournalIO(
        read: { try Data(contentsOf: $0) },
        write: RecoveryFile.write,
        remove: { try FileManager.default.removeItem(at: $0) },
        freeSpace: { file in
            let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
            let found = try? nearestFolder(to: file).resourceValues(forKeys: keys)
            // With what iOS would free up for it. Some volumes say 0 for that and mean that they don't know.
            let withPurgeable = found?.volumeAvailableCapacityForImportantUsage.map(Int.init).flatMap { $0 > 0 ? $0 : nil }
            return withPurgeable ?? found?.volumeAvailableCapacity
        })

    /// The folder `file` is in, or will be in. Before the first change that one isn't there yet, and nothing can be asked of it.
    private static func nearestFolder(to file: URL) -> URL {
        let parents = sequence(first: file.deletingLastPathComponent()) { $0.path == "/" ? nil : $0.deletingLastPathComponent() }
        return parents.first { FileManager.default.fileExists(atPath: $0.path) } ?? URL(fileURLWithPath: "/")
    }
}

/// Reads and writes the journal file. `CalculatorDisk` decides what a journal found on reopening means.
///
/// Order: `begin` before the agent starts, `markSwapping` before anything is installed, `markProving` once the new version
/// has drawn, and `clear` last, when the source, the installed app and `state.json` agree.
public struct EditJournalStore: Sendable {
    /// What must be free before a change is asked for: a version's app, source and data, and what building it writes.
    static let spaceForAnEdit = 200_000_000

    private let file: URL
    let versions: VersionStore
    private let io: EditJournalIO

    public init(file: URL, versions: VersionStore, io: EditJournalIO = .live) {
        self.file = file; self.versions = versions; self.io = io
    }

    // MARK: Writing

    /// Records an edit that is about to start. Refuses while an earlier journal is unrecovered (a `done` one doesn't
    /// count), while there is no whole version to go back to, and without room for a new one.
    @discardableResult
    public func begin(prompt: String, logEntryID: String? = nil) throws -> EditJournal {
        let current = try versionToLeave()
        if let free = io.freeSpace(file), free < Self.spaceForAnEdit { throw EditJournalError.notEnoughSpace }
        let journal = EditJournal(phase: .editing, target: try versions.nextNumber(), prompt: prompt, previous: current,
                                  logEntryID: logEntryID)
        try write(journal)
        return journal
    }

    /// Records that the calculator goes back to a saved version, under the same rules. Nothing may be stopped or installed
    /// until this has returned.
    func beginGoingBack(to number: Int) throws {
        let current = try versionToLeave()
        guard number != current else { throw VersionStoreError.notFound(.version(number)) }
        _ = try versions.app(for: .version(number))
        guard versions.location(of: number) == .saved else { throw VersionStoreError.notFound(.version(number)) }
        try write(EditJournal(kind: .goBack, phase: .swapping, target: number, prompt: "", previous: current))
    }

    /// The last good version, if a change may start from it.
    private func versionToLeave() throws -> Int {
        switch try? contents() {
        case .none?: break
        case .inFlight(let old)? where old.phase == .done: break
        case .stepOne(let old)? where old.phase == .done: break
        default: throw EditJournalError.recoveryPending
        }
        return try goodVersion()
    }

    /// Records that the swap is about to begin. Nothing may be installed until this has returned.
    public func markSwapping() throws { try write(inFlight().at(.swapping)) }

    /// Records that the new version has drawn, so a death from here on opens it again instead of undoing it.
    public func markProving() throws { try write(inFlight().at(.proving)) }

    /// Records that the version is about to be checked again, after the app died in its check. Written before it is launched,
    /// so one that takes the app down every time runs out of tries.
    func countRecheck() throws { try write(inFlight().checkedAgain()) }

    /// Records that the last good version is installed again while the agent repairs the source of the one that failed. Throws
    /// if this edit has had its repair.
    func beginRepair() throws {
        let edit = try inFlight()
        guard edit.kind == .edit, !edit.hasRepair else { throw EditJournalError.alreadyRepaired }
        try write(edit.repairing())
    }

    /// Records that a version which had drawn doesn't work after all. Without this a death would open it again.
    func markFailed() throws {
        if case .inFlight(let change) = try contents(), change.phase == .proving { try write(change.at(.swapping)) }
    }

    /// The change is over, kept or undone. A delete that fails falls back to overwriting the journal as `done`, which
    /// recovery ignores; if that fails too this throws, and the caller must keep trying.
    public func clear() throws {
        let found = try? contents()
        if case .none? = found { return }
        do { try io.remove(file) } catch {
            if case .none? = try? contents() { return }
            if case .inFlight(let old)? = found, old.phase == .done { return }
            do { try write(EditJournal(phase: .done, target: 0, prompt: "")) } catch { throw EditJournalError.couldNotClear }
        }
    }

    /// Records that what is installed is being tried although nothing saved matches it. What the journal said until now is
    /// kept beside it, whatever that is. Repeatable.
    func beginOpeningAnyway() throws {
        let found = try contents()
        var logEntryID: String?
        if case .inFlight(let old) = found {
            if old.kind == .openAnyway { return }
            logEntryID = old.logEntryID   // the change may still be in what is installed
        }
        if found != .none { try io.write(io.read(file), asideFile()) }
        try write(EditJournal(kind: .openAnyway, phase: .swapping, target: try versions.nextNumber(), prompt: "", logEntryID: logEntryID))
    }

    /// A name that isn't taken, so an earlier one is never replaced.
    private func asideFile() -> URL {
        let folder = file.deletingLastPathComponent(), name = file.deletingPathExtension().lastPathComponent
        func aside(_ n: Int) -> URL { folder.appendingPathComponent(n == 1 ? "\(name).damaged" : "\(name)-\(n).damaged") }
        var n = 1
        while DiskEntry.kind(aside(n)) != nil { n += 1 }
        return aside(n)
    }

    func write(_ journal: EditJournal) throws {
        try io.write(JSONEncoder().encode(journal), file)
    }

    // MARK: Reading

    /// The journal as written, or nil when there is none or it can't be read. One from before versions reads as an edit.
    public func read() -> EditJournal? {
        switch try? contents() {
        case .inFlight(let journal)?: journal
        case .stepOne(let old)?: EditJournal(phase: old.phase.current, target: 0, prompt: old.prompt)
        default: nil
        }
    }

    /// Whether the source now differs from the last good version's, and during a repair also from the version that failed. A
    /// build of unchanged source is an answer, not a swap.
    public func sourceChanged() throws -> Bool {
        let edit = try inFlight()
        guard try versions.sourceChanged(since: .version(goodVersion())) else { return false }
        return try !edit.hasRepair || versions.sourceChanged(since: .candidate)
    }

    /// What the file holds. Throws only when it is there and can't be read now, which may pass.
    func contents() throws -> BootFacts.Journal {
        let data: Data
        do { data = try io.read(file) } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
            return .none
        }
        if let journal = try? JSONDecoder().decode(EditJournal.self, from: data) { return .inFlight(journal) }
        if let old = try? JSONDecoder().decode(StepOneJournal.self, from: data) { return .stepOne(old) }
        return .corrupt
    }

    private func inFlight() throws -> EditJournal {
        guard case .inFlight(let journal) = try contents(), journal.phase != .done else { throw EditJournalError.noJournal }
        return journal
    }

    func goodVersion() throws -> Int {
        guard let current = versions.current(installedBuild: nil), versions.record(for: .version(current)) != nil else {
            throw EditJournalError.noGoodVersion
        }
        return current
    }
}

private extension StepOneJournal.Phase {
    var current: EditJournal.Phase {
        switch self {
        case .editing: .editing
        case .swapping: .swapping
        case .done: .done
        }
    }
}
