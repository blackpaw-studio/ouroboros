// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

/// Whether the app was in front when its process ended, as the next one finds it.
@Suite struct AwayMarkTests {
    private func withMark(_ body: (AwayMark) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("away-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(AwayMark(folder: folder))
    }

    @Test func aProcessThatDiesInFrontLeavesNoMark() {
        withMark { mark in
            #expect(!mark.isSet, "the very first launch")
            mark.returned()
            #expect(!mark.isSet)
            mark.left(); mark.returned()
            #expect(!mark.isSet)
        }
    }

    @Test func oneThatEndsWhileTheAppIsAwayDoes() {
        withMark { mark in
            mark.returned(); mark.left()
            #expect(mark.isSet)
            mark.left()
            #expect(mark.isSet, "inactive first, then in the background")
        }
    }
}
