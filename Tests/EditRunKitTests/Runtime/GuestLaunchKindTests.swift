// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

@Suite struct GuestLaunchKindTests {
    @Test func theAppOwnsEveryPieceOfEditorRunState() {
        let kind = GuestLaunchKind.app
        #expect(kind.stampsLastLaunch)
        #expect(kind.countsAsRunningApp)
        #expect(kind.servesNotifications)
        #expect(kind.reportsToEditor)
    }

    @Test func aPreviewOwnsNoneOfIt() {
        let kind = GuestLaunchKind.preview
        #expect(!kind.stampsLastLaunch)
        #expect(!kind.countsAsRunningApp)
        #expect(!kind.servesNotifications)
        #expect(!kind.reportsToEditor)
    }

    @Test func aTestsRunKeepsTodaysBehaviourButNeverStampsALaunch() {
        // Today a tests guest sets the running project, reports and serves notifications. Its launch resolves on exit,
        // never on a first scene, so it has never stamped the project as launched.
        let kind = GuestLaunchKind.tests
        #expect(!kind.stampsLastLaunch)
        #expect(kind.countsAsRunningApp)
        #expect(kind.servesNotifications)
        #expect(kind.reportsToEditor)
    }

    @Test func eachKindMapsFromTheBuildModeThatMakesItsGuest() {
        #expect(GuestLaunchKind(BuildMode.app) == .app)
        #expect(GuestLaunchKind(BuildMode.tests) == .tests)
        #expect(GuestLaunchKind(BuildMode.preview(file: "A.swift", index: 0)) == .preview)
    }
}
