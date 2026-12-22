// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The calculator the app ships with: its Swift files.
public struct CalculatorSeed: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public let name: String
        public let contents: String
        public init(name: String, contents: String) { self.name = name; self.contents = contents }
    }

    /// In the order they are compiled.
    public let files: [File]

    public init(files: [File]) { self.files = files }

    /// The Swift files directly in `folder`, by name.
    public init(folder: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }.sorted()
        files = try names.map { File(name: $0, contents: try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) }
    }
}
