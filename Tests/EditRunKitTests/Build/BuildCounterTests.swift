// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

@Suite struct BuildCounterTests {
    private func freshDefaults() -> UserDefaults {
        let name = "BuildCounterTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func countsUpFromOne() {
        let defaults = freshDefaults()
        let first = BuildCounter.app.next(in: defaults)
        let second = BuildCounter.app.next(in: defaults)
        #expect(first == 1)
        #expect(second == 2)
    }

    @Test func aPreviewBuildNeverMovesTheAppsNumber() {
        let defaults = freshDefaults()
        _ = BuildCounter.app.next(in: defaults)
        #expect(BuildCounter.preview.next(in: defaults) == 1)
        #expect(BuildCounter.preview.next(in: defaults) == 2)
        #expect(BuildCounter.app.next(in: defaults) == 2)
    }

    @Test func theAppCounterKeepsTheKeyExistingInstallsAlreadyUse() {
        #expect(BuildCounter.app.key == "guestBuildNumber")
    }
}
