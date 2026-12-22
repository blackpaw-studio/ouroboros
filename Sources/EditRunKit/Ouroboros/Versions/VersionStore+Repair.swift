// SPDX-License-Identifier: Apache-2.0
import Foundation

extension VersionStore {
    /// Makes a damaged saved version whole again under its own number, also the current one when it is gone altogether.
    ///
    /// `draft.app` is the same build from elsewhere (the pristine copy of the installed app). It is refused as
    /// `wrongBuild` when the version's record can be read and names another executable. A readable record is kept, and the
    /// draft's prompt, parent and the rest are used only in place of an unreadable one. The stored source is kept unless
    /// `replacingSource` is set, which takes the project's as it is now, so the caller must know that it belongs to this
    /// build. Without it, a version whose source is damaged is refused as `damaged`.
    ///
    /// Parts are replaced one at a time inside the entry, and its data and pictures are never touched. A death midway
    /// leaves it damaged, as it was, and the same call finishes it. An app goes only once the same build is whole in its
    /// place. A source that is replaced stays in the entry under another name, since the text in it may still be of use.
    public func repair(_ number: Int, with draft: VersionDraft, replacingSource: Bool = false) throws {
        try lock.withLock {
            let place = VersionPlace.version(number), entry = entry(place)
            guard canRepair(number) else { throw VersionStoreError.notFound(place) }
            guard let app = inspect(draft.app) else { throw VersionStoreError.unusableApp }
            let record = plainRecord(place)
            if let record, record.executableHash != app.executableHash { throw VersionStoreError.wrongBuild(number) }
            guard replacingSource || hasSource(entry) else { throw VersionStoreError.damaged(place) }

            if !DiskEntry.isFolder(entry) {
                try io.discard(entry, trashIn: root)
                try io.createDirectory(entry)
            }
            // It can be the stored app itself, when only the source is damaged. There is no better copy of that.
            if draft.app.standardizedFileURL.path != appURL(in: entry).standardizedFileURL.path {
                try replaceApp(in: entry, with: draft.app, hash: app.executableHash)
            }
            if replacingSource { try replaceSource(in: entry) }
            if record == nil { try io.write(JSONEncoder().encode(draft.record(of: app)), Self.recordURL(in: entry)) }
        }
    }

    private func replaceApp(in entry: URL, with app: URL, hash: String) throws {
        let stored = appURL(in: entry)
        try build(into: stored.deletingLastPathComponent()) { temporary in
            let copy = temporary.appendingPathComponent(stored.lastPathComponent, isDirectory: true)
            try io.createDirectory(temporary)
            try io.copyTree(app, copy, [])
            guard inspect(copy)?.executableHash == hash else { throw VersionStoreError.unusableApp }
        }
    }

    private func replaceSource(in entry: URL) throws {
        let other = entry.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try build(into: other) { try snapshots.write(to: $0) }
        try put(other, at: Self.sourceURL(in: entry))
    }

    /// A saved entry, or the current version even with nothing left of it.
    private func canRepair(_ number: Int) -> Bool {
        let state = state()
        return state?.current == number || (DiskEntry.kind(entry(.version(number))) != nil && isSaved(number, state))
    }
}
