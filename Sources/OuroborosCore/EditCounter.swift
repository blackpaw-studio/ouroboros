// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation

/// Numbers edits across launches. A last good `EditN.dylib` loaded at launch must never share its module or install name
/// with a library built later in the same process, so a number is never handed out twice.
public struct EditCounter: Sendable {
    public let file: URL

    public init(file: URL) { self.file = file }

    /// The next edit, above both the saved count and `floor` (the newest number known elsewhere, like the last good
    /// edit's). The new number is saved before it is returned, so a crash never reuses it.
    public func next(after floor: Int = 0) throws -> ReloadEdit {
        let number = max(last(), floor) + 1
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(number).write(to: file, options: .atomic)
        return ReloadEdit(number: number)
    }

    /// 0 when the file is missing or unreadable: `floor` keeps a lost count from reusing a number, and a corrupt file
    /// is overwritten instead of blocking every build.
    private func last() -> Int {
        (try? JSONDecoder().decode(Int.self, from: Data(contentsOf: file))) ?? 0
    }
}
