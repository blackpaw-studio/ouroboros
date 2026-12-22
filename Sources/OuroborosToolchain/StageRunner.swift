// SPDX-License-Identifier: Apache-2.0
import Foundation
import os
import OuroborosCore

/// One toolchain call (frontend or lld) as it ran, with its time and the process's peak memory meanwhile.
public struct StageReport: Sendable {
    public let name: String
    public let run: StageRun
    public let milliseconds: Double
    public let peakFootprintBytes: UInt64
}

/// Runs one in-process toolchain call with its own log file, so each stage's output stays separate (a port of
/// Ouroboros's `Runner.stage`). The call blocks: run it on its own thread, never the main actor or the shared pool.
enum StageRunner {
    typealias ToolCall = (Int32, UnsafePointer<UnsafePointer<CChar>?>, UnsafePointer<CChar>) -> Int32

    private static let log = Logger(subsystem: "Ouroboros", category: "toolchain")

    static func run(_ name: String, args: [String], logURL: URL, call: ToolCall) -> StageReport {
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let sampler = FootprintSampler()
        sampler.start()
        let clock = ContinuousClock()
        let start = clock.now
        let exitCode = withCStrings(args) { argv in logURL.path.withCString { call(Int32(args.count), argv, $0) } }
        let elapsed = start.duration(to: clock.now)
        let peak = sampler.stop()
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        log.notice("\(name, privacy: .public): exit \(exitCode) in \(Int(ms)) ms, peak footprint \(peak / 1_048_576) MB")
        return StageReport(name: name, run: StageRun(exitCode: exitCode, log: output), milliseconds: ms,
                           peakFootprintBytes: peak)
    }

    private static func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> R) -> R {
        let duplicated = strings.map { strdup($0) }
        defer { duplicated.forEach { free($0) } }
        let pointers = duplicated.map { UnsafePointer<CChar>($0) }
        return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
    }
}
