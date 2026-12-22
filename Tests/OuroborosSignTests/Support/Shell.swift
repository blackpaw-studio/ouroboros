// SPDX-License-Identifier: Apache-2.0
import Foundation

struct ShellError: Error {
    let command: String
    let output: String
}

/// Runs a system tool and returns what it printed; throws when it fails.
@discardableResult
func shell(_ tool: String, _ arguments: [String], in folder: URL? = nil) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw ShellError(command: ([tool] + arguments).joined(separator: " "), output: output)
    }
    return output
}

/// Runs `body` with a new folder, and deletes it afterwards.
func withTemporaryFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sign-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}
