// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// Data worth keeping that no version holds, under `replaced-data/<stamp>/data`: what was taken out of the container, and
/// copies from before a change (`keep`, and `stage` with `usedBy`).
///
/// Before going back, `stage` a copy of the container itself and record its stamp in the journal. To give a version other
/// data, `stage` that, record it too, then `exchange`. If the version still fails, or the app died anywhere after the
/// journal was written, `putBack` the first copy. Without an exchange the container keeps what it has. A staged copy carries a marker file whose ID the entry also notes, and an
/// exchange moves the marker with the folder, so both can tell whether they happened, also after the phone was restored
/// from a backup. No guest may be running.
public struct ReplacedData: Sendable {
    public static let keptCount = 10

    private struct Note: Codable {
        let id: UUID
    }

    private struct Origin: Codable {
        let version: Int?
    }

    /// How `putBack` ended. Either way there is nothing more to do, so the journal can be cleared.
    public enum PutBack: Equatable, Sendable {
        /// The container has its own data.
        case settled
        /// Nothing tells which folder holds what. Both are left as they are.
        case unsure
    }

    private let root: URL
    private let io: VersionStoreIO
    private let now: @Sendable () -> Date

    init(root: URL, io: VersionStoreIO, now: @escaping @Sendable () -> Date) {
        self.root = root; self.io = io; self.now = now
    }

    private func entry(_ stamp: Int) -> URL { root.appendingPathComponent(String(stamp), isDirectory: true) }
    private static func dataURL(_ entry: URL) -> URL { entry.appendingPathComponent("data", isDirectory: true) }
    /// Only in an entry made for an exchange.
    private static func noteURL(_ entry: URL) -> URL { entry.appendingPathComponent("exchange.json") }
    /// Only in an entry that is worth keeping for the version that used it.
    private static func originURL(_ entry: URL) -> URL { entry.appendingPathComponent("kept.json") }
    /// Only in a copy from before a change, until that change is settled.
    private static func fallbackURL(_ entry: URL) -> URL { entry.appendingPathComponent("fallback") }

    /// Every entry, oldest first.
    public func stamps() -> [Int] {
        DiskEntry.names(in: root).compactMap { name in Int(name).flatMap { String($0) == name ? $0 : nil } }.sorted()
    }

    /// The data an entry holds.
    public func data(_ stamp: Int) -> URL? {
        let url = Self.dataURL(entry(stamp))
        return DiskEntry.isFolder(url) ? url : nil
    }

    /// The newest copy of the data this version is known to have worked with, from before a change. To give that back,
    /// `stage` the entry's data and exchange it; the entry stays.
    public func latest(usedBy version: Int) -> Int? {
        stamps().last { stamp in
            origin(of: stamp)?.version == version && isUnexchanged(stamp)   // once exchanged it holds another version's data
        }
    }

    /// The copy from before a change that was undone, for the version that is back, until it has started (`settle`).
    func fallback(for version: Int) -> URL? {
        stamps().last { DiskEntry.kind(Self.fallbackURL(entry($0))) != nil && origin(of: $0)?.version == version && isUnexchanged($0) }
            .flatMap(data)
    }

    /// The last good version works on what is there, so no copy is a fallback any more. They stay as copies.
    func settle() {
        for stamp in stamps() where DiskEntry.kind(Self.fallbackURL(entry(stamp))) != nil { try? io.remove(Self.fallbackURL(entry(stamp))) }
    }

    private func isUnexchanged(_ stamp: Int) -> Bool {
        guard let data = data(stamp) else { return false }
        return id(of: stamp).map { isMarked(data, $0) } ?? true
    }

    /// Moves a data copy here. The move is one rename, so a death leaves the copy in one place or the other. `version` is
    /// the one that worked with it, nil when that can't be told any more.
    func keep(_ data: URL, usedBy version: Int?) throws {
        let entry = entry(nextStamp())
        do {
            try io.createDirectory(entry)
            try io.write(JSONEncoder().encode(Origin(version: version)), Self.originURL(entry))
            try io.move(data, Self.dataURL(entry))
        } catch {
            try? io.remove(entry)   // the copy hasn't moved, so this holds nothing
            throw error
        }
    }

    /// The time in milliseconds, or one more than the last stamp when the clock went back.
    private func nextStamp() -> Int { max(Int(now().timeIntervalSince1970 * 1_000), (stamps().last ?? 0) + 1) }

    /// Copies data, ready to exchange with `container`. The original stays. Returns the new entry's stamp.
    public func stage(_ data: URL, for container: URL) throws -> Int { try stage(data, for: container, origin: nil, isFallback: false) }

    /// Copies the container itself, to put it back later. `sweep` keeps it, as the last data that `version` worked with;
    /// nil when no version should be given it again. With `isFallback` that version gets it if it won't start once it is back.
    func stageCopy(of container: URL, usedBy version: Int?, isFallback: Bool = false) throws -> Int {
        try stage(container, for: container, origin: Origin(version: version), isFallback: isFallback)
    }

    private func stage(_ data: URL, for container: URL, origin: Origin?, isFallback: Bool) throws -> Int {
        guard DiskEntry.isFolder(container) else { throw ContainerCopyError.notAFolder }
        let id = UUID()
        let stamp = nextStamp()
        try io.createDirectory(root)
        let temporary = VersionStoreIO.temporaryURL(in: root)
        do {
            try io.createDirectory(temporary)
            try io.copyTree(data, Self.dataURL(temporary), ContainerCopy.excluded)
            try io.write(Data(id.uuidString.utf8), Self.dataURL(temporary).appendingPathComponent(ContainerCopy.markerName))
            try io.write(JSONEncoder().encode(Note(id: id)), Self.noteURL(temporary))
            if let origin { try io.write(JSONEncoder().encode(origin), Self.originURL(temporary)) }
            if isFallback { try io.write(Data(), Self.fallbackURL(temporary)) }
            try io.move(temporary, entry(stamp))
        } catch {
            try? io.remove(temporary)
            throw error
        }
        return stamp
    }

    /// Exchanges the staged copy with the container in one step, so the old data ends up in the entry. Repeatable.
    public func exchange(_ stamp: Int, with container: URL) throws {
        guard let id = id(of: stamp) else { throw ContainerCopyError.unknownExchange }
        let data = Self.dataURL(entry(stamp))
        switch (isMarked(data, id), isMarked(container, id)) {
        case (false, true): return
        case (true, false) where DiskEntry.isFolder(container): try io.exchange(data, container)
        default: throw ContainerCopyError.unknownExchange
        }
    }

    /// Puts a staged copy in the container, whatever is there by now; that ends up in the entry. Repeatable until a guest
    /// runs again. It throws only when a disk call fails, which is worth trying again; any state it can't make sense of is
    /// `unsure`, for good.
    @discardableResult
    public func putBack(_ stamp: Int, into container: URL) throws -> PutBack {
        guard let id = id(of: stamp) else { return .unsure }
        let data = Self.dataURL(entry(stamp))
        switch (isMarked(data, id), isMarked(container, id)) {
        case (false, true): break
        case (true, false) where DiskEntry.isFolder(container): try io.exchange(data, container)
        case (true, false) where DiskEntry.kind(container) == nil:
            try io.createDirectory(container.deletingLastPathComponent())
            try io.move(data, container)
        default: return .unsure
        }
        return .settled
    }

    /// Keeps the latest 10. Call it once a version is settled, never between `stage` and `putBack`.
    public func prune() {
        for stamp in stamps().dropLast(Self.keptCount) { try? discard(stamp) }
    }

    /// Boot only: deletes what an interruption left, and staged copies that were never exchanged. Data that was in the
    /// container, or might have been, stays, and so do copies from before a change.
    public func sweep() {
        io.sweep(root)
        for stamp in stamps() where isUnused(stamp) { try? discard(stamp) }
    }

    private func isUnused(_ stamp: Int) -> Bool {
        if let id = id(of: stamp) {
            return isMarked(Self.dataURL(entry(stamp)), id) && DiskEntry.kind(Self.originURL(entry(stamp))) == nil
        }
        // `keep` died before its move.
        return DiskEntry.isFolder(entry(stamp)) && DiskEntry.kind(Self.noteURL(entry(stamp))) == nil
            && DiskEntry.kind(Self.dataURL(entry(stamp))) == nil
    }

    private func discard(_ stamp: Int) throws { try io.discard(entry(stamp), trashIn: root) }

    private func origin(of stamp: Int) -> Origin? {
        (try? io.read(Self.originURL(entry(stamp)))).flatMap { try? JSONDecoder().decode(Origin.self, from: $0) }
    }

    private func id(of stamp: Int) -> UUID? {
        (try? io.read(Self.noteURL(entry(stamp)))).flatMap { try? JSONDecoder().decode(Note.self, from: $0) }?.id
    }

    /// Whether `folder` is the copy staged under `id`. The guest can write to its container, so the marker is read without
    /// following links and never at length.
    private func isMarked(_ folder: URL, _ id: UUID) -> Bool {
        let marker = Data(id.uuidString.utf8)
        return DiskEntry.isFolder(folder) && ConfinedFile.read(under: folder, path: [ContainerCopy.markerName], maxBytes: marker.count) == marker
    }
}
