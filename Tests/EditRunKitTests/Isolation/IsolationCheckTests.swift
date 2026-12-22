// SPDX-License-Identifier: Apache-2.0
import Foundation
import GuestCapture
import Testing
@testable import EditRunKit

/// One launch's check from the app's side: the report, the marker read again, and what is made of a report that came late.
@MainActor
@Suite struct IsolationCheckTests {
    private static let notFound: Int32 = -25300
    private let placed = IsolationCodes(hostSave: 0, hostRead: 0)
    private let directory: URL
    private let report: IsolationReport

    init() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent("isolation-\(UUID().uuidString)")
        directory = container.appendingPathComponent("Library/Logs/Appwright/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        report = try #require(IsolationReport(captureDirectory: directory))
    }

    private func write(_ text: String) throws {
        try Data(text.utf8).write(to: directory.appendingPathComponent(OSW_ISOLATION_REPORT_FILE))
    }

    /// Time that moves only when something waits.
    @MainActor private final class Time { var now: Duration = .zero, rereads = 0 }

    private func check(_ time: Time, reread: Int32?, taking: Duration = .zero) async -> IsolationCheck {
        await report.check(placed, isProof: true, elapsed: { await time.now }, sleep: { wait in await MainActor.run { time.now += wait } },
                           rereadMarker: { await MainActor.run { time.rereads += 1; time.now += taking; return reread } })
    }

    @Test func aMarkerThatIsStillThereAfterTheReportMakesItSeparate() async throws {
        try write("isolation 1 0 0 -25300\n")
        let check = await check(Time(), reread: 0)
        #expect(check.outcome == .separate)
        #expect(check.codes.hostReread == 0)
    }

    /// An earlier launch's clean-up that was slow removed this launch's marker, so the calculator had nothing to find.
    @Test(arguments: [notFound, -25308, nil]) func aMarkerThatIsGoneAfterTheReportProvesNothing(reread: Int32?) async throws {
        try write("isolation 1 0 0 -25300\n")
        #expect(await check(Time(), reread: reread).outcome == .unknown)
    }

    /// The marker's name is known to the calculator's code, which may be loaded by then and could have put it back.
    @Test func aMarkerReadAgainAfterTheWindowProvesNothing() async throws {
        try write("isolation 1 0 0 -25300\n")
        let check = await check(Time(), reread: 0, taking: IsolationReport.window)
        #expect(check.outcome == .unknown)
        #expect(check.codes.hostReread == nil)
    }

    @Test func aMarkerThatWasFoundIsExposedAtOnce() async throws {
        try write("isolation 1 0 0 0\n")
        let time = Time()
        #expect(await check(time, reread: 0).outcome == .exposed)
        #expect(time.rereads == 0)
    }

    @Test func withNoReportTheMarkerIsNotReadAgain() async {
        let time = Time()
        #expect(await check(time, reread: 0) == IsolationCheck(codes: placed, isProof: true))
        #expect(time.rereads == 0)
    }

    // MARK: A report that came late

    @Test func aLateReportThatFoundTheMarkerIsTheRefusal() throws {
        try write("isolation 1 0 0 0\n")
        #expect(report.lateRefusal(placed, isProof: true)?.outcome == .exposed)
    }

    /// The calculator's code may have written it by then.
    @Test(arguments: ["isolation 1 0 0 -25300\n", "isolation 1 0 0 -25308\n", "isolation 1 0", ""])
    func aLateReportSaysNothingElse(text: String) throws {
        try write(text)
        #expect(report.lateRefusal(placed, isProof: true) == nil)
        #expect(report.lateRefusal(IsolationCodes(hostSave: 0, hostRead: 0, hostReread: 0), isProof: true) == nil)
    }

    @Test func aLateReportOnASimulatorSaysNothing() throws {
        try write("isolation 1 0 0 0\n")
        #expect(report.lateRefusal(placed, isProof: false) == nil)
    }
}

/// What the app may rely on between launches.
@MainActor
@Suite struct IsolationGateTests {
    private let separate = IsolationCheck(codes: IsolationCodes(hostSave: 0, hostRead: 0, guestSave: 0, guestRead: 0, marker: -25300, hostReread: 0), isProof: true)
    private let exposed = IsolationCheck(codes: IsolationCodes(marker: 0), isProof: true)

    @Test func nothingIsKnownFromTheMomentALaunchStarts() {
        let gate = IsolationGate()
        var told: [IsolationOutcome] = []
        gate.onOutcome = { told.append($0) }
        gate.finished(separate)
        #expect(gate.outcome == .separate)
        gate.launchStarted()
        #expect(gate.outcome == .unknown)
        #expect(told == [.separate, .unknown])
    }

    /// The exposed screen stays up while it is being checked again.
    @Test func theLastCheckIsStillThereToShow() {
        let gate = IsolationGate()
        gate.finished(exposed)
        gate.launchStarted()
        #expect(gate.latest == exposed)
        gate.finished(separate)
        #expect(gate.latest == separate)
    }
}
