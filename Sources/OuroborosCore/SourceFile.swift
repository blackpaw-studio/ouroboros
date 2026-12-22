// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation

/// One editable Swift file: its name in the working copy and its text.
public struct SourceFile: Codable, Equatable, Sendable {
    public let name: String
    public let contents: String

    public init(name: String, contents: String) { self.name = name; self.contents = contents }
}

/// Identifies a set of sources: names, order and contents all count.
public enum SourceDigest {
    public static func of(_ files: [SourceFile]) -> String {
        var hash = SHA256()
        for file in files {
            // Each field is prefixed by its byte count, so no two different file lists hash the same bytes.
            for field in [file.name, file.contents] {
                let bytes = Data(field.utf8)
                hash.update(data: Data("\(bytes.count):".utf8))
                hash.update(data: bytes)
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// The app's editable sources as the build script copied them into the bundle (`OuroborosSources/`).
public enum BundledSources {
    public static let folderName = "OuroborosSources"

    /// Every visible `.swift` file in `folder`, sorted by name.
    public static func read(from folder: URL) throws -> [SourceFile] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".swift") && !$0.hasPrefix(".") }
            .sorted()
            .map { SourceFile(name: $0, contents: try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) }
    }
}
