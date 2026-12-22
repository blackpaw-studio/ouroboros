// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import Observation
import Testing
@testable import EditRunKit

@MainActor @Suite struct PreviewDriverTests {
    // MARK: Typing delay

    @Test func nothingBuildsUntilOneAndAHalfSecondsAfterAnEdit() async throws {
        let f = try PreviewDriverFixture()
        try await f.goLive(f.file("One"))

        f.driver.edited(f.file("One"))
        try await f.until("the typing delay") { f.clock.sleeping == 1 }
        f.clock.advance(by: .milliseconds(1499))
        // Only the end of this sleep can start the build.
        #expect(f.clock.sleeping == 1)
        #expect(f.builder.targets.count == 1)

        f.clock.advance(by: .milliseconds(1))
        try await f.until("the rebuild") { f.builder.targets.count == 2 }
    }

    @Test func anotherEditStartsTheDelayAgain() async throws {
        let f = try PreviewDriverFixture()
        try await f.goLive(f.file("One"))

        f.driver.edited(f.file("One"))
        try await f.until("the first delay") { f.clock.sleeping == 1 }
        f.clock.advance(by: .seconds(1))
        f.driver.edited(f.file("One"))
        try await f.until("the second delay alone") { f.clock.sleepsStarted == 2 && f.clock.sleeping == 1 }
        f.clock.advance(by: .seconds(1))
        #expect(f.clock.sleeping == 1)
        #expect(f.builder.targets.count == 1)

        f.clock.advance(by: .milliseconds(500))
        try await f.until("the rebuild") { f.builder.targets.count == 2 }
    }

    @Test func closingEndsTheDelay() async throws {
        let f = try PreviewDriverFixture()
        try await f.goLive(f.file("One"))
        f.driver.edited(f.file("One"))
        try await f.until("the typing delay") { f.clock.sleeping == 1 }

        f.driver.close()

        #expect(f.clock.sleeping == 0)
        #expect(f.log.last == "stop")
    }

    // MARK: Saving

    @Test func everyBuildIsSavedFirst() async throws {
        let f = try PreviewDriverFixture()
        try await f.goLive(f.file("One"))
        f.driver.retry()
        try await f.until("the rebuild") { f.builder.targets.count == 2 }

        #expect(f.log == ["stop", "save", "build A.swift#0", "launch first", "save", "build A.swift#0"])
    }

    @Test func aFailedSaveStopsTheBuildAndSaysSo() async throws {
        let f = try PreviewDriverFixture()
        f.saveSucceeds = false
        f.driver.open(f.file("One"))
        try await f.until("the failure") { f.driver.state.pane?.problem != nil }

        #expect(f.driver.state.pane?.problem == .buildFailed(summary: PreviewDriverText.saveFailed))
        #expect(f.log == ["stop", "save"])
        #expect(!f.isMarked)

        f.saveSucceeds = true
        f.driver.retry()
        try await f.until("the build after Retry") { f.builder.isBuilding }
    }

    // MARK: Crash marker

    @Test(arguments: [PreviewBuildAttempt<String>.built("x"), .failed(summary: "x"), .busy])
    func theMarkerSurvivesOnlyAnUnfinishedBuild(_ attempt: PreviewBuildAttempt<String>) async throws {
        let f = try PreviewDriverFixture()
        f.driver.open(f.file("One"))
        try await f.until("the build") { f.builder.isBuilding }
        #expect(f.isMarked)
        #expect(PreviewCrashMarker(file: f.markerFile).needsResume, "what a relaunch after a crash would find")

        f.builder.finish(attempt)
        try await f.until("the marker to go") { !f.isMarked }
    }

    @Test func afterACrashEveryOpeningIsPausedUntilResume() async throws {
        let f = try PreviewDriverFixture(afterCrash: true)
        f.driver.open(f.file("One"))
        #expect(f.driver.state.pane?.pause == .afterCrash)
        f.driver.close()
        f.driver.open(f.file("One"))
        #expect(f.driver.state.pane?.pause == .afterCrash)
        #expect(f.builder.targets.isEmpty)

        f.driver.resume()
        try await f.until("the build after Resume") { f.builder.isBuilding }
        f.driver.close()
        f.driver.open(f.file("One"))
        #expect(f.driver.state.pane?.pause == nil)
        f.builder.finish(.failed(summary: "x"))
        try await f.until("the marker to go") { !f.isMarked }
    }

    // MARK: Busy compiler

    @Test func aBusyCompilerIsTriedAgainWithTheNewestText() async throws {
        let f = try PreviewDriverFixture()
        f.driver.open(f.file("One"))
        try await f.until("the first try") { f.builder.isBuilding }
        f.builder.finish(.busy)
        try await f.until("the wait") { f.clock.sleeping == 1 }
        #expect(f.driver.state.build?.ticket == 1, "still building, as far as the pane shows")
        #expect(f.driver.state.pane?.problem == nil)

        f.clock.advance(by: PreviewTiming.busyRetryDelay)
        try await f.until("the second try") { f.builder.isBuilding }
        f.builder.finish(.built("second try"))
        try await f.until("the launch") { f.log.last == "launch second try" }
        #expect(f.log == ["stop", "save", "build A.swift#0", "save", "build A.swift#0", "launch second try"])
    }

    @Test func aBuildNoLongerWantedIsNotTriedAgain() async throws {
        let f = try PreviewDriverFixture()
        f.driver.open(f.file("One"))
        try await f.until("the first try") { f.builder.isBuilding }
        f.builder.finish(.busy)
        try await f.until("the wait") { f.clock.sleeping == 1 }

        f.driver.close()
        f.clock.advance(by: PreviewTiming.busyRetryDelay)
        try await f.until("the build to be given up") { f.driver.state.build == nil }
        #expect(f.builder.targets.count == 1)
    }

    @Test func aRetryWhilePausedBuildsThePreviewWhereItIsNow() async throws {
        let f = try PreviewDriverFixture()
        f.driver.open(f.file("One", "Two"))
        f.driver.pick(try #require(f.driver.file?.previews.last))
        try await f.until("the pick's build") { f.builder.targets.last?.index == 1 }
        f.builder.finish(.busy)
        try await f.until("the wait") { f.clock.sleeping == 1 }

        f.driver.pause()
        f.driver.edited(f.file("Zero", "One", "Two"))
        f.clock.advance(by: PreviewTiming.busyRetryDelay)
        try await f.until("the second try") { f.builder.targets.last?.index == 2 }
    }

    // MARK: Choice

    @Test func anEditKeepsThePickedPreviewWhereverItMoves() async throws {
        let f = try PreviewDriverFixture()
        try await f.goLive(f.file("One", "Two"))
        f.driver.pick(try #require(f.driver.file?.previews.last))
        try await f.until("the pick's build") { f.builder.targets.last?.index == 1 }
        f.builder.finish(.built("picked"))
        try await f.until("the pick's launch") { f.log.last == "launch picked" }

        f.driver.edited(f.file("Zero", "One", "Two"))
        try await f.until("the typing delay") { f.clock.sleeping == 1 }
        f.clock.advance(by: PreviewTiming.typingDelay)
        try await f.until("the rebuild") { f.builder.targets.last?.index == 2 }
    }

    @Test func switchingFilesBuildsThatFilesPick() async throws {
        let f = try PreviewDriverFixture()
        try await f.goLive(f.file("One"))
        f.driver.show(PreviewFile(path: "B.swift", source: "#Preview { Text(\"\") }"))
        try await f.until("the other file's build") { f.builder.targets.last?.file == "B.swift" }
    }

    // MARK: Half-typed previews

    /// The build fails before the compiler runs (`MacroTraps`), so nothing replaces the live preview.
    @Test(arguments: [
        (names: ["One"], picked: 0, source: "#Preview(\"One\") { VStack { Text(\"\") }"),
        // Before the picked one, after it, and the picked one itself.
        (names: ["One", "Two"], picked: 1, source: "#Preview(\"One\") { VStack {\n#Preview(\"Two\") { Text(\"\") }"),
        (names: ["One", "Two"], picked: 0, source: "#Preview(\"One\") { Text(\"\") }\n#Preview(\"Two\") { VStack {"),
        (names: ["One", "Two"], picked: 1, source: "#Preview(\"One\") { Text(\"\") }\n#Preview(\"Two\") { VStack {"),
    ])
    func anUnclosedPreviewFailsToBuildAndKeepsTheLiveOne(names: [String], picked: Int, source: String) async throws {
        let f = try PreviewDriverFixture()
        let whole = f.file(names)
        f.driver.open(whole)
        f.driver.pick(whole.previews[picked])
        try await f.until("the first build") { f.builder.isBuilding }
        if f.builder.targets.last?.index != picked {
            f.builder.finish(.failed(summary: "replaced by the pick"))
            try await f.until("the pick's build") { f.builder.targets.last?.index == picked && f.builder.isBuilding }
        }
        f.builder.finish(.built("good"))
        try await f.until("the launch") { f.log.last == "launch good" }
        let guest = f.driver.state.pane?.guest
        let target = f.driver.state.pane?.target

        f.driver.edited(PreviewFile(path: "A.swift", source: source))
        #expect(f.driver.state.pane?.target == target, "the menu still names the live preview")
        try await f.until("the typing delay") { f.clock.sleeping == 1 }
        f.clock.advance(by: PreviewTiming.typingDelay)
        try await f.until("the build") { f.builder.isBuilding }
        f.builder.finish(.failed(summary: MacroTraps.unclosedMessage))
        try await f.until("the failure") { f.driver.state.pane?.problem != nil }

        #expect(f.driver.state.pane?.problem == .buildFailed(summary: MacroTraps.unclosedMessage))
        #expect(f.driver.state.pane?.guest == guest)
        #expect(f.log.suffix(3) == ["launch good", "save", "build A.swift#\(picked)"])
    }

    @Test func openingAFileWhoseOnlyPreviewIsUnclosedReportsItInsteadOfNoPreviews() async throws {
        let f = try PreviewDriverFixture()
        f.driver.open(PreviewFile(path: "A.swift", source: "#Preview {"))
        try await f.until("the build") { f.builder.targets == [.init(file: "A.swift", index: 0)] }
    }

    @Test func deletingTheOnlyPreviewStillStopsIt() async throws {
        let f = try PreviewDriverFixture()
        try await f.goLive(f.file("One"))
        f.driver.edited(PreviewFile(path: "A.swift", source: "import SwiftUI"))
        try await f.until("the typing delay") { f.clock.sleeping == 1 }
        f.clock.advance(by: PreviewTiming.typingDelay)
        try await f.until("the stop") { f.log.last == "stop" }
        #expect(f.driver.state.pane?.target == nil)
        #expect(f.builder.targets.count == 1)
    }

    // MARK: Guest

    @Test func theGuestReportsItsFirstFrameAndItsEnd() async throws {
        let f = try PreviewDriverFixture()
        try await f.goLive(f.file("One"))
        #expect(f.driver.state.pane?.guest?.hasDrawn == false)
        f.launcher.draw()
        #expect(f.driver.state.pane?.guest?.hasDrawn == true)

        f.launcher.end(.crashed(lastError: "boom"))
        try await f.until("the crash") { f.driver.state.pane?.problem == .ended(.crashed(lastError: "boom")) }
    }

    @Test func closingRightAfterABuildLaunchesNothing() async throws {
        let f = try PreviewDriverFixture()
        f.driver.open(f.file("One"))
        try await f.until("the build") { f.builder.isBuilding }

        // Queued as the driver takes the result, so the close runs before the task the driver then starts to launch it.
        withObservationTracking { _ = f.driver.state } onChange: {
            Task { @MainActor in f.driver.close() }
        }
        f.builder.finish(.built("late"))
        try await f.until("the close") { f.driver.state.pane == nil }
        await Task {}.value

        #expect(f.log == ["stop", "save", "build A.swift#0", "stop"])
    }

    @Test func anAgentTurnRefreshesOnceAtItsEnd() async throws {
        let f = try PreviewDriverFixture()
        try await f.goLive(f.file("One"))
        f.driver.agentStarted()
        f.driver.edited(f.file("One"))
        f.driver.edited(f.file("One"))
        #expect(f.clock.sleepsStarted == 0)
        #expect(f.driver.state.build == nil)
        f.driver.agentEnded()
        try await f.until("the refresh") { f.builder.targets.count == 2 }
    }
}
