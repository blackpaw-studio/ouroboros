// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation

/// One edit that reached the screen: each step's time and the total from build start to swap.
public struct EditTiming: Codable, Equatable, Sendable {
    public let at: Date
    public let edit: Int
    public let timings: ReloadTimings
    public let totalMs: Double

    public init(at: Date, edit: Int, timings: ReloadTimings, totalMs: Double) {
        self.at = at; self.edit = edit; self.timings = timings; self.totalMs = totalMs
    }
}

/// The timings, one JSON object per line, appended.
public struct EditTimingLog: Sendable {
    public let file: URL

    public init(file: URL) { self.file = file }

    public func append(_ timing: EditTiming) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        var line = try encoder.encode(timing)
        line.append(0x0A)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let handle = try? FileHandle(forWritingTo: file) else { return try line.write(to: file, options: .atomic) }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /// Every timing, oldest first; none when nothing reached the screen yet.
    public func read() throws -> [EditTiming] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline)
            .map { try decoder.decode(EditTiming.self, from: Data($0.utf8)) }
    }
}
