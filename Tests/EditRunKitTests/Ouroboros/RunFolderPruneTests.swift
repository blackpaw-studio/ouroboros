// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// The folders each build and launch leaves in Documents/runs.
@Suite struct RunFolderPruneTests {
    private final class Fixture {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RunFolderPruneTests-\(UUID().uuidString)")
        var runs: URL { base.appendingPathComponent("runs") }
        var folders: RunFolders { RunFolders(root: runs) }

        init() throws { try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: base) }

        @discardableResult
        func put(_ path: String, in folder: URL? = nil) throws -> URL {
            let file = (folder ?? runs).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: file)
            return file
        }
        func link(_ path: String, to target: URL) throws {
            try FileManager.default.createSymbolicLink(at: runs.appendingPathComponent(path), withDestinationURL: target)
        }
        var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []).sorted() }
    }

    private func name(_ n: Int) -> String { String(format: "2026-12-17T%06dZ-Calculator-b%d", n, n) }

    @Test func theNewestTwentyStayAndTheGateRecordIsNeverTouched() throws {
        let f = try Fixture()
        for n in 1...25 { try f.put("\(name(n))/log.txt") }
        try f.put("ouroboros-gate/gate.jsonl")
        f.folders.prune()
        #expect(f.names == (6...25).map(name) + ["ouroboros-gate"])
    }

    @Test func whatIsNotARunFolderStays() throws {
        let f = try Fixture()
        for n in 1...21 { try f.put("\(name(n))/log.txt") }
        let others = ["notes", "2026-12-17", "0000", ".hidden"]
        for other in others { try f.put("\(other)/file") }
        try f.put("2026-12-16T000000Z-a-file")
        f.folders.prune()
        #expect(!f.names.contains(name(1)) && f.names.contains("2026-12-16T000000Z-a-file"))
        #expect(others.allSatisfy(f.names.contains))
    }

    /// A link can lead anywhere, such as to the saved versions.
    @Test func nothingIsDeletedThroughALink() throws {
        let f = try Fixture()
        let outside = try f.put("outside/keep.txt", in: f.base)
        for n in 2...22 { try f.put("\(name(n))/log.txt") }
        try f.link(name(1), to: outside.deletingLastPathComponent())
        try FileManager.default.createSymbolicLink(at: f.runs.appendingPathComponent("\(name(2))/inside"), withDestinationURL: outside.deletingLastPathComponent())
        f.folders.prune()
        #expect(!f.names.contains(name(2)), "the oldest real one goes")
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func aRunsFolderThatIsALinkIsLeftAlone() throws {
        let f = try Fixture()
        for n in 1...21 { try f.put("\(name(n))/log.txt") }
        let link = f.base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.runs)
        RunFolders(root: link).prune()
        #expect(f.names.count == 21)
    }

    @Test func aSavedVersionsAppLeavesItsRunFolderAndTheRestStays() throws {
        let f = try Fixture()
        try f.put("\(name(1))/Calculator.app/Calc")
        try f.put("\(name(1))/log.txt")
        try f.put("\(name(2))/Calculator.app/Calc")
        f.folders.dropApp(in: f.runs.appendingPathComponent(name(1)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.runs.appendingPathComponent(name(1)).path) == ["log.txt"])
        #expect(FileManager.default.fileExists(atPath: f.runs.appendingPathComponent("\(name(2))/Calculator.app/Calc").path))
    }

    @Test func anAppOutsideTheRunFoldersIsNeverDropped() throws {
        let f = try Fixture()
        let saved = try f.put("versions/\(name(1))/Calculator.app/Calc", in: f.base)
        let gate = try f.put("ouroboros-gate/Calculator.app/Calc")
        f.folders.dropApp(in: saved.deletingLastPathComponent().deletingLastPathComponent())
        f.folders.dropApp(in: f.runs.appendingPathComponent("ouroboros-gate"))
        try f.link(name(3), to: saved.deletingLastPathComponent().deletingLastPathComponent())
        f.folders.dropApp(in: f.runs.appendingPathComponent(name(3)))
        try FileManager.default.createDirectory(at: f.runs.appendingPathComponent(name(4)), withIntermediateDirectories: true)
        try f.link("\(name(4))/Calculator.app", to: saved.deletingLastPathComponent())
        f.folders.dropApp(in: f.runs.appendingPathComponent(name(4)))
        #expect(FileManager.default.fileExists(atPath: saved.path) && FileManager.default.fileExists(atPath: gate.path))
    }
}
