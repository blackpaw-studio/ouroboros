// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

private func version(_ number: Int, from parent: Int?) -> Version {
    Version(number: number, record: VersionRecord(prompt: "", summary: "", date: .distantPast, parent: parent, buildNumber: nil, executableHash: ""))
}

@Suite struct VersionRulesTests {
    private let history = [version(0, from: nil), version(1, from: 0), version(2, from: 1), version(3, from: 2), version(4, from: 1)]

    @Test func backFromAVersionIsTheOneItWasMadeFrom() {
        #expect(VersionRules.previous(of: 4, in: history) == 1)
        #expect(VersionRules.previous(of: 3, in: history) == 2)
    }

    @Test func versionZeroHasNothingBeforeIt() {
        #expect(VersionRules.previous(of: 0, in: history) == nil)
    }

    @Test func aMissingParentFallsToTheNextOlderVersion() {
        #expect(VersionRules.previous(of: 4, in: history.filter { $0.number != 1 }) == 0)
    }

    @Test func withNothingAsOldAsTheParentTheNewestOlderVersionIsUsed() {
        #expect(VersionRules.previous(of: 4, in: history.filter { $0.number > 1 }) == 3)
    }

    @Test func aDamagedVersionStillHasOneToGoBackTo() {
        #expect(VersionRules.previous(of: 3, in: history.filter { $0.number != 3 }) == 2)
    }

    @Test func aDamagedVersionsKnownParentIsUsed() {
        #expect(VersionRules.previous(of: 4, in: history.filter { $0.number != 4 }, parent: 1) == 1)
    }

    @Test func aRecordNamingALaterParentNeverGoesForward() {
        #expect(VersionRules.previous(of: 1, in: [version(0, from: nil), version(1, from: 4), version(4, from: 1)]) == 0)
    }
}
