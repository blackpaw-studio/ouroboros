// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

/// The check connected to the switch for outside content, the way the app connects them.
@MainActor @Suite struct IsolationSwitchTests {
    private static let passed = IsolationCodes(hostSave: 0, hostRead: 0, guestSave: 0, guestRead: 0, marker: -25300, hostReread: 0)
    private static let found = IsolationCodes(hostSave: 0, hostRead: 0, guestSave: 0, guestRead: 0, marker: 0)
    private static let locked = IsolationCodes(hostSave: -25308)

    private let gate = IsolationGate(), outside = OutsideContentSwitch()

    init() { gate.onOutcome = { [outside] in outside.checked($0) } }

    private func launch(_ codes: IsolationCodes, isProof: Bool = true) {
        gate.launchStarted()
        gate.finished(IsolationCheck(codes: codes, isProof: isProof))
    }

    @Test func onlyALaunchThatWasFoundSeparateTurnsItOn() {
        launch(Self.passed)
        #expect(outside.isOn)
        gate.launchStarted()
        #expect(!outside.isOn, "nothing is known while the next launch is checked")
        for codes in [Self.locked, Self.found] {
            launch(codes)
            #expect(!outside.isOn && outside.outcome == gate.outcome)
        }
        launch(Self.passed)
        #expect(outside.isOn, "put right, it is on again")
    }

    /// A simulator doesn't keep apps apart the way a device does, so only the DEBUG override turns web access on there.
    @Test func noAnswerFromASimulatorTurnsItOn() {
        for codes in [Self.passed, Self.found, Self.locked] {
            launch(codes, isProof: false)
            #expect(!outside.isOn && outside.outcome == .unknown)
        }
        let forced = OutsideContentSwitch(forcedOn: true)
        forced.checked(.unknown)
        #expect(forced.isOn)
    }

    /// The old calculator stopped and was opened again during an edit, and this time the check couldn't tell.
    @Test func anEditKeepsTheToolsItBeganWithAndTheNextOneHasNone() {
        launch(Self.passed)
        let began = OutsideAccess(isOn: outside.isOn, hasSearchKey: true, isInUse: false)
        launch(Self.locked)
        #expect(began.hasTools && !began.forRepair.hasTools)
        #expect(!OutsideAccess(isOn: outside.isOn, hasSearchKey: true, isInUse: false).hasTools)
    }
}

/// A new version waits for an answer, and meanwhile the calculator turns out to be exposed.
@Suite struct IsolationQuestionTests {
    private static let one = EditSession.EditID(rawValue: 1)
    private static let network = OutsideContent(startsUsingWeb: true)
    private let asking = [EditSession.Event.submit("add rates"), .agentEnded(one, .succeeded(launched: false), sourceChanged: true, outside: network)]
        .reduce(EditSession()) { $0.applying($1).session }
    private let refused = EditSession.Event.cannotOpen(one, reason: IsolationCheck.refusal)

    @Test func exposedEndsTheQuestionAndACheckThatCouldNotTellKeepsIt() {
        #expect(EditLifecycle.endsQuestion(asking.phase, isExposed: true))
        #expect(!EditLifecycle.endsQuestion(asking.phase, isExposed: false))
        #expect(!EditLifecycle.endsQuestion(.readyToSwap, isExposed: true), "its own launch is refused")
        #expect(!EditLifecycle.endsQuestion(.idle, isExposed: true))
    }

    @Test func theChangeIsUndoneTheRequestIsKeptAndOpenDoesNothingAnyMore() {
        let step = asking.applying(refused)
        #expect(EditStatus(phase: .failed(.couldNotSwap(IsolationCheck.givenUp)), message: nil)?.detail == IsolationCopy.givenUpDetail)
        #expect(step.session.phase == .restoring(after: .failed(.couldNotSwap(IsolationCheck.refusal)), error: nil))
        #expect(step.effects == [.restoreSource(Self.one)])
        #expect(EditLifecycle.keptPromptChange(from: asking, to: step.session, isExposed: true) == .save("add rates"))
        #expect(step.session.applying(.open(Self.one)).session == step.session)
        let end = step.session.applying(.restored(Self.one)).session
        #expect(end.phase == .failed(.couldNotSwap(IsolationCheck.refusal)) && end.canRetry && end.canSubmit)
        #expect(EditLifecycle.keptPromptChange(from: step.session, to: end, isExposed: true) == .save("add rates"))
    }

    @Test func itMeansNothingForAnotherEditOrPhase() {
        #expect(asking.applying(.cannotOpen(EditSession.EditID(rawValue: 9), reason: "x")).session == asking)
        let opened = asking.applying(.open(Self.one)).session
        #expect(opened.applying(refused).session == opened)
        #expect(EditSession().applying(refused).session == EditSession())
    }
}

/// Send and Retry on the exposed screen look again first. Neither starts the AI there, and neither is ever stuck.
@Suite struct IsolationRecheckTests {
    private func send(_ text: String = "add a key", canSubmit: Bool = true, isRecoveryPending: Bool = false, isSettled: Bool = true,
                      isExposed: Bool) -> EditLifecycle.SendStep? {
        EditLifecycle.sendStep(text: text, canSubmit: canSubmit, isRecoveryPending: isRecoveryPending, isCalculatorSettled: isSettled, isExposed: isExposed)
    }

    @Test func sendChecksAgainWhileExposedAndBeginsOtherwise() {
        #expect(send(isExposed: true) == .checkAgain)
        #expect(send(isExposed: false) == .begin)
    }

    @Test(arguments: [true, false]) func sendWaitsForWhatEveryEditWaitsFor(isExposed: Bool) {
        #expect(send(" \n", isExposed: isExposed) == nil)
        #expect(send(canSubmit: false, isExposed: isExposed) == nil)
        #expect(send(isRecoveryPending: true, isExposed: isExposed) == nil)
        #expect(send(isSettled: false, isExposed: isExposed) == nil, "it is being opened or checked")
    }

    @Test(arguments: [EditSession.Phase.idle, .failed(.couldNotSwap(IsolationCheck.refusal)), .failed(.interrupted)])
    func retryChecksAgainWhileExposed(phase: EditSession.Phase) {
        #expect(EditLifecycle.opensBeforeRetry(phase: phase, isRecoveryPending: false, isExposed: true))
        #expect(!EditLifecycle.opensBeforeRetry(phase: phase, isRecoveryPending: false, isExposed: false), "put right, it is an ordinary Retry")
        #expect(EditLifecycle.opensBeforeRetry(phase: phase, isRecoveryPending: true, isExposed: false))
        #expect(EditLifecycle.retryRefusal(phase: phase, isRecoveryPending: false, isCalculatorSettled: true) == nil, "the exposed screen is settled")
    }

    /// A restore that failed is repeated, whatever the check said.
    @Test func retryOfARestoreIsStillThat() {
        #expect(!EditLifecycle.opensBeforeRetry(phase: .restoring(after: .idle, error: "full"), isRecoveryPending: true, isExposed: true))
    }
}

/// What the pill says of a version that was given up while it waited for Open, apart from one whose launch was refused.
@Suite struct IsolationNotOpenedWordsTests {
    @Test func aVersionGivenUpBeforeOpenSaysNothingWasTried() {
        let status = EditStatus(phase: .failed(.couldNotSwap(IsolationCheck.givenUp)), message: nil)
        #expect(status?.title == "The new version wasn't opened")
        #expect(status?.detail == "Your calculator's code could reach your AI key, so the change was undone. Your request is saved. Try it again after you re-sign the app.")
    }

    @Test func aRefusedLaunchKeepsItsOwnWords() {
        let status = EditStatus(phase: .failed(.couldNotSwap(IsolationCheck.refusal)), message: nil)
        #expect(status?.title == "Couldn't switch versions" && status?.detail == IsolationCopy.isExposed)
    }
}
