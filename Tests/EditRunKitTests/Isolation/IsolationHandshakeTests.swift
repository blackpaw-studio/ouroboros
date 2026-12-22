// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import GuestCapture
import Testing
@testable import EditRunKit

/// The report passes through a folder the calculator's code can write to, so the two sides agree on time: the extension
/// loads no guest code until the app has read the report or the window is over, and the app reads nothing after it.
@Suite struct IsolationHandshakeTests {
    private let container = FileManager.default.temporaryDirectory.appendingPathComponent("osw-isolation-\(UUID().uuidString)")
    private let directory: URL
    private static let notFound: Int32 = -25300

    init() throws {
        directory = GuestCaptureLocation.directory(container: container, runId: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: The extension's side

    final class FakeClock {
        var nowMs: UInt64 = 0
        var events: [(at: UInt64, does: () -> Void)] = []
    }

    private func finish(_ codes: osw_isolation_codes, isProof: Bool = true, in folder: URL? = nil, clock: FakeClock) -> Bool {
        osw_isolation_finish((folder ?? directory).path, codes, isProof ? 1 : 0, UInt32(OSW_ISOLATION_WINDOW_MS), {
            Unmanaged<FakeClock>.fromOpaque($0!).takeUnretainedValue().nowMs
        }, { context, ms in
            let clock = Unmanaged<FakeClock>.fromOpaque(context!).takeUnretainedValue()
            clock.nowMs += UInt64(ms)
            let due = clock.events.filter { $0.at <= clock.nowMs }
            clock.events.removeAll { $0.at <= clock.nowMs }
            due.forEach { $0.does() }
        }, Unmanaged.passUnretained(clock).toOpaque()) != 0
    }

    private var clean: osw_isolation_codes { osw_isolation_codes(save: 0, read: 0, marker: Self.notFound) }
    private var reader: IsolationReport { IsolationReport(captureDirectory: directory)! }

    @Test func theCalculatorLoadsSoonAfterTheAppHasReadTheReport() {
        let clock = FakeClock()
        var read: IsolationCodes?
        clock.events = [(20, { read = reader.read(); reader.reply() })]
        #expect(finish(clean, clock: clock))
        #expect(read == IsolationCodes(guestSave: 0, guestRead: 0, marker: Self.notFound))
        #expect(clock.nowMs <= 20 + UInt64(OSW_ISOLATION_POLL_MS))
    }

    @Test func withNoReplyTheCalculatorWaitsTheWholeWindowAndThenLoads() {
        let clock = FakeClock()
        #expect(finish(clean, clock: clock))
        #expect(clock.nowMs == UInt64(OSW_ISOLATION_WINDOW_MS))
    }

    @Test func anExposedCalculatorNeverLoads() {
        let replied = FakeClock(), alone = FakeClock(), codes = osw_isolation_codes(save: 0, read: 0, marker: 0)
        replied.events = [(20, { reader.reply() })]
        #expect(!finish(codes, clock: replied))
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(OSW_ISOLATION_REPLY_FILE))
        #expect(!finish(codes, clock: alone))
    }

    /// The calculator's code could make its folder unwritable for the next launch. Loading at once would let it write the
    /// report the app is still waiting for.
    @Test func aReportThatCannotBeWrittenStillWaitsTheWholeWindow() {
        let clock = FakeClock()
        #expect(finish(clean, in: directory.appendingPathComponent("missing"), clock: clock))
        #expect(clock.nowMs == UInt64(OSW_ISOLATION_WINDOW_MS))
    }

    @Test func aCodeThatWasNotAnsweredIsReadAsNone() {
        let clock = FakeClock()
        _ = finish(osw_isolation_codes(save: -25308, read: OSW_ISOLATION_NOT_RUN, marker: OSW_ISOLATION_NOT_RUN), clock: clock)
        #expect(reader.read() == IsolationCodes(guestSave: -25308, guestRead: nil, marker: nil))
    }

    // MARK: The app's side

    private func write(_ text: String) throws {
        try Data(text.utf8).write(to: directory.appendingPathComponent(OSW_ISOLATION_REPORT_FILE))
    }

    /// Time that moves only when something waits.
    @MainActor final class Time {
        private(set) var waited: Duration = .zero
        var onWait: (Duration) -> Void = { _ in }
        func wait(_ duration: Duration) { waited += duration; onWait(waited) }
    }

    @MainActor private func answer(_ time: Time) async -> IsolationCodes? {
        await reader.answer(within: IsolationReport.window, elapsed: { await time.waited }, sleep: { await time.wait($0) })
    }

    @MainActor @Test func theAppReadsTheReportWhenItComes() async throws {
        let time = Time()
        time.onWait = { if $0 == IsolationReport.poll * 10 { try? self.write("isolation 1 0 0 -25300\n") } }
        #expect(await answer(time) == IsolationCodes(guestSave: 0, guestRead: 0, marker: Self.notFound))
    }

    @MainActor @Test func aReportThatComesAfterTheWindowIsNotRead() async throws {
        let time = Time()
        time.onWait = { if $0 >= IsolationReport.window { try? self.write("isolation 1 0 0 -25300\n") } }
        #expect(await answer(time) == nil)
        #expect(time.waited == IsolationReport.window)
    }

    /// The app was suspended while it read: the window ended, and the calculator's code may have written what was read.
    @MainActor @Test func aReportReadAsTheWindowEndsIsNotBelieved() async throws {
        try write("isolation 1 0 0 -25300\n")
        var looks = 0
        let codes = await reader.answer(within: IsolationReport.window, elapsed: {
            looks += 1
            return looks == 1 ? .zero : IsolationReport.window
        }, sleep: { _ in })
        #expect(codes == nil)
    }

    @Test func theAppStopsReadingNoLaterThanTheExtensionStopsWaiting() {
        #expect(IsolationReport.window <= .milliseconds(Int(OSW_ISOLATION_WINDOW_MS)))
    }

    @Test(arguments: ["", "isolation 1 0 0", "isolation 1 0 0 -25300 0", "isolation 2 0 0 -25300", "isolation 1 0 x -25300", "isolation 1 0 0 99999999999"])
    func aReportThatIsNotWholeSaysNothing(text: String) throws {
        try write(text)
        #expect(reader.read() == nil)
    }

    @Test func aLinkInPlaceOfTheReportIsNotFollowed() throws {
        let elsewhere = container.appendingPathComponent("elsewhere")
        try Data("isolation 1 0 0 -25300\n".utf8).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent(OSW_ISOLATION_REPORT_FILE), withDestinationURL: elsewhere)
        #expect(reader.read() == nil)
    }

    @Test func bothSidesUseTheSameNames() {
        #expect(IsolationReport.fileName == OSW_ISOLATION_REPORT_FILE)
        #expect(IsolationReport.replyName == OSW_ISOLATION_REPLY_FILE)
        #expect(IsolationReport.forcedName == OSW_ISOLATION_FORCED_FILE)
    }
}
