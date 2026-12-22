// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The newest edit that compiled, signed, loaded and reached the screen.
public struct LastGood: Codable, Equatable, Sendable {
    public let number: Int
    public let sourceDigest: String
    /// The working copy as it was built, in order.
    public let files: [SourceFile]
    /// The library's file name in the store's `Libraries/` folder. A name, not a path: the app's container path can
    /// change between launches.
    public let libraryName: String

    public init(number: Int, sourceDigest: String, files: [SourceFile], libraryName: String) {
        self.number = number; self.sourceDigest = sourceDigest; self.files = files; self.libraryName = libraryName
    }
}

/// Keeps the last good edit — the newest one confirmed on screen — and the candidate a build staged after it, each with
/// its library under `root/Libraries`. Every write replaces a record atomically. A library is removed only once no
/// record names it (best effort: a leftover is only disk).
public struct LastGoodStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public var librariesFolder: URL { root.appendingPathComponent("Libraries", isDirectory: true) }
    public func libraryURL(for good: LastGood) -> URL { librariesFolder.appendingPathComponent(good.libraryName) }

    /// The last good edit: confirmed on screen.
    public func load() throws -> LastGood? { try read(recordFile) }

    /// The edit a build loaded and swapped in that the UI hasn't confirmed yet.
    public func candidate() throws -> LastGood? { try read(candidateFile) }

    /// Makes `good` the candidate, replacing any older one. The last good edit and its library stay until `promote`.
    public func stage(_ good: LastGood) throws {
        let older = try? candidate()
        try write(good, to: candidateFile)
        if let older { removeLibrary(of: older) }
    }

    /// Makes the candidate numbered `number` the last good edit and frees the library it replaces. Nothing happens when
    /// the candidate is another edit (or there is none).
    public func promote(_ number: Int) throws {
        guard let staged = try candidate(), staged.number == number else { return }
        try record(staged)
        try removeRecord(candidateFile)
    }

    /// Forgets the candidate and removes its library.
    public func dropCandidate() throws {
        let staged = try? candidate()
        try removeRecord(candidateFile)
        if let staged { removeLibrary(of: staged) }
    }

    /// Makes `good` the last good edit, then removes the library it replaces.
    public func record(_ good: LastGood) throws {
        let previous = try? load()
        try write(good, to: recordFile)
        if let previous { removeLibrary(of: previous) }
    }

    /// Forgets the last good edit and the candidate, and removes their libraries.
    public func clear() throws {
        try dropCandidate()
        let previous = try? load()
        try removeRecord(recordFile)
        if let previous { removeLibrary(of: previous) }
    }

    private var recordFile: URL { root.appendingPathComponent("last-good.json") }
    private var candidateFile: URL { root.appendingPathComponent("candidate.json") }

    private func read(_ file: URL) throws -> LastGood? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(LastGood.self, from: Data(contentsOf: file))
    }

    private func write(_ good: LastGood, to file: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(good).write(to: file, options: .atomic)
    }

    private func removeRecord(_ file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    /// Removes `good`'s library unless a record still names it.
    private func removeLibrary(of good: LastGood) {
        let named = [try? load(), try? candidate()].compactMap { $0 }.map(\.libraryName)
        guard !named.contains(good.libraryName) else { return }
        try? FileManager.default.removeItem(at: libraryURL(for: good))
    }
}
