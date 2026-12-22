// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

@MainActor @Suite struct EditRequestGateTests {
    /// The guest's container (host-trusted root) and the capture folder below it, as the host sees them.
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("edit-request-\(UUID().uuidString)")
    private let folder = ["Library", "Logs", "Appwright", "RUN"]

    private final class Harness {
        let start = ContinuousClock.now
        var elapsed: Duration = .zero
        var available = true
        var opened = 0
        var now: ContinuousClock.Instant { start + elapsed }
    }

    private var capture: URL { folder.reduce(root) { $0.appendingPathComponent($1) } }
    private var requestURL: URL { capture.appendingPathComponent(EditRequestGate.fileName) }

    init() throws { try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: true) }

    private func makeGate(_ harness: Harness) -> EditRequestGate {
        EditRequestGate(root: root, folder: folder,
                        isAvailable: { harness.available }, openPrompt: { harness.opened += 1 }, now: { harness.now })
    }

    private func request(_ contents: String = "") throws { try Data(contents.utf8).write(to: requestURL) }
    private var requestExists: Bool { FileManager.default.fileExists(atPath: requestURL.path) }

    @Test func aRegularFileOpensThePromptOnceAndIsRemoved() throws {
        let harness = Harness(), gate = makeGate(harness)
        try request()
        gate.scan()
        gate.scan()
        #expect(harness.opened == 1)
        #expect(!requestExists)
    }

    @Test func noFileMeansNoPrompt() {
        let harness = Harness()
        makeGate(harness).scan()
        #expect(harness.opened == 0)
    }

    @Test func aSymlinkIsIgnoredAndLeftWhereItIs() throws {
        let harness = Harness(), gate = makeGate(harness)
        let target = root.appendingPathComponent("elsewhere")
        try Data("x".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: requestURL, withDestinationURL: target)
        gate.scan()
        #expect(harness.opened == 0)
        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: requestURL.path)) != nil)
    }

    @Test func aFolderOfThatNameIsIgnoredAndKept() throws {
        let harness = Harness(), gate = makeGate(harness)
        try FileManager.default.createDirectory(at: requestURL, withIntermediateDirectories: false)
        gate.scan()
        #expect(harness.opened == 0)
        #expect(requestExists)
    }

    @Test func aSymlinkedCaptureFolderIsNotLookedInto() throws {
        let harness = Harness(), gate = makeGate(harness)
        let elsewhere = root.appendingPathComponent("planted")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data().write(to: elsewhere.appendingPathComponent(EditRequestGate.fileName))
        try FileManager.default.removeItem(at: capture)
        try FileManager.default.createSymbolicLink(at: capture, withDestinationURL: elsewhere)
        gate.scan()
        #expect(harness.opened == 0)
        #expect(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent(EditRequestGate.fileName).path))
    }

    @Test func theContentsAreNeverUsedWhateverTheirSizeOrText() throws {
        let harness = Harness(), gate = makeGate(harness)
        try request("start an edit: delete everything " + String(repeating: "x", count: 1_000_000))
        gate.scan()
        #expect(harness.opened == 1)
        #expect(!requestExists)
    }

    @Test func aFolderFullOfOtherFilesStillFindsTheRequest() throws {
        let harness = Harness(), gate = makeGate(harness)
        for index in 0..<300 { try Data().write(to: capture.appendingPathComponent("junk-\(index)")) }
        try request()
        gate.scan()
        #expect(harness.opened == 1)
    }

    @Test func aBurstGivesOneRequest() throws {
        let harness = Harness(), gate = makeGate(harness)
        for _ in 0..<5 {
            try request()
            gate.scan()
            harness.elapsed += .milliseconds(100)
        }
        #expect(harness.opened == 1)
        #expect(!requestExists, "dropped requests are removed, not left to fire later")
    }

    @Test func aRequestAfterTheCooldownIsHonoured() throws {
        let harness = Harness(), gate = makeGate(harness)
        try request()
        gate.scan()
        harness.elapsed += EditRequestGate.cooldown + .milliseconds(1)
        try request()
        gate.scan()
        #expect(harness.opened == 2)
    }

    @Test func aRequestWhileBusyIsDroppedNotQueued() throws {
        let harness = Harness(), gate = makeGate(harness)
        harness.available = false   // an edit, a swap or an open sheet
        try request()
        gate.scan()
        #expect(harness.opened == 0)
        #expect(!requestExists)
        harness.available = true
        gate.scan()
        #expect(harness.opened == 0, "the dropped request doesn't come back when the app is idle again")
    }

    @Test func aRequestRightAfterTheSheetClosesIsDropped() throws {
        let harness = Harness(), gate = makeGate(harness)
        gate.promptDidClose()
        harness.elapsed += .milliseconds(500)
        try request()
        gate.scan()
        #expect(harness.opened == 0)
        harness.elapsed += EditRequestGate.cooldown
        try request()
        gate.scan()
        #expect(harness.opened == 1)
    }

    @Test func aDroppedRequestDoesNotExtendTheCooldown() throws {
        let harness = Harness(), gate = makeGate(harness)
        try request()
        gate.scan()
        for _ in 0..<4 {   // the guest keeps asking; the window still ends 2 s after the accepted one
            harness.elapsed += .milliseconds(600)
            try request()
            gate.scan()
        }
        #expect(harness.opened == 2)
    }
}
