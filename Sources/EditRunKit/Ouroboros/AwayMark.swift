// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A file that is there while the app isn't in front, so the next process knows how the last one ended. A quit and iOS ending
/// a suspended app both come after the app has left the front, and writing this takes one call on the way out. A version that
/// takes the whole app down does it while the app is in front, so it leaves no mark.
///
/// If it can't be written, a quit looks like a death. That costs a version its second check, and nothing more.
public struct AwayMark: Sendable {
    private let file: URL

    public init(folder: URL) { file = folder.appendingPathComponent("app-is-away") }

    /// Ask before the first `returned()`: from then on it is about this process.
    public var isSet: Bool { FileManager.default.fileExists(atPath: file.path) }

    public func left() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: Data())
    }

    public func returned() { try? FileManager.default.removeItem(at: file) }
}
