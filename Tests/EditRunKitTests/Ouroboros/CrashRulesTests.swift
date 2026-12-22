// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

@Suite struct CrashRulesTests {
    private let t0 = Date(timeIntervalSince1970: 10_000)

    @Test func theFirstCrashRelaunches() {
        var rules = CrashRules()
        #expect(rules.ended(at: t0, wasActive: true, hasPrevious: true, version: 5) == .relaunch)
    }

    @Test func aSecondCrashWithinASixtySecondWindowGoesBack() {
        var rules = CrashRules()
        _ = rules.ended(at: t0, wasActive: true, hasPrevious: true, version: 5)
        #expect(rules.ended(at: t0 + 59, wasActive: true, hasPrevious: true, version: 5) == .goBack)
    }

    @Test func aCrashAfterTheWindowRelaunchesAgain() {
        var rules = CrashRules()
        _ = rules.ended(at: t0, wasActive: true, hasPrevious: true, version: 5)
        #expect(rules.ended(at: t0 + 61, wasActive: true, hasPrevious: true, version: 5) == .relaunch)
        // The window restarts from that crash.
        #expect(rules.ended(at: t0 + 100, wasActive: true, hasPrevious: true, version: 5) == .goBack)
    }

    @Test func anExitWhileInactiveCountsAsNeither() {
        var rules = CrashRules()
        _ = rules.ended(at: t0, wasActive: true, hasPrevious: true, version: 5)
        #expect(rules.ended(at: t0 + 10, wasActive: false, hasPrevious: true, version: 5) == .relaunch)
        // The inactive exit did not start a window or consume one.
        #expect(rules.ended(at: t0 + 30, wasActive: true, hasPrevious: true, version: 5) == .goBack)
        var fresh = CrashRules()
        _ = fresh.ended(at: t0, wasActive: false, hasPrevious: true, version: 5)
        #expect(fresh.ended(at: t0 + 10, wasActive: true, hasPrevious: true, version: 5) == .relaunch)
    }

    @Test func theVersionWeWentBackToGetsTheSameRule() {
        var rules = CrashRules()
        _ = rules.ended(at: t0, wasActive: true, hasPrevious: true, version: 5)
        #expect(rules.ended(at: t0 + 20, wasActive: true, hasPrevious: true, version: 5) == .goBack)
        #expect(rules.ended(at: t0 + 30, wasActive: true, hasPrevious: true, version: 5) == .relaunch)
        #expect(rules.ended(at: t0 + 40, wasActive: true, hasPrevious: true, version: 5) == .goBack)
    }

    @Test func aSecondCrashWithNothingToGoBackToShowsTheHostScreen() {
        var rules = CrashRules()
        _ = rules.ended(at: t0, wasActive: true, hasPrevious: false, version: 5)
        #expect(rules.ended(at: t0 + 20, wasActive: true, hasPrevious: false, version: 5) == .hostScreen)
    }

    @Test func afterTheHostScreenTheCountStartsOver() {
        var rules = CrashRules()
        _ = rules.ended(at: t0, wasActive: true, hasPrevious: false, version: 5)
        _ = rules.ended(at: t0 + 1, wasActive: true, hasPrevious: false, version: 5)
        #expect(rules.ended(at: t0 + 2, wasActive: true, hasPrevious: false, version: 5) == .relaunch)
    }

    /// During an edit or a warm-up, or with no crash report: nothing says the version is to blame.
    @Test func exitsItIsNotToBlameForAreCountedApartAndOnlyEndTheRelaunching() {
        var rules = CrashRules()
        #expect(rules.ended(at: t0, wasActive: true, isToBlame: false, hasPrevious: true, version: 5) == .relaunch)
        #expect(rules.ended(at: t0 + 1, wasActive: true, hasPrevious: true, version: 5) == .relaunch, "its first crash")
        #expect(rules.ended(at: t0 + 59, wasActive: true, isToBlame: false, hasPrevious: true, version: 5) == .hostScreen)
        #expect(rules.ended(at: t0 + 60, wasActive: true, hasPrevious: true, version: 5) == .goBack, "its second")
        #expect(rules.ended(at: t0 + 61, wasActive: true, isToBlame: false, hasPrevious: true, version: 5) == .relaunch, "counted from the start")
    }

    @Test func crashesOfDifferentVersionsDoNotAddUp() {
        var rules = CrashRules()
        _ = rules.ended(at: t0, wasActive: true, hasPrevious: true, version: 5)
        // The user goes back to v4, which crashes once within 60 s of v5's crash.
        #expect(rules.ended(at: t0 + 20, wasActive: true, hasPrevious: true, version: 4) == .relaunch)
        #expect(rules.ended(at: t0 + 30, wasActive: true, hasPrevious: true, version: 4) == .goBack)
    }
}
