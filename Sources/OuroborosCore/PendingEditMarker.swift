// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The edit that is being loaded or shown but hasn't yet stayed on screen. Set before a library is loaded (by a build,
/// or at launch for the last good one) and cleared once the UI confirms the edit rendered. Still set at launch means
/// the app died with that edit, so it must not be loaded again.
public struct PendingEditMarker: Sendable {
    /// A marker that exists but can't be read: an edit is pending, which one is unknown.
    public static let unknownEdit = 0

    public let file: URL

    public init(file: URL) { self.file = file }

    public func load() -> Int? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return (try? JSONDecoder().decode(Int.self, from: Data(contentsOf: file))) ?? Self.unknownEdit
    }

    public func set(_ number: Int) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(number).write(to: file, options: .atomic)
    }

    /// Puts back what `load()` returned earlier.
    public func restore(_ number: Int?) throws {
        if let number { try set(number) } else { try clear() }
    }

    public func clear() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }
}
