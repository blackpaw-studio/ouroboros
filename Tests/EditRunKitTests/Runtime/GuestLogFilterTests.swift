// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import GuestCapture
import Testing
@testable import EditRunKit

/// `osw_log_entry_kept`, the rule the guest applies to each OSLogStore entry.
@Suite struct GuestLogFilterTests {
    @Test func aGuestsOwnSubsystemIsKept() {
        // The guest's bundle ID as the host makes it, and the e2e fixture's.
        #expect(osw_log_entry_kept(ProjectStore.bundlePrefix + "1A2B3C", "Fixture") == 1)
        #expect(osw_log_entry_kept("fixture.todo", "Fixture") == 1)
    }

    @Test func subsystemsThatMerelyStartLikeTheHostsAreKept() {
        #expect(osw_log_entry_kept("studio.blackpaw.ouroboros.guest", "G") == 1)
        #expect(osw_log_entry_kept("com.kdt.livecontainer.mine", "G") == 1)
    }

    @Test func appleAndHostSubsystemsAreDropped() {
        #expect(osw_log_entry_kept("com.apple.UIKit", "UIKitCore") == 0)
        #expect(osw_log_entry_kept("studio.blackpaw.ouroboros", "Ouroboros") == 0)
        #expect(osw_log_entry_kept("com.kdt.livecontainer", "LiveContainerShared") == 0)
    }

    @Test func nslogLinesAreDroppedButOtherDefaultLogEntriesKept() {
        #expect(osw_log_entry_kept("", "Foundation") == 0)
        #expect(osw_log_entry_kept(nil, "CoreFoundation") == 0)
        #expect(osw_log_entry_kept("", "Fixture") == 1)
        #expect(osw_log_entry_kept(nil, nil) == 1)
    }
}
