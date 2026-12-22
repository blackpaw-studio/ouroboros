// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// The copy of the app's sources that the agent edits: one `ProjectStore` project under `root`, seeded once from the
/// bundled sources. Later launches keep it, even when an app update changes the bundled sources (R3).
public struct WorkingCopy: Sendable {
    /// The generated source every edit adds (`EntrySource`). The agent can never see or write a file of this name.
    public static let entryFileName = "__OuroborosEntry.swift"
    // The project and `Application Support/SelfEditing` keep their pre-rename names on purpose: installed apps keep their working copy.
    static let projectName = "SelfEditing"
    static let stateFileName = "working-copy.json"

    /// What the seed left: the project, and the digest of the bundled sources it came from. The copy outlives app updates,
    /// so the digest is only that of the first build (`EditBaseline` says what the edits began from).
    public struct Seed: Codable, Equatable, Sendable {
        public let projectID: UUID
        public let seedDigest: String
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case notSeeded
        public var errorDescription: String? { "The working copy hasn't been set up yet." }
    }

    /// `Application Support/SelfEditing` in the app; a temporary folder in tests.
    public let root: URL

    public init(root: URL) { self.root = root }

    /// The store that holds the working copy. A plain value, made on demand, so the working copy stays `Sendable`.
    public var store: ProjectStore {
        ProjectStore(root: root.appendingPathComponent("Projects", isDirectory: true),
                     reservedFileNames: [Self.entryFileName])
    }

    /// Creates the working copy from `bundled`, unless an earlier launch already did.
    @discardableResult
    public func seed(from bundled: [SourceFile]) throws -> Seed {
        if let seed = try storedSeed(), (try? store.load(seed.projectID)) != nil { return seed }
        let project = try store.create(name: Self.projectName, template: .supplied,
                                       files: bundled.map { (name: $0.name, contents: $0.contents) })
        let seed = Seed(projectID: project.id, seedDigest: SourceDigest.of(bundled))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(seed).write(to: stateFile, options: .atomic)
        return seed
    }

    public func projectID() throws -> UUID {
        guard let seed = try storedSeed() else { throw Failure.notSeeded }
        return seed.projectID
    }

    /// The working copy's files in their order.
    public func files() throws -> [SourceFile] {
        let id = try projectID()
        return try store.load(id).fileOrder.map { SourceFile(name: $0, contents: try store.read(file: $0, in: id)) }
    }

    /// Makes the working copy exactly `files`, in that order.
    public func replace(with files: [SourceFile]) throws {
        try store.replaceSources(of: try projectID(), with: files.map { (name: $0.name, contents: $0.contents) })
    }

    private var stateFile: URL { root.appendingPathComponent(Self.stateFileName) }

    /// Nil before the first seed. A state file that exists but can't be read throws: seeding again would abandon the edits.
    private func storedSeed() throws -> Seed? {
        guard FileManager.default.fileExists(atPath: stateFile.path) else { return nil }
        return try JSONDecoder().decode(Seed.self, from: Data(contentsOf: stateFile))
    }
}
