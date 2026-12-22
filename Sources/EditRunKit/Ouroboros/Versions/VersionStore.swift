// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// Every version of the calculator, on disk:
/// ```
/// state.json           the current version, and the next number (never reused)
/// versions/<n>/        version.json, app/<id>.app, source/, data/, shot.heic, thumb.jpg
/// candidate/           same layout; a new version that hasn't proved itself
/// replaced-data/       see `ReplacedData`; also the data copies of versions that failed
/// ```
/// `state.json` names the last good version. An entry appears whole, by one rename, or not at all, so a death at any
/// point leaves the old version or the new one.
///
/// Writing `state.json` is what makes a promoted entry part of the history. One that was moved into `versions/` without it
/// is unfinished: its number is at or above `next`, and it still holds an `unfinished` file. It takes both, so a state from
/// before a version was saved can't cost that version. An unfinished one is never listed, and `promote` finishes it or
/// `discardCandidate` removes it. There is at most one.
///
/// A saved version is never removed: there is no limit, and nothing is deleted to make room.
///
/// Hashing an app reads all of it. `listed` doesn't, and everything else hashes only until it has found what it needs. An
/// app is always checked against its hash before it is handed out to be launched.
///
/// Order for a new version: `saveCandidate`, `saveData` once the old guest has stopped, install, then `promote` when it
/// has proved itself or `discardCandidate` when it hasn't. The caller keeps the number (`nextNumber()` before the swap) so
/// that `promote` can be repeated after an interruption. At boot, `sweep()` before anything else.
///
/// Copies of a store share a lock, so calls on different threads don't overlap. Every call does disk work.
public struct VersionStore: Sendable {
    struct State: Codable {
        let current: Int
        let next: Int
    }

    let root: URL
    private let bundleID: String
    let snapshots: AgentSnapshotStore
    let io: VersionStoreIO
    let lock = NSLock()
    public let replacedData: ReplacedData

    /// `root` must be on the same volume as the guest's containers, and `bundleID` is the calculator's.
    public init(root: URL, bundleID: String, snapshots: AgentSnapshotStore, io: VersionStoreIO = .live,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root; self.bundleID = bundleID; self.snapshots = snapshots; self.io = io
        replacedData = ReplacedData(root: root.appendingPathComponent("replaced-data", isDirectory: true), io: io, now: now)
    }

    // MARK: Layout

    var versionsRoot: URL { root.appendingPathComponent("versions", isDirectory: true) }
    private var stateURL: URL { root.appendingPathComponent("state.json") }

    func entry(_ place: VersionPlace) -> URL {
        switch place {
        case .candidate: root.appendingPathComponent("candidate", isDirectory: true)
        case .version(let number): versionsRoot.appendingPathComponent(String(number), isDirectory: true)
        }
    }

    func appURL(in entry: URL) -> URL { entry.appendingPathComponent("app/\(bundleID).app", isDirectory: true) }
    static func sourceURL(in entry: URL) -> URL { entry.appendingPathComponent("source", isDirectory: true) }
    private static func dataURL(in entry: URL) -> URL { entry.appendingPathComponent("data", isDirectory: true) }
    static func recordURL(in entry: URL) -> URL { entry.appendingPathComponent("version.json") }
    private static func unfinishedURL(in entry: URL) -> URL { entry.appendingPathComponent("unfinished") }

    // MARK: Reading

    /// The versions to show, oldest first: every saved one that has all its parts. An app that is damaged inside is found
    /// only when the version is to be opened, so never launch on the strength of this.
    public func listed() -> [Version] {
        lock.withLock {
            savedRecords().filter { hasSource(entry(.version($0.number))) && contents(ofApp: appURL(in: entry(.version($0.number)))) != nil }
        }
    }

    /// Where version `number` is now; nil when it is nowhere. The caller has the number of the one in flight from
    /// `nextNumber()`, and reads or launches it from the place this gives.
    public func location(of number: Int) -> VersionLocation? {
        lock.withLock {
            let state = state(), place = VersionPlace.version(number)
            guard let next = try? nextNumberUnlocked() else { return nil }
            if number >= next, DiskEntry.kind(entry(.candidate)) != nil { return .unfinished(.candidate) }
            guard DiskEntry.kind(entry(place)) != nil else { return nil }
            return isSaved(number, state) ? .saved : .unfinished(place)
        }
    }

    /// The version to go back to from `number`, which may itself be damaged: the first whole one of `VersionRules.before`.
    public func previous(of number: Int) -> Int? {
        lock.withLock { previousUnlocked(of: number) }
    }

    /// Where a hold leads, as `GoBackRule.target` says, but only ever to a version that is whole.
    public func goBackTarget(checked: Int?) -> Int? {
        lock.withLock {
            guard let current = currentUnlocked(installedBuild: nil) else { return nil }
            guard let checked, checked != current else { return previousUnlocked(of: current) }
            return checkedRecord(.version(current)) == nil ? nil : current
        }
    }

    private func previousUnlocked(of number: Int) -> Int? {
        VersionRules.before(number, in: (try? savedNumbers()) ?? [], parent: plainRecord(.version(number))?.parent)
            .first { checkedRecord(.version($0)) != nil }
    }

    /// What an entry's record says, also when its app or source is damaged. Never launch on the strength of it.
    public func readableRecord(for place: VersionPlace) -> VersionRecord? {
        lock.withLock { plainRecord(place) }
    }

    /// An entry's record, or nil when the entry is missing or damaged.
    public func record(for place: VersionPlace) -> VersionRecord? {
        lock.withLock { checkedRecord(place) }
    }

    /// The last good version's number; nil when none was ever saved. It may be damaged: ask `record(for:)` before relying
    /// on it. When `state.json` can't be read this is the usable version with the installed app's build number, else the
    /// newest usable one.
    public func current(installedBuild: Int?) -> Int? {
        lock.withLock { currentUnlocked(installedBuild: installedBuild) }
    }

    func currentUnlocked(installedBuild: Int?) -> Int? {
        if let state = state() { return state.current }
        let installed = installedBuild.flatMap { newestWhole(ofBuild: $0) }
        return (installed ?? newestWhole())?.number
    }

    /// The newest whole version with that build, for what is installed without being the current version.
    func version(ofBuild build: Int) -> Version? {
        lock.withLock { newestWhole(ofBuild: build) }
    }

    /// The number the next version gets. An unfinished version doesn't use up its number. Fails rather than guess when the versions can't be listed.
    public func nextNumber() throws -> Int {
        try lock.withLock { try nextNumberUnlocked() }
    }

    /// The stored app, checked against its hash. Install this; never run or sign it in place.
    public func app(for place: VersionPlace) throws -> URL {
        try lock.withLock {
            _ = try requireUsable(place)
            return appURL(in: entry(place))
        }
    }

    /// The version's copy of the saved data from just before its first launch; nil when there is none.
    public func data(for place: VersionPlace) -> URL? {
        let url = Self.dataURL(in: entry(place))
        return DiskEntry.isFolder(entry(place)) && DiskEntry.isFolder(url) ? url : nil
    }

    public func picture(_ picture: VersionPicture, for place: VersionPlace) -> URL? {
        let url = entry(place).appendingPathComponent(picture.fileName)
        return DiskEntry.isFolder(entry(place)) && DiskEntry.isFile(url) ? url : nil
    }

    /// The saved versions whose record can be read, oldest first. Their apps and sources may be damaged.
    func savedRecords() -> [Version] {
        ((try? savedNumbers()) ?? []).compactMap { number in plainRecord(.version(number)).map { Version(number: number, record: $0) } }
    }

    private func newestWhole(ofBuild build: Int? = nil) -> Version? {
        savedRecords().last { (build == nil || $0.record.buildNumber == build) && checkedRecord(.version($0.number)) != nil }
    }

    /// Every numbered entry, damaged and unfinished ones included, ascending.
    func numbers() throws -> [Int] {
        guard DiskEntry.kind(versionsRoot) != nil else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: versionsRoot.path)
            .compactMap { name in Int(name).flatMap { Self.isNumber($0) && String($0) == name ? $0 : nil } }
            .sorted()
    }

    private func savedNumbers() throws -> [Int] {
        let state = state()
        return try numbers().filter { isSaved($0, state) }
    }

    /// Whether an entry's promote finished. The state says so, and so does an entry without its `unfinished` file: that goes
    /// only once the state is written.
    func isSaved(_ number: Int, _ state: State?) -> Bool {
        if let state, number < state.next { return true }
        let entry = entry(.version(number))
        return DiskEntry.kind(entry) != nil && DiskEntry.kind(Self.unfinishedURL(in: entry)) == nil
    }

    private static func isNumber(_ number: Int) -> Bool { number >= 0 && number < Int.max }

    private func nextNumberUnlocked() throws -> Int { try max(state()?.next ?? 0, (savedNumbers().last ?? -1) + 1) }

    func state() -> State? {
        guard let data = try? io.read(stateURL), let state = try? JSONDecoder().decode(State.self, from: data),
              Self.isNumber(state.current), state.next > state.current else { return nil }
        return state
    }

    func plainRecord(_ place: VersionPlace) -> VersionRecord? {
        guard DiskEntry.isFolder(entry(place)), let data = try? io.read(Self.recordURL(in: entry(place))) else { return nil }
        return try? JSONDecoder().decode(VersionRecord.self, from: data)
    }

    func checkedRecord(_ place: VersionPlace) -> VersionRecord? {
        guard let record = plainRecord(place), hasSource(entry(place)), let app = inspect(appURL(in: entry(place))),
              app.executableHash == record.executableHash else { return nil }
        return record
    }

    func hasSource(_ entry: URL) -> Bool {
        let source = Self.sourceURL(in: entry)
        return DiskEntry.isFolder(entry) && DiskEntry.isFolder(source) && AgentSnapshotStore.isComplete(source)
    }

    private func requireUsable(_ place: VersionPlace) throws -> VersionRecord {
        guard DiskEntry.kind(entry(place)) != nil else { throw VersionStoreError.notFound(place) }
        guard let record = checkedRecord(place) else { throw VersionStoreError.damaged(place) }
        return record
    }

    /// The executable's hash and build number of a real app folder with a plain executable; nil for anything else.
    func inspect(_ app: URL) -> (executableHash: String, buildNumber: Int?)? {
        guard let contents = contents(ofApp: app), let hash = try? io.executableHash(contents.executable) else { return nil }
        return (hash, contents.buildNumber)
    }

    /// The same without reading the executable.
    func contents(ofApp app: URL) -> (executable: URL, buildNumber: Int?)? {
        guard DiskEntry.isFolder(app), let info = GuestInstaller.plist(at: app.appendingPathComponent("Info.plist")),
              let name = info["CFBundleExecutable"] as? String, !name.isEmpty, !name.contains("/") else { return nil }
        let executable = app.appendingPathComponent(name)
        guard DiskEntry.isFile(executable) else { return nil }
        return (executable, (info["CFBundleVersion"] as? String).flatMap(Int.init))
    }

    // MARK: Saving

    /// Saves the project's source and a build of it as the candidate, replacing any earlier unfinished version. The record
    /// is written last and the entry is renamed into place whole.
    public func saveCandidate(_ draft: VersionDraft) throws {
        try lock.withLock {
            guard DiskEntry.isFolder(draft.app) else { throw VersionStoreError.unusableApp }
            try build(into: entry(.candidate)) { temporary in
                try io.createDirectory(appURL(in: temporary).deletingLastPathComponent())
                try io.copyTree(draft.app, appURL(in: temporary), [])
                guard let app = inspect(appURL(in: temporary)) else { throw VersionStoreError.unusableApp }
                try snapshots.write(to: Self.sourceURL(in: temporary))
                try io.write(Data(), Self.unfinishedURL(in: temporary))
                try io.write(JSONEncoder().encode(draft.record(of: app)), Self.recordURL(in: temporary))
                try discardUnfinished()
            }
        }
    }

    /// Makes a folder under a temporary name, then puts it at `destination` in one step. What was there goes only after
    /// that, so a death leaves the one or the other whole.
    func build(into destination: URL, _ make: (URL) throws -> Void) throws {
        try io.createDirectory(root)
        let temporary = VersionStoreIO.temporaryURL(in: root)
        do {
            try make(temporary)
            try put(temporary, at: destination)
        } catch {
            try? io.remove(temporary)
            throw error
        }
        if DiskEntry.kind(temporary) != nil { try? io.remove(temporary) }   // what was there; `sweep` finds it otherwise
    }

    /// Puts `new` at `destination`. What was there ends up where `new` was.
    func put(_ new: URL, at destination: URL) throws {
        if DiskEntry.kind(destination) == nil { try io.move(new, destination) } else { try io.exchange(new, destination) }
    }

    /// Gives the candidate its copy of the saved data. Call it after the old guest has stopped and before the new build
    /// is installed.
    public func saveData(from container: URL) throws {
        try lock.withLock {
            let candidate = entry(.candidate)
            guard DiskEntry.isFolder(candidate) else { throw VersionStoreError.notFound(.candidate) }
            try build(into: Self.dataURL(in: candidate)) { try io.copyTree(container, $0, ContainerCopy.excluded) }
        }
    }

    /// Adds or replaces a picture. Fails when the entry is gone, for instance a candidate that has been promoted.
    public func savePicture(_ image: Data, _ picture: VersionPicture, for place: VersionPlace) throws {
        try lock.withLock {
            guard DiskEntry.isFolder(entry(place)) else { throw VersionStoreError.notFound(place) }
            try io.write(image, entry(place).appendingPathComponent(picture.fileName))
        }
    }

    /// Makes the candidate version `number` and the current one. Repeating it with the same number finishes
    /// an interrupted promote and changes nothing after a finished one.
    public func promote(as number: Int) throws {
        try lock.withLock {
            let place = VersionPlace.version(number)
            if DiskEntry.kind(entry(.candidate)) != nil {
                guard Self.isNumber(number), number >= (try nextNumberUnlocked()) else { throw VersionStoreError.numberTaken(number) }
                _ = try requireUsable(.candidate)
                // Once `next` is past a leftover it would count as saved, so none may be there when the state is written.
                try discardUnfinished()
                try io.createDirectory(versionsRoot)
                try io.move(entry(.candidate), entry(place))
            } else if DiskEntry.kind(entry(place)) == nil {
                throw VersionStoreError.notFound(.candidate)
            } else {
                try discardUnfinished(except: number)
            }
            try makeCurrent(number)
        }
    }

    /// Goes back (or forward) to a saved version, once it has proved itself. No version is changed or removed for it.
    public func setCurrent(_ number: Int) throws {
        try lock.withLock {
            guard isSaved(number, state()) else { throw VersionStoreError.notFound(.version(number)) }
            try makeCurrent(number)
        }
    }

    /// Moves the data copy of a new version that failed to `replacedData`, unless `container` still holds the same. Call it
    /// before `discardCandidate`, or a `saveCandidate` that takes its place: it may be the only copy from before that
    /// version ran. `user` is the version that goes on from here, when that isn't the one the failed version was made from.
    /// Repeatable. If it throws, the failed version must stay.
    func keepFailedData(unlessIn container: URL?, usedBy user: Int? = nil) throws {
        try lock.withLock {
            let state = state()
            let unfinished = try [.candidate] + numbers().filter { !isSaved($0, state) }.map(VersionPlace.version)
            for place in unfinished {
                guard let data = data(for: place),
                      !(container.map { ContainerCopy.isCurrent(data, of: $0) } ?? false) else { continue }
                try replacedData.keep(data, usedBy: user ?? plainRecord(place)?.parent ?? state?.current)
            }
        }
    }

    /// Drops a new version that failed, wherever an interrupted promote left it. Its number was never used, so the next
    /// one gets it. Repeatable. A version whose promote finished stays.
    public func discardCandidate() throws {
        try lock.withLock {
            try discardUnfinished()
            try io.discard(entry(.candidate), trashIn: root)
        }
    }

    /// Removes what interrupted promotes left in `versions/`. Throws when one can't be moved out of the way.
    private func discardUnfinished(except kept: Int? = nil) throws {
        let state = state()
        for number in try numbers() where number != kept && !isSaved(number, state) {
            try io.discard(entry(.version(number)), trashIn: versionsRoot)
        }
    }

    private func makeCurrent(_ number: Int) throws {
        _ = try requireUsable(.version(number))
        let state = State(current: number, next: max(try nextNumberUnlocked(), number + 1))
        try io.write(JSONEncoder().encode(state), stateURL)
        markSaved(number)
        replacedData.prune()
    }

    /// Drops the `unfinished` file of an entry the state already counts as saved. A failure is made good by `sweep`.
    private func markSaved(_ number: Int) {
        let file = Self.unfinishedURL(in: entry(.version(number)))
        if DiskEntry.kind(file) != nil { try? io.remove(file) }
    }

    // MARK: Source

    /// Puts the project's source, settings and notes back as the version had them. It works when only the version's app
    /// is damaged. Repeatable.
    public func restoreSource(_ place: VersionPlace) throws {
        try lock.withLock { _ = try snapshots.restoreExactly(from: try source(of: place)) }
    }

    /// Whether the project's source now differs from the version's.
    public func sourceChanged(since place: VersionPlace) throws -> Bool {
        try lock.withLock { try snapshots.sourcesChanged(since: try source(of: place)) }
    }

    private func source(of place: VersionPlace) throws -> URL {
        guard DiskEntry.kind(entry(place)) != nil else { throw VersionStoreError.notFound(place) }
        let source = Self.sourceURL(in: entry(place))
        guard DiskEntry.isFolder(entry(place)), DiskEntry.isFolder(source) else { throw VersionStoreError.damaged(place) }
        return source
    }

    // MARK: Cleaning up

    /// Boot only, before any other call: deletes what an interrupted save or delete left. An unfinished version stays,
    /// because the journal says what becomes of it.
    public func sweep() {
        lock.withLock {
            io.sweep(root)
            io.sweep(versionsRoot)
            if state() != nil { ((try? savedNumbers()) ?? []).forEach(markSaved) }
            replacedData.sweep()
        }
    }
}
