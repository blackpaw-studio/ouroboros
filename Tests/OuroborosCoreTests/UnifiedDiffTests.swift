// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

struct UnifiedDiffTests {
    private func lines(_ range: ClosedRange<Int>, _ change: [Int: String] = [:]) -> String {
        range.map { change[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
    }

    @Test func aModifiedFileGivesOneHunkWithContext() {
        let old = [SourceFile(name: "A.swift", contents: lines(1...10))]
        let new = [SourceFile(name: "A.swift", contents: lines(1...10, [5: "changed 5"]))]

        #expect(UnifiedDiff.make(from: old, to: new) == """
            diff --git a/A.swift b/A.swift
            --- a/A.swift
            +++ b/A.swift
            @@ -2,7 +2,7 @@
             line 2
             line 3
             line 4
            -line 5
            +changed 5
             line 6
             line 7
             line 8

            """)
    }

    @Test func changesFarApartGetTheirOwnHunks() {
        let old = [SourceFile(name: "A.swift", contents: lines(1...20))]
        let new = [SourceFile(name: "A.swift", contents: lines(1...20, [2: "two", 18: "eighteen"]))]

        let headers = UnifiedDiff.make(from: old, to: new).split(separator: "\n").filter { $0.hasPrefix("@@") }

        #expect(headers == ["@@ -1,5 +1,5 @@", "@@ -15,6 +15,6 @@"])
    }

    @Test func anAddedFileComesFromDevNull() {
        let new = [SourceFile(name: "New.swift", contents: "a\nb\n")]

        #expect(UnifiedDiff.make(from: [], to: new) == """
            diff --git a/New.swift b/New.swift
            new file mode 100644
            --- /dev/null
            +++ b/New.swift
            @@ -0,0 +1,2 @@
            +a
            +b

            """)
    }

    @Test func aDeletedFileGoesToDevNull() {
        let old = [SourceFile(name: "Old.swift", contents: "a\n")]

        #expect(UnifiedDiff.make(from: old, to: []) == """
            diff --git a/Old.swift b/Old.swift
            deleted file mode 100644
            --- a/Old.swift
            +++ /dev/null
            @@ -1 +0,0 @@
            -a

            """)
    }

    @Test func aMissingFinalNewlineIsMarked() {
        let old = [SourceFile(name: "A.swift", contents: "a\nb")]
        let new = [SourceFile(name: "A.swift", contents: "a\nc")]

        #expect(UnifiedDiff.make(from: old, to: new) == """
            diff --git a/A.swift b/A.swift
            --- a/A.swift
            +++ b/A.swift
            @@ -1,2 +1,2 @@
             a
            -b
            \\ No newline at end of file
            +c
            \\ No newline at end of file

            """)
    }

    @Test func nothingChangedGivesAnEmptyDiff() {
        let files = [SourceFile(name: "A.swift", contents: lines(1...3)), SourceFile(name: "B.swift", contents: "")]

        #expect(UnifiedDiff.make(from: files, to: files) == "")
    }

    @Test func theShareableDiffRunsFromTheBundledSourcesToTheLastGood() throws {
        let temp = try TempDirectory()
        let history = EditHistory(root: temp.url)
        let bundled = [SourceFile(name: "A.swift", contents: "a\n")]
        let edited = [SourceFile(name: "A.swift", contents: "b\n")]
        #expect(try history.shareableDiff() == "")

        try history.baseline.save(EditBaseline(files: bundled, manifest: nil))
        try history.lastGood.record(LastGood(number: 1, sourceDigest: SourceDigest.of(edited), files: edited,
                                             libraryName: "Edit1.dylib"))

        #expect(try history.shareableDiff() == UnifiedDiff.make(from: bundled, to: edited))
    }

    @Test func aPathMapperNamesEachFileByItsRepoPath() {
        let old = [SourceFile(name: "A.swift", contents: "a\n"), SourceFile(name: "Gone.swift", contents: "x\n")]
        let new = [SourceFile(name: "A.swift", contents: "b\n"), SourceFile(name: "New.swift", contents: "n\n")]
        let repoPaths = ["A.swift": "App/List/A.swift", "Gone.swift": "App/Gone.swift", "New.swift": "App/New.swift"]

        #expect(UnifiedDiff.make(from: old, to: new, path: { repoPaths[$0]! }) == """
            diff --git a/App/Gone.swift b/App/Gone.swift
            deleted file mode 100644
            --- a/App/Gone.swift
            +++ /dev/null
            @@ -1 +0,0 @@
            -x
            diff --git a/App/List/A.swift b/App/List/A.swift
            --- a/App/List/A.swift
            +++ b/App/List/A.swift
            @@ -1 +1 @@
            -a
            +b
            diff --git a/App/New.swift b/App/New.swift
            new file mode 100644
            --- /dev/null
            +++ b/App/New.swift
            @@ -0,0 +1 @@
            +n

            """)
    }

    @Test func theShareableDiffUsesTheManifestsRepoPaths() throws {
        let temp = try TempDirectory()
        let history = EditHistory(root: temp.url)
        let bundled = [SourceFile(name: "A.swift", contents: "a\n")]
        let edited = [SourceFile(name: "A.swift", contents: "b\n"), SourceFile(name: "Added.swift", contents: "c\n")]
        let manifest = OuroborosManifest(repo: "o/r", baseBranch: "main", baseCommit: String(repeating: "0", count: 40),
                                         sourcesRoot: "App", paths: ["A.swift": "App/Sub/A.swift"])
        try history.baseline.save(EditBaseline(files: bundled, manifest: manifest))
        try history.lastGood.record(LastGood(number: 1, sourceDigest: SourceDigest.of(edited), files: edited,
                                             libraryName: "Edit1.dylib"))

        let diff = try history.shareableDiff()

        #expect(diff == UnifiedDiff.make(from: bundled, to: edited, path: manifest.repoPath(for:)))
        #expect(diff.contains("+++ b/App/Sub/A.swift") && diff.contains("+++ b/App/Added.swift"))
    }

    @Test func gitAppliesARepoPathDiffAtTheRepoRoot() throws {
        let temp = try TempDirectory()
        let old = [SourceFile(name: "A.swift", contents: lines(1...12))]
        let new = [SourceFile(name: "A.swift", contents: lines(1...12, [6: "six"])), SourceFile(name: "B.swift", contents: "b\n")]
        let repoPaths = ["A.swift": "App/List/A.swift", "B.swift": "App/B.swift"]
        let folder = temp.url.appendingPathComponent("App/List", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(old[0].contents.utf8).write(to: folder.appendingPathComponent("A.swift"))
        let patch = temp.url.appendingPathComponent("edits.diff")
        try Data(UnifiedDiff.make(from: old, to: new, path: { repoPaths[$0]! }).utf8).write(to: patch)

        let (status, message) = try gitApplyCheck(patch, in: temp.url)

        #expect(status == 0, "\(message)")
    }

    private func gitApplyCheck(_ patch: URL, in folder: URL) throws -> (Int32, String) {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["apply", "--check", patch.path]
        git.currentDirectoryURL = folder
        let errors = Pipe()
        git.standardError = errors
        try git.run()
        git.waitUntilExit()
        return (git.terminationStatus, String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    @Test func gitAppliesTheDiff() throws {
        let temp = try TempDirectory()
        let old = [SourceFile(name: "A.swift", contents: lines(1...30)),
                   SourceFile(name: "Gone.swift", contents: "bye\n"),
                   SourceFile(name: "Tail.swift", contents: "x\ny")]
        let new = [SourceFile(name: "A.swift", contents: lines(1...30, [1: "first", 15: "middle", 30: "last"])
                       .replacingOccurrences(of: "line 22\n", with: "")),
                   SourceFile(name: "Added.swift", contents: "hello\n"),
                   SourceFile(name: "Tail.swift", contents: "x\ny\n")]
        for file in old { try Data(file.contents.utf8).write(to: temp.url.appendingPathComponent(file.name)) }
        let patch = temp.url.appendingPathComponent("edits.diff")
        try Data(UnifiedDiff.make(from: old, to: new).utf8).write(to: patch)

        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["apply", "--check", patch.path]
        git.currentDirectoryURL = temp.url
        let errors = Pipe()
        git.standardError = errors
        try git.run()
        git.waitUntilExit()

        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(git.terminationStatus == 0, "\(message)")
    }
}
