// SPDX-License-Identifier: Apache-2.0
import Foundation

/// How the small files that put things right after a death are written: the edit journal, the interrupted prompt, the
/// warm-up marker and the gate's note.
///
/// Never complete protection. A long compile can outlast the screen's auto-lock, and a locked phone refuses to write a
/// completely protected file, just when the edit is being interrupted.
public enum RecoveryFile {
    public static let writingOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    /// Writes the whole file or none of it, making its folder if needed.
    public static func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: writingOptions)
    }
}
