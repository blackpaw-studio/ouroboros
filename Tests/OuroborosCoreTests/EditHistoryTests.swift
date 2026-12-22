// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

struct EditHistoryTests {
    let temp: TempDirectory
    let history: EditHistory
    let bundled = [SourceFile(name: "ContentView.swift", contents: "struct ContentView {}\n"),
                   SourceFile(name: "Theme.swift", contents: "enum Theme {}\n")]
    let edited = [SourceFile(name: "ContentView.swift", contents: "struct ContentView { let red = true }\n"),
                  SourceFile(name: "Theme.swift", contents: "enum Theme {}\n")]

    init() throws {
        temp = try TempDirectory()
        history = EditHistory(root: temp.url)
    }

    /// Records `files` as the last good edit, with a library file in the store's folder.
    private func recordGood(_ files: [SourceFile], number: Int) throws -> LastGood {
        let name = "Edit\(number).dylib"
        try FileManager.default.createDirectory(at: history.lastGood.librariesFolder, withIntermediateDirectories: true)
        try Data("lib".utf8).write(to: history.lastGood.librariesFolder.appendingPathComponent(name))
        let good = LastGood(number: number, sourceDigest: SourceDigest.of(files), files: files, libraryName: name)
        try history.lastGood.record(good)
        return good
    }

    @Test func theCounterNeverRepeatsAcrossStoreInstances() throws {
        let file = temp.url.appendingPathComponent("edit-counter.json")
        let first = try EditCounter(file: file).next()
        let second = try EditCounter(file: file).next()
        let third = try EditCounter(file: file).next()

        #expect([first.number, second.number, third.number] == [Int]([1, 2, 3]))
    }

    @Test func aDeletedCounterNeverReusesTheLastGoodNumber() throws {
        _ = try recordGood(edited, number: 5)
        try? FileManager.default.removeItem(at: history.counter.file)

        #expect(try history.nextEdit().number == 6)
    }

    @Test func aCorruptCounterDoesntBlockTheNextEdit() throws {
        _ = try recordGood(edited, number: 5)
        try Data("not a number".utf8).write(to: history.counter.file)

        #expect(try history.nextEdit().number == 6)
        #expect(try history.nextEdit().number == 7)
    }

    @Test func aCounterAheadOfTheLastGoodKeepsCounting() throws {
        _ = try recordGood(edited, number: 2)
        for _ in 1...9 { _ = try history.counter.next() }

        #expect(try history.nextEdit().number == 10)
    }

    @Test func revertRestoresTheBundledFilesAndClearsTheLastGood() throws {
        _ = try history.launch(bundled: bundled)
        try history.workingCopy.replace(with: edited)
        let good = try recordGood(edited, number: 1)

        try history.revert(bundled: bundled, lock: InProcessBuildLock())

        #expect(try history.workingCopy.files() == bundled)
        #expect(try history.lastGood.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: history.lastGood.libraryURL(for: good).path))
    }

    @Test func aMissingLibraryMeansRebuild() throws {
        let good = LastGood(number: 4, sourceDigest: SourceDigest.of(edited), files: edited, libraryName: "Edit4.dylib")

        #expect(StartupPlan.decide(lastGood: good, libraryExists: false) == .rebuild(good))
        #expect(StartupPlan.decide(lastGood: good, libraryExists: true) == .loadLibrary(good))
        #expect(StartupPlan.decide(lastGood: nil, libraryExists: false) == .bundled)
    }

    @Test func launchResetsTheWorkingCopyToTheLastGood() throws {
        _ = try history.launch(bundled: bundled)
        let good = try recordGood(edited, number: 1)
        // An edit after the last good one that never built.
        try history.workingCopy.replace(with: [SourceFile(name: "ContentView.swift", contents: "struct ContentView {\n")])

        let plan = try EditHistory(root: temp.url).launch(bundled: bundled)

        #expect(plan == .loadLibrary(good))
        #expect(try history.workingCopy.files() == edited)
    }

    @Test func launchWithNoLastGoodResetsTheWorkingCopyToTheBundledFiles() throws {
        _ = try history.launch(bundled: bundled)
        try history.workingCopy.replace(with: [SourceFile(name: "ContentView.swift", contents: "struct ContentView {\n")])

        let plan = try history.launch(bundled: bundled)

        #expect(plan == .bundled)
        #expect(try history.workingCopy.files() == bundled)
    }

    @Test func aCandidateConfirmedJustBeforeACrashIsPromotedAtLaunch() throws {
        _ = try history.launch(bundled: bundled)
        let name = "Edit1.dylib"
        try FileManager.default.createDirectory(at: history.lastGood.librariesFolder, withIntermediateDirectories: true)
        try Data("lib".utf8).write(to: history.lastGood.librariesFolder.appendingPathComponent(name))
        let staged = LastGood(number: 1, sourceDigest: SourceDigest.of(edited), files: edited, libraryName: name)
        try history.lastGood.stage(staged)   // the marker was already cleared by the confirm

        #expect(try EditHistory(root: temp.url).launch(bundled: bundled) == .loadLibrary(staged))
        #expect(try history.lastGood.candidate() == nil)
        #expect(try history.workingCopy.files() == edited)
    }

    @Test func recordingANewLastGoodRemovesTheOldLibrary() throws {
        let old = try recordGood(bundled, number: 1)
        let new = try recordGood(edited, number: 2)

        #expect(try history.lastGood.load() == new)
        #expect(!FileManager.default.fileExists(atPath: history.lastGood.libraryURL(for: old).path))
        #expect(FileManager.default.fileExists(atPath: history.lastGood.libraryURL(for: new).path))
    }

    // MARK: App updates (the working copy outlives the build that seeded it)

    /// Build A, then an update that changes `Main` upstream and renames the wiring file.
    private let buildA = [SourceFile(name: "Main.swift", contents: "let title = 1\n\n\n\n\n\n\n\nlet footer = 1\n"),
                          SourceFile(name: "OldWiring.swift", contents: "enum Wiring {}\n")]
    private let buildB = [SourceFile(name: "Main.swift", contents: "let title = 1\n\n\n\n\n\n\n\nlet footer = 2\n"),
                          SourceFile(name: "NewWiring.swift", contents: "enum Wiring {}\n")]
    private var editOfA: [SourceFile] {
        [SourceFile(name: "Main.swift", contents: "let title = 9\n\n\n\n\n\n\n\nlet footer = 1\n"), buildA[1]]
    }

    private func manifest(_ files: [SourceFile], commit: String) -> OuroborosManifest {
        OuroborosManifest(repo: "o/r", baseBranch: "develop", baseCommit: String(repeating: commit, count: 40),
                          sourcesRoot: "App",
                          paths: Dictionary(uniqueKeysWithValues: files.map { ($0.name, "App/\($0.name)") }))
    }

    /// Stages `files` as edit `number` and confirms it, as a build then the UI do.
    private func makeEdit(_ files: [SourceFile], number: Int = 1) throws {
        try history.workingCopy.replace(with: files)
        try history.lastGood.stage(LastGood(number: number, sourceDigest: SourceDigest.of(files), files: files,
                                            libraryName: "Edit\(number).dylib"))
        try history.lastGood.promote(number)
    }

    private func offeredPaths() throws -> [String]? {
        PullRequestOffer.make(manifest: manifest(buildB, commit: "b"), edits: try history.edits(), prompts: [])?
            .changes.map { "\($0.kind) \($0.path)" }
    }

    @Test func anAppUpdateDoesntTurnIntoEdits() throws {
        _ = try history.launch(bundled: buildA, manifest: manifest(buildA, commit: "a"))
        try makeEdit(editOfA)

        _ = try history.launch(bundled: buildB, manifest: manifest(buildB, commit: "b"))

        #expect(try history.shareableDiff()
                == UnifiedDiff.make(from: buildA, to: editOfA, path: { "App/\($0)" }))
        #expect(try offeredPaths() == ["modified App/Main.swift"])
        // A second launch of the update keeps the same baseline.
        _ = try history.launch(bundled: buildB, manifest: manifest(buildB, commit: "b"))
        #expect(try offeredPaths() == ["modified App/Main.swift"])
    }

    @Test func editsFromAnEarlierVersionWithoutABaselineAreNeitherSharedNorOffered() throws {
        _ = try history.launch(bundled: buildA, manifest: manifest(buildA, commit: "a"))
        try makeEdit(editOfA)
        try history.baseline.remove()   // as an install from before baselines has it

        _ = try history.launch(bundled: buildB, manifest: manifest(buildB, commit: "b"))

        #expect(try history.edits() == .outdated)
        #expect(try history.shareableDiff() == "")
        #expect(try offeredPaths() == nil)
    }

    @Test func revertClearsTheOutdatedStateAndResetsTheBaseline() throws {
        _ = try history.launch(bundled: buildA, manifest: manifest(buildA, commit: "a"))
        try makeEdit(editOfA)
        try history.baseline.remove()
        _ = try history.launch(bundled: buildB, manifest: manifest(buildB, commit: "b"))

        try history.revert(bundled: buildB, manifest: manifest(buildB, commit: "b"), lock: InProcessBuildLock())

        #expect(try history.edits() == .none)
        #expect(try history.baseline.load() == EditBaseline(files: buildB, manifest: manifest(buildB, commit: "b")))
        try makeEdit([SourceFile(name: "Main.swift", contents: "let title = 3\n"), buildB[1]], number: 2)
        #expect(try offeredPaths() == ["modified App/Main.swift"])
    }

    @Test func editsWithoutABaselineFromThisSameBuildStillCount() throws {
        _ = try history.launch(bundled: buildA, manifest: manifest(buildA, commit: "a"))
        try makeEdit(editOfA)
        try history.baseline.remove()

        _ = try history.launch(bundled: buildA, manifest: manifest(buildA, commit: "a"))

        #expect(try history.edits()
                == .since(EditBaseline(files: buildA, manifest: manifest(buildA, commit: "a")), edited: editOfA))
    }

    @Test func anUpdateWithNoLastGoodEditStartsFromTheNewBuild() throws {
        _ = try history.launch(bundled: buildA, manifest: manifest(buildA, commit: "a"))

        _ = try history.launch(bundled: buildB, manifest: manifest(buildB, commit: "b"))

        #expect(try history.baseline.load() == EditBaseline(files: buildB, manifest: manifest(buildB, commit: "b")))
    }

    @Test func aBaselineWithoutPathsGetsThemWhenTheSameFilesShipWithAManifest() throws {
        _ = try history.launch(bundled: buildA)
        try makeEdit(editOfA)

        _ = try history.launch(bundled: buildA, manifest: manifest(buildA, commit: "a"))

        #expect(try history.baseline.load() == EditBaseline(files: buildA, manifest: manifest(buildA, commit: "a")))
    }

    @Test func anUnreadableBaselineFailsClosed() throws {
        _ = try history.launch(bundled: buildA, manifest: manifest(buildA, commit: "a"))
        try makeEdit(editOfA)
        try Data("not json".utf8).write(to: history.baseline.file)

        _ = try history.launch(bundled: buildA, manifest: manifest(buildA, commit: "a"))

        #expect(try history.edits() == .outdated)
    }
}
