// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

/// The editor and the agent as the project screen reports them, each update compared with the one before. SwiftUI can
/// merge several changes into one update, or deliver none while a cover hides the screen.
@MainActor @Suite struct PreviewFollowTests {
    private func editor(_ path: String? = "A.swift", revision: Int = 0, agent: Bool = false) -> PreviewEditorState {
        PreviewEditorState(path: path, revision: revision, isAgentWorking: agent)
    }

    /// A live preview of A.swift with its agent idle.
    private func live() async throws -> PreviewDriverFixture {
        let f = try PreviewDriverFixture()
        f.driver.follow(editor()) { f.file("One") }
        try await f.goLive(f.file("One"))
        return f
    }

    @Test func anEditRebuildsAfterTheTypingDelay() async throws {
        let f = try await live()
        f.driver.follow(editor(revision: 1)) { f.file("One") }
        try await f.until("the typing delay") { f.clock.sleeping == 1 }
        #expect(f.builder.targets.count == 1)
        f.clock.advance(by: PreviewTiming.typingDelay)
        try await f.until("the rebuild") { f.builder.targets.count == 2 }
    }

    @Test func theSameStateAgainChangesNothing() async throws {
        let f = try await live()
        f.driver.follow(editor()) { f.file("One") }
        #expect(f.driver.state.revision == 0)
        #expect(f.driver.state.build == nil)
        #expect(f.clock.sleepsStarted == 0)
    }

    @Test func anotherFileBuildsAtOnceEvenIfItsTextChangedToo() async throws {
        let f = try await live()
        f.driver.follow(editor("B.swift", revision: 1)) { PreviewFile(path: "B.swift", source: "#Preview { Text(\"\") }") }
        try await f.until("the other file's build") { f.builder.targets.last?.file == "B.swift" }
        #expect(f.clock.sleepsStarted == 0)
    }

    @Test func aDriverMadeInTheMiddleOfATurnWaitsForItsEnd() async throws {
        let f = try PreviewDriverFixture()
        f.driver.follow(editor(agent: true)) { f.file("One") }
        f.driver.open(f.file("One"))
        #expect(f.driver.state.isAgentWorking)
        #expect(f.driver.state.build == nil)

        f.driver.follow(editor()) { f.file("One") }
        try await f.until("the build after the turn") { f.builder.targets.count == 1 }
    }

    /// The turn's last write and its end reach the pane together: the write must not start a second build or a delay.
    @Test func aTurnThatEndsWithAnEditRefreshesOnceAndAtOnce() async throws {
        let f = try await live()
        f.driver.follow(editor(agent: true)) { f.file("One") }
        f.driver.follow(editor(revision: 3)) { f.file("One") }
        try await f.until("the refresh") { f.builder.targets.count == 2 }
        f.builder.finish(.built("refreshed"))
        try await f.until("the launch") { f.log.last == "launch refreshed" }
        #expect(f.clock.sleepsStarted == 0)
        #expect(f.driver.state.build == nil)
    }

    /// A pane that is closed isn't told of edits, but must know of a turn before it opens.
    @Test func theFileIsReadOnlyWhileThePaneIsOpen() throws {
        let f = try PreviewDriverFixture()
        var reads = 0
        f.driver.follow(editor()) { reads += 1; return nil }
        f.driver.follow(editor(revision: 1, agent: true)) { reads += 1; return nil }
        #expect(reads == 0)
        #expect(f.driver.state.isAgentWorking)
    }

    // MARK: What the pane says

    @Test func theNoticeSaysWhyThePreviewIsNotKeepingUp() async throws {
        let f = try await live()
        #expect(f.driver.state.notice == nil)
        f.driver.pause()
        #expect(f.driver.state.notice == PreviewNotice.paused)
        f.driver.follow(editor(revision: 1)) { f.file("One") }
        #expect(f.driver.state.notice == PreviewNotice.pausedOutOfDate)
        f.driver.follow(editor(revision: 1, agent: true)) { f.file("One") }
        #expect(f.driver.state.notice == PreviewNotice.agentWorking)
    }

    @Test func aFailedBuildIsTheNoticeEvenWhilePaused() async throws {
        let f = try await live()
        f.driver.retry()
        try await f.until("the rebuild") { f.builder.targets.count == 2 }
        f.builder.finish(.failed(summary: "no such type"))
        try await f.until("the failure") { f.driver.state.pane?.problem != nil }
        f.driver.pause()
        #expect(f.driver.state.notice == f.driver.state.pane?.failureNotice)
        #expect(f.driver.state.notice != nil)
    }
}
