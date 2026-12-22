// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The disk calls the log makes, so a test can make one fail.
public struct ChangeLogIO: Sendable {
    public var read: @Sendable (URL) throws -> Data
    public var write: @Sendable (Data, URL) throws -> Void
    public var remove: @Sendable (URL) throws -> Void
    public var list: @Sendable (URL) throws -> [URL]

    public static let live = ChangeLogIO(
        read: { try Data(contentsOf: $0) },
        write: { data, url in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        },
        remove: { try FileManager.default.removeItem(at: $0) },
        list: { dir in
            guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        })
}

/// One JSON file per attempt, plus its pictures, so damage costs one entry. No entry is ever removed. Methods throw; the
/// recorder is what makes logging safe for an edit.
public struct ChangeLogStore: Sendable {
    private let root: URL
    private let io: ChangeLogIO

    public init(root: URL, io: ChangeLogIO = .live) { self.root = root; self.io = io }

    private var entriesDir: URL { root.appendingPathComponent("entries", isDirectory: true) }
    private var picturesDir: URL { root.appendingPathComponent("pictures", isDirectory: true) }
    private func entryURL(_ id: String) -> URL { entriesDir.appendingPathComponent("\(id).json") }

    public func pictureURL(_ id: String, _ kind: ChangeLogPicture) -> URL {
        picturesDir.appendingPathComponent("\(id).\(kind.rawValue).img")
    }

    // MARK: Reading

    /// Newest first. An entry whose file is damaged is left out; the rest are unaffected.
    public func entries() throws -> [ChangeLogEntry] {
        try entryIDs().compactMap { try? load($0) }
    }

    /// The newest entry whose file can be read. It reads no more than it has to.
    public func newest() throws -> ChangeLogEntry? {
        for id in try entryIDs() { if let entry = try? load(id) { return entry } }
        return nil
    }

    /// The picture's bytes, or nil if there is none or it can't be read.
    public func picture(_ id: String, _ kind: ChangeLogPicture) -> Data? {
        try? io.read(pictureURL(id, kind))
    }

    // MARK: Writing

    public func append(_ entry: ChangeLogEntry) throws { try save(entry) }

    /// Changes one entry. Does nothing if it is gone or damaged.
    public func update(_ id: String, _ change: (inout ChangeLogEntry) -> Void) throws {
        guard var entry = try? load(id) else { return }
        change(&entry)
        try save(entry)
        // Failed, cancelled and interrupted attempts show only the before picture.
        if !entry.outcome.allowsAfterPicture { removeQuietly(pictureURL(id, .after)) }
    }

    /// Stores a picture. An after picture for an attempt that can't have one is dropped.
    public func savePicture(_ id: String, _ kind: ChangeLogPicture, _ data: Data) throws {
        guard let entry = try? load(id) else { return }
        if kind == .after, !entry.outcome.allowsAfterPicture { return }
        try io.write(data, pictureURL(id, kind))
    }

    /// Closes every entry left open, as at boot after a kill or crash.
    public func closeOpenAsInterrupted(compile: String?, at date: Date) throws {
        for id in try entryIDs() {
            guard let entry = try? load(id), entry.outcome.isOpen else { continue }
            try update(id) { $0.outcome = .interrupted(compile: compile); $0.endedAt = date }
        }
    }

    // MARK: Private

    /// Ids of every entry file, damaged or not, newest first (ids sort oldest to newest).
    private func entryIDs() throws -> [String] {
        try io.list(entriesDir)
            .filter { $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted(by: >)
    }

    private func load(_ id: String) throws -> ChangeLogEntry {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ChangeLogEntry.self, from: io.read(entryURL(id)))
    }

    private func save(_ entry: ChangeLogEntry) throws {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try io.write(encoder.encode(entry), entryURL(entry.id))
    }

    private func removeQuietly(_ url: URL) { _ = try? io.remove(url) }
}

