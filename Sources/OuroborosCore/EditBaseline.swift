// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What the edits began from: the bundled files and their repo paths, as the build that was running then had them. An
/// app update changes the bundle but not this, so the update's own changes never count as edits.
public struct EditBaseline: Codable, Equatable, Sendable {
    public let files: [SourceFile]
    /// Nil when that build bundled no usable manifest.
    public let manifest: OuroborosManifest?

    public init(files: [SourceFile], manifest: OuroborosManifest?) { self.files = files; self.manifest = manifest }
}

/// The edit baseline on disk, beside the working copy.
public struct EditBaselineStore: Sendable {
    public let file: URL

    public init(root: URL) { file = root.appendingPathComponent("edit-baseline.json") }

    public var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// Nil when there is none; throws when it can't be read.
    public func load() throws -> EditBaseline? {
        guard exists else { return nil }
        return try JSONDecoder().decode(EditBaseline.self, from: Data(contentsOf: file))
    }

    public func save(_ baseline: EditBaseline) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(baseline).write(to: file, options: .atomic)
    }

    public func remove() throws {
        guard exists else { return }
        try FileManager.default.removeItem(at: file)
    }
}
