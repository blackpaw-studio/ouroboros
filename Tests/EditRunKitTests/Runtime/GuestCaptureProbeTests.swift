// SPDX-License-Identifier: Apache-2.0
import XCTest
import Foundation

/// Runs the C capture core in a real child process that crashes on purpose, then reads what it left behind.
final class GuestCaptureProbeTests: XCTestCase {
    private struct Result {
        let status: Int32
        let reason: Process.TerminationReason
        let crash: String
        let log: Data
        let hangs: String?
        let memory: String?
        let memlog: String?
    }

    private func runProbe(_ mode: String) throws -> Result {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("osw-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("GuestCaptureProbe")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: probe.path), "probe not built")
        let process = Process()
        process.executableURL = probe
        process.arguments = [dir.path, mode]
        try process.run()
        process.waitUntilExit()
        let crash = (try? String(contentsOf: dir.appendingPathComponent("crash.txt"), encoding: .utf8)) ?? ""
        let log = (try? Data(contentsOf: dir.appendingPathComponent("output.log"))) ?? Data()
        let hangs = try? String(contentsOf: dir.appendingPathComponent("hangs.txt"), encoding: .utf8)
        let memory = try? String(contentsOf: dir.appendingPathComponent("memory.txt"), encoding: .utf8)
        let memlog = try? String(contentsOf: dir.appendingPathComponent("memlog.txt"), encoding: .utf8)
        return Result(status: process.terminationStatus, reason: process.terminationReason, crash: crash, log: log,
                      hangs: hangs, memory: memory, memlog: memlog)
    }

    func testSegvStillDiesBySignalAndRecordsSignalAddressAndFrames() throws {
        let result = try runProbe("segv")
        XCTAssertEqual(result.reason, .uncaughtSignal)
        XCTAssertEqual(result.status, SIGSEGV)
        XCTAssertTrue(result.crash.contains("kind signal"))
        XCTAssertTrue(result.crash.contains("signal \(SIGSEGV) SIGSEGV"))
        XCTAssertTrue(result.crash.contains("addr 0x0"))
        XCTAssertTrue(result.crash.contains("end\n"))
        let frames = result.crash.components(separatedBy: "frames\n").last?
            .split(separator: "\n").filter { $0 != "end" } ?? []
        XCTAssertGreaterThanOrEqual(frames.count, 3)
    }

    private func frames(_ crash: String) -> [String] {
        crash.components(separatedBy: "frames\n").last?.split(separator: "\n").filter { $0 != "end" }.map(String.init) ?? []
    }

    func testTheFaultingFunctionIsTheFirstFrame() throws {
        let result = try runProbe("leaf")
        XCTAssertEqual(result.status, SIGSEGV)
        XCTAssertTrue(frames(result.crash).first?.contains("osw_probe_leaf_fault") == true,
                      "first frame was \(frames(result.crash).first ?? "none"); all: \(frames(result.crash))")
    }

    func testTheHandlerAndSigtrampAreNotInTheFrames() throws {
        let text = frames(try runProbe("segv").crash).joined(separator: "\n")
        XCTAssertFalse(text.contains("fatal_handler"))
        XCTAssertFalse(text.contains("_sigtramp"))
    }

    func testTheCallerOfTheFaultingFunctionFollowsIt() throws {
        let list = frames(try runProbe("leaf").crash)
        XCTAssertGreaterThanOrEqual(list.count, 2)
        XCTAssertTrue(list.dropFirst().first?.contains("main") == true, "second frame was \(list.dropFirst().first ?? "none")")
    }

    func testExceptionNameAndReasonEscapeBackslashesAndNewlines() throws {
        let result = try runProbe("exception-escapes")
        XCTAssertTrue(result.crash.contains("name My\\\\nError\\nName\n"), result.crash)
        XCTAssertTrue(result.crash.contains("reason C:\\\\new\\\\folder\\nsecond\n"), result.crash)
    }

    func testTrapIsRecordedAsSigtrap() throws {
        let result = try runProbe("trap")
        XCTAssertEqual(result.status, SIGTRAP)
        XCTAssertTrue(result.crash.contains("SIGTRAP"))
    }

    func testExceptionRecordIsFollowedByAbortRecord() throws {
        let result = try runProbe("exception")
        XCTAssertEqual(result.status, SIGABRT)
        let exception = result.crash.range(of: "kind exception")
        let abort = result.crash.range(of: "SIGABRT")
        XCTAssertNotNil(exception)
        XCTAssertNotNil(abort)
        XCTAssertLessThan(exception!.lowerBound, abort!.lowerBound)
        XCTAssertTrue(result.crash.contains("reason -[Foo bar]: unrecognized selector\\nsent to instance"))
    }

    func testOutputPrintedBeforeTheCrashIsCaptured() throws {
        let result = try runProbe("print-then-segv")
        let text = String(decoding: result.log, as: UTF8.self)
        XCTAssertTrue(text.contains("booting"))
        XCTAssertTrue(text.contains("Fatal error: Unexpectedly found nil"))
    }

    func testLogStopsAtOneMegabyteWithAMarker() throws {
        let result = try runProbe("flood")
        let marker = "[output truncated at 1 MB]"
        let text = String(decoding: result.log, as: UTF8.self)
        XCTAssertTrue(text.hasSuffix("\(marker)\n"))
        XCTAssertEqual(text.components(separatedBy: marker).count, 2, "marker written once")
        XCTAssertLessThanOrEqual(result.log.count, 1024 * 1024 + marker.count + 4)
        XCTAssertGreaterThanOrEqual(result.log.count, 1024 * 1024)
    }

    // MARK: Watchdog

    func testABlockedMainQueueIsRecordedAsOneHangWithTheBlockingFrame() throws {
        let result = try runProbe("hang")
        XCTAssertEqual(result.status, 0)
        let hangs = try XCTUnwrap(result.hangs, "no hangs.txt")
        let headers = hangs.split(separator: "\n").filter { $0.hasPrefix("hang ") }
        XCTAssertEqual(headers.count, 1, hangs)
        let ms = Int(headers.first?.split(separator: " ")[1] ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(ms, 2000, hangs)
        XCTAssertFalse(hangs.contains("ongoing"), "the hang ended before the probe stopped: \(hangs)")
        XCTAssertTrue(hangs.contains("osw_probe_block_main"), hangs)
    }

    func testAShortBlockRecordsNothing() throws {
        let result = try runProbe("short-hang")
        XCTAssertEqual(result.status, 0)
        XCTAssertNil(result.hangs, result.hangs ?? "")
    }

    func testTouchingMemoryRaisesThePeakOverTheBaseline() throws {
        let result = try runProbe("memory")
        XCTAssertEqual(result.status, 0)
        let memory = try XCTUnwrap(result.memory, "no memory.txt")
        let values = Dictionary(uniqueKeysWithValues: memory.split(separator: "\n").compactMap { line -> (String, Int)? in
            let parts = line.split(separator: " ")
            guard parts.count == 2, let value = Int(parts[1]) else { return nil }
            return (String(parts[0]), value)
        })
        let baseline = try XCTUnwrap(values["baseline"]), peak = try XCTUnwrap(values["peak"])
        XCTAssertGreaterThanOrEqual(peak - baseline, 60 * 1024 * 1024, memory)
    }

    // MARK: Memory sampler

    private struct MemorySample { let milliseconds: UInt64, footprint: UInt64, available: UInt64 }

    private func samples(_ text: String?) throws -> [MemorySample] {
        try XCTUnwrap(text, "no memlog.txt").split(separator: "\n").map { line in
            let parts = line.split(separator: " ").compactMap { UInt64($0) }
            XCTAssertEqual(parts.count, 3, "unparseable line: \(line)")
            return MemorySample(milliseconds: parts.first ?? 0, footprint: parts.dropFirst().first ?? 0, available: parts.last ?? 0)
        }
    }

    func testTheSamplerWritesParseableLinesOfTimeFootprintAndAvailableMemory() throws {
        let result = try runProbe("memlog-fake-short")
        XCTAssertEqual(result.status, 0)
        let lines = try samples(result.memlog)
        XCTAssertGreaterThanOrEqual(lines.count, 3)
        // The injected reader counts 1000, 1001, ... with available memory falling from 9000; times never go back.
        XCTAssertEqual(lines.map(\.footprint), (0..<lines.count).map { 1000 + UInt64($0) })
        XCTAssertEqual(lines.map(\.available), (0..<lines.count).map { 9000 - UInt64($0) })
        XCTAssertEqual(lines.map(\.milliseconds), lines.map(\.milliseconds).sorted())
        // A wall-clock reading, so the host can place a sample inside a build's window.
        XCTAssertLessThan(abs(Double(lines[0].milliseconds) / 1000 - Date().timeIntervalSince1970), 60)
    }

    func testTheSamplerNeverGrowsPastItsCapAndKeepsTheNewestLines() throws {
        let result = try runProbe("memlog-fake-capped")
        XCTAssertEqual(result.status, 0)
        let text = try XCTUnwrap(result.memlog)
        XCTAssertLessThanOrEqual(text.utf8.count, 400)
        let lines = try samples(text)
        XCTAssertGreaterThanOrEqual(lines.count, 2)
        // Far more samples were taken than fit, so the oldest went and the newest stayed, in order and unbroken.
        XCTAssertGreaterThan(lines[0].footprint, 1000)
        XCTAssertEqual(lines.map(\.footprint), (0..<lines.count).map { lines[0].footprint + UInt64($0) })
    }

    func testTheRealSamplerReadsAFootprintAndAnUnknownAvailableMemoryAsZero() throws {
        let lines = try samples(try runProbe("memlog-real").memlog)
        XCTAssertGreaterThanOrEqual(lines.count, 2)
        XCTAssertGreaterThan(lines[0].footprint, 1024 * 1024)
        XCTAssertEqual(lines[0].available, 0, "macOS has no os_proc_available_memory: 0 means unknown")
    }

    // MARK: Hardening: guest-controlled names, wake-ups, stopping

    /// Runs the probe in a folder the test keeps (the caller removes it). The probe arms an alarm, so a probe that blocks
    /// on a planted FIFO dies by SIGALRM, and the test fails instead of hanging.
    private func runKeeping(_ mode: String) throws -> (status: Int32, reason: Process.TerminationReason, dir: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("osw-probe-\(UUID().uuidString)")
        let probe = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("GuestCaptureProbe")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: probe.path), "probe not built")
        let process = Process()
        process.executableURL = probe
        process.arguments = [dir.path, mode]
        try process.run()
        process.waitUntilExit()
        // The probe may leave a folder it made read-only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        return (process.terminationStatus, process.terminationReason, dir)
    }

    private func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func testReplacingAFileIgnoresAFifoPlantedWhereTheOldTempNameWas() throws {
        let run = try runKeeping("safefile-fifo")
        defer { try? FileManager.default.removeItem(at: run.dir) }
        XCTAssertEqual(run.reason, .exit, "the probe blocked on the FIFO or crashed")
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(text(run.dir.appendingPathComponent("target")), "new contents")
    }

    func testReplacingAFileNeverWritesThroughALink() throws {
        let run = try runKeeping("safefile-symlink")
        defer { try? FileManager.default.removeItem(at: run.dir) }
        XCTAssertEqual(run.reason, .exit)
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(text(run.dir.appendingPathComponent("victim")), "keep")
        let target = run.dir.appendingPathComponent("target")
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: target.path), "the link was left in place")
        XCTAssertEqual(text(target), "new contents")
    }

    func testReplacingOverAFolderFailsAndLeavesNoTemporaryFile() throws {
        let run = try runKeeping("safefile-folder")
        defer { try? FileManager.default.removeItem(at: run.dir) }
        XCTAssertEqual(run.reason, .exit)
        XCTAssertEqual(run.status, 0)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: run.dir.path)) ?? []
        XCTAssertEqual(names.filter { $0.hasPrefix("target") }, ["target"], "\(names)")
    }

    func testCompactionGetsPastAFifoPlantedAtTheOldTemporaryName() throws {
        let run = try runKeeping("memlog-fifo-temp")
        defer { try? FileManager.default.removeItem(at: run.dir) }
        XCTAssertEqual(run.reason, .exit, "compaction or stop blocked on the FIFO")
        XCTAssertEqual(run.status, 0)
        let log = try XCTUnwrap(text(run.dir.appendingPathComponent("memlog.txt")))
        XCTAssertLessThanOrEqual(log.utf8.count, 400)
        let footprints = log.split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.flatMap { UInt64($0) } }
        XCTAssertGreaterThan(footprints.first ?? 0, 1000, "the oldest lines should have been dropped")
    }

    func testAFailedCompactionNeverLetsTheFileGrowPastItsCap() throws {
        let run = try runKeeping("memlog-compaction-fails")
        defer { try? FileManager.default.removeItem(at: run.dir) }
        XCTAssertEqual(run.reason, .exit)
        XCTAssertEqual(run.status, 0)
        let size = (try? FileManager.default.attributesOfItem(atPath: run.dir.appendingPathComponent("memlog.txt").path)[.size] as? Int) ?? -1
        XCTAssertGreaterThan(size, 0)
        XCTAssertLessThanOrEqual(size, 400)
    }

    func testTheSamplerWakesOncePerIntervalNotContinuously() throws {
        let run = try runKeeping("memlog-wakeups")
        defer { try? FileManager.default.removeItem(at: run.dir) }
        XCTAssertEqual(run.status, 0)
        let counts = (text(run.dir.appendingPathComponent("wakeups.txt")) ?? "").split(separator: " ").compactMap { Int($0) }
        XCTAssertEqual(counts.count, 2, "no wakeups.txt")
        guard counts.count == 2 else { return }
        let (reads, wakeups) = (counts[0], counts[1])
        XCTAssertGreaterThanOrEqual(reads, 5)
        // One wake per sample, plus the one that ends the thread; not one per few milliseconds.
        XCTAssertLessThanOrEqual(wakeups, reads + 2, "\(wakeups) wakeups for \(reads) samples")
    }

    func testStoppingDoesNotWaitOutTheInterval() throws {
        let run = try runKeeping("memlog-stop-prompt")
        defer { try? FileManager.default.removeItem(at: run.dir) }
        XCTAssertEqual(run.reason, .exit)
        XCTAssertEqual(run.status, 0, "stop took longer than half a second with a 60 s interval")
    }
}
