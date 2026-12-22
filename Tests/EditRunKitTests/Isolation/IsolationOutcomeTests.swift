// SPDX-License-Identifier: Apache-2.0
import Foundation
import GuestCapture
import Testing
@testable import EditRunKit

/// What the status codes of one check mean. A false "exposed" locks the person out of the calculator, and a false
/// "separate" gives the calculator's code a way to the AI key, so everything that isn't certain is "unknown".
@Suite struct IsolationOutcomeTests {
    private static let notFound: Int32 = -25300, locked: Int32 = -25308
    private static let clean = IsolationCodes(hostSave: 0, hostRead: 0, guestSave: 0, guestRead: 0, marker: notFound, hostReread: 0)

    private func with(_ change: (inout IsolationCodes) -> Void) -> IsolationCodes {
        var codes = Self.clean
        change(&codes)
        return codes
    }

    @Test func aMarkerThatIsNotFoundAfterEveryControlPassedIsSeparate() {
        #expect(IsolationOutcome(Self.clean, isProof: true) == .separate)
    }

    @Test func aMarkerTheCalculatorFindsIsExposed() {
        #expect(IsolationOutcome(with { $0.marker = 0 }, isProof: true) == .exposed)
    }

    /// Its name is new for each launch, so finding it proves that it was saved, whatever the controls say.
    @Test func aMarkerThatIsFoundIsExposedWhateverTheControlsSay() {
        #expect(IsolationOutcome(IsolationCodes(marker: 0), isProof: true) == .exposed)
    }

    @Test(arguments: [locked, -25291, -25293, -34018, -50, -25299, 1, Int32.max, nil])
    func aMarkerWithAnyOtherAnswerIsUnknown(code: Int32?) {
        #expect(IsolationOutcome(with { $0.marker = code }, isProof: true) == .unknown)
    }

    @Test(arguments: [\IsolationCodes.hostSave, \.hostRead, \.guestSave, \.guestRead, \.hostReread], [locked, notFound, -34018, 1, nil])
    func aControlThatDidNotPassIsUnknown(control: WritableKeyPath<IsolationCodes, Int32?> & Sendable, code: Int32?) {
        #expect(IsolationOutcome(with { $0[keyPath: control] = code }, isProof: true) == .unknown)
    }

    @Test func nothingCheckedIsUnknown() {
        #expect(IsolationOutcome(IsolationCodes(), isProof: true) == .unknown)
        #expect(IsolationCheck.notRun.outcome == .unknown)
    }

    /// A simulator doesn't keep apps' keychains apart as a device does, so nothing it answers is proof.
    @Test func whatASimulatorAnswersIsNeverProof() {
        #expect(IsolationOutcome(Self.clean, isProof: false) == .unknown)
        #expect(IsolationOutcome(with { $0.marker = 0 }, isProof: false) == .unknown)
    }

    /// The extension decides by itself not to load the calculator, so it must never load what the app calls exposed, nor
    /// refuse what the app calls anything else.
    @Test(arguments: [0, notFound, locked, 1, OSW_ISOLATION_NOT_RUN], [true, false])
    func theExtensionRefusesExactlyWhatTheAppCallsExposed(marker: Int32, isProof: Bool) {
        let guest = osw_isolation_codes(save: 0, read: 0, marker: marker)
        let codes = IsolationCodes(hostSave: 0, hostRead: 0, guestSave: 0, guestRead: 0, marker: marker == OSW_ISOLATION_NOT_RUN ? nil : marker)
        #expect((osw_isolation_refuses(guest, isProof ? 1 : 0) != 0) == (IsolationOutcome(codes, isProof: isProof) == .exposed))
    }

    @Test(arguments: IsolationOutcome.allCases)
    func aForcedOutcomeComesOutAsItself(outcome: IsolationOutcome) {
        var codes = Self.clean
        codes.marker = outcome.forcedMarker
        #expect(IsolationOutcome(codes, isProof: true) == outcome)
    }
}
