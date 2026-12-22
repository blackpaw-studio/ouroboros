// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// Where holding the ring leads, and when it is refused.
@Suite struct GoBackRuleTests {
    private func version(_ number: Int, parent: Int?) -> Version {
        Version(number: number, record: VersionRecord(prompt: "", summary: "", date: .distantPast, parent: parent, buildNumber: number, executableHash: ""))
    }
    private var usable: [Version] { [version(0, parent: nil), version(1, parent: 0), version(2, parent: 1), version(3, parent: 1)] }

    @Test func itGoesToTheVersionTheCurrentOneWasMadeFrom() {
        #expect(GoBackRule.target(current: 3, checked: nil, usable: usable) == 1)
        #expect(GoBackRule.target(current: 0, checked: nil, usable: usable) == nil)
        #expect(GoBackRule.target(current: nil, checked: nil, usable: []) == nil)
    }

    /// Nothing is current until it has passed its check, so the version from before is.
    @Test func duringACheckItUndoesTheVersionBeingChecked() {
        #expect(GoBackRule.target(current: 3, checked: 4, usable: usable) == 3)
        #expect(GoBackRule.target(current: 3, checked: 1, usable: usable) == 3, "a version gone back to, as well")
        #expect(GoBackRule.target(current: 3, checked: 3, usable: usable) == 1, "the same version on other data")
        #expect(GoBackRule.target(current: 3, checked: 4, usable: []) == nil, "opened anyway: the one from before is damaged")
    }

    @Test func itIsRefusedWithAReasonWhileAnythingIsInTheWay() {
        func refusal(_ phase: EditSession.Phase, _ activity: SwapCover.Activity? = nil, pending: Bool = false) -> String? {
            GoBackRule.refusal(phase: phase, activity: activity, isRecoveryPending: pending)
        }
        for phase in [EditSession.Phase.writing, .building, .fixing, .cancelling, .readyToSwap, .restoring(after: .idle, error: nil)] {
            #expect(refusal(phase) == GoBackRule.editRunning)
        }
        #expect(refusal(.idle) == nil && refusal(.failed(.didNotBuild)) == nil)
        #expect(refusal(.idle, pending: true) == GoBackRule.recoveryDue)
        #expect(refusal(.idle, .switching) == GoBackRule.switching && refusal(.swapping, .switching) == GoBackRule.switching)
    }

    /// Going back worked but couldn't be saved. Nothing is to be undone.
    @Test func aVersionGoneBackToThatIsNotSavedIsRefusedWithThat() {
        #expect(GoBackRule.refusal(phase: .idle, activity: nil, isRecoveryPending: true, isUnsaved: true) == GoBackRule.notSaved)
    }

    /// The sheet can't open while the cover may have to go up.
    @Test func aTapOnTheRingIsRefusedWithAReasonWhileAVersionIsPutInPlaceOrChecked() {
        #expect(GoBackRule.sheetRefusal(activity: nil) == nil)
        #expect(GoBackRule.sheetRefusal(activity: .switching) == GoBackRule.switching)
        #expect(GoBackRule.sheetRefusal(activity: .checking) == GoBackRule.checking)
    }

    /// There is no Cancel then, so it must not be what the person is told to use.
    @Test func aVersionThatCouldNotBeSavedIsRefusedWithRetry() {
        let told = GoBackRule.refusal(phase: .finishing(error: "full"), activity: nil, isRecoveryPending: false)
        #expect(told?.contains("Retry") == true && told?.localizedCaseInsensitiveContains("cancel") == false, "\(told ?? "nothing")")
    }

    @Test func aCheckCanBeLeftWhetherOrNotItIsAnEdits() {
        for phase in [EditSession.Phase.proving, .idle] {
            #expect(GoBackRule.refusal(phase: phase, activity: .checking, isRecoveryPending: false) == nil)
        }
    }
}
