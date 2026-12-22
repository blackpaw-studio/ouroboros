// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

@Suite struct SignPolicyTests {
    @Test func theTestsSlotIsForceSignedEveryTimeAndTheAppOnlyAtFirst() {
        let app = "studio.blackpaw.guest.hello"
        #expect(SignPolicy.forcesSign(bundleId: app, alreadySigned: false))
        #expect(!SignPolicy.forcesSign(bundleId: app, alreadySigned: true))
        #expect(SignPolicy.forcesSign(bundleId: BuildMode.testsBundleID(for: app), alreadySigned: true))
    }

    /// Previews embed no frameworks and Run re-signs a relinked app the same way: the app rule, first launch only.
    @Test func aPreviewSlotIsForceSignedAtFirstLaunchOnly() {
        let preview = BuildMode.previewBundleID(for: "studio.blackpaw.guest.hello")
        #expect(SignPolicy.forcesSign(bundleId: preview, alreadySigned: false))
        #expect(!SignPolicy.forcesSign(bundleId: preview, alreadySigned: true))
    }
}
