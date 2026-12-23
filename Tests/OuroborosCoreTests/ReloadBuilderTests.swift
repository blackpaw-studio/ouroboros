// SPDX-License-Identifier: Apache-2.0
import AgentKit
import EditRunKit
import Foundation
import Testing
@testable import OuroborosCore

/// A value shared with `@Sendable` fakes.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func update(_ change: (inout Value) -> Void) { lock.withLock { change(&value) } }
}

struct ReloadBuilderTests {
    let temp: TempDirectory
    let history: EditHistory
    let lock = InProcessBuildLock()
    let clock = Locked(0.0)
    let swaps = Locked<[String]>([])
    let compiles = Locked(0)
    let bundled = [SourceFile(name: "ContentView.swift", contents: "struct ContentView {}\n"),
                   SourceFile(name: "Theme.swift", contents: "enum Theme {}\n")]

    init() throws {
        temp = try TempDirectory()
        history = EditHistory(root: temp.url.appendingPathComponent("Support"))
        _ = try history.launch(bundled: bundled)
    }

    private func advance(_ ms: Double) { clock.update { $0 += ms } }

    /// Each step moves the fake clock on by its own amount: compile 100, sign 20, load 5, swap 1.
    private func builder(compile: CompileOutcome? = nil,
                         sign: Result<Void, ReloadMessage> = .success(()),
                         load: Result<String, ReloadMessage>? = nil,
                         entrySource: String = EntrySource.make(rootName: "ContentView"),
                         compileOptions: BuildOptions = .none,
                         planned: Locked<EditCompilePlan?> = Locked(nil)) -> ReloadBuilder<String> {
        let steps = ReloadSteps<String>(
            compile: { [clock, compiles] plan, _ in
                clock.update { $0 += 100 }; compiles.update { $0 += 1 }; planned.update { $0 = plan }
                if let compile { return compile }
                try? Data("dylib \(plan.edit.number)".utf8).write(to: plan.libraryURL)
                return .library(plan.libraryURL)
            },
            sign: { [clock] _ in clock.update { $0 += 20 }; return sign },
            load: { [clock] url in clock.update { $0 += 5 }; return load ?? .success(url.lastPathComponent) },
            swap: { [clock, swaps] _, entry in clock.update { $0 += 1 }; swaps.update { $0.append(entry) } },
            nowMs: { [clock] in clock.get() },
            now: { Date(timeIntervalSince1970: 1_000) })
        return ReloadBuilder(history: history, entrySource: entrySource, compileOptions: compileOptions,
                             buildRoot: temp.url.appendingPathComponent("Build"), lock: lock, steps: steps)
    }

    private func recordedGood() throws -> LastGood? { try history.lastGood.load() }
    private func candidate() throws -> LastGood? { try history.lastGood.candidate() }

    /// A real app's edit compiles against its frameworks' interfaces and links the app's copies, through the app's
    /// own entry function: both reach the compile step.
    @Test func theCompileStepGetsTheAppsEntryAndCompileOptions() async throws {
        let options = BuildOptions(frameworkSearchPaths: ["/App.app/OuroborosInterfaces"],
                                   linkFrameworkSearchPaths: ["/App.app/Frameworks"], frameworks: ["API"])
        let entry = try EntrySource.make(.factory("selfEditingRoot"))
        let planned = Locked<EditCompilePlan?>(nil)

        let result = await builder(entrySource: entry, compileOptions: options, planned: planned)
            .build(projectID: try history.workingCopy.projectID())

        #expect(result == .succeeded)
        let plan = try #require(planned.get())
        #expect(plan.options == options)
        #expect(try String(contentsOf: try #require(plan.sources.last), encoding: .utf8) == entry)
    }

    @Test func aCompileErrorReturnsItsDiagnosticsByWorkingCopyNameAndSwapsNothing() async throws {
        let before = try recordedGood()
        let src = temp.url.appendingPathComponent("Build/Edit1/src").path
        let log = "\(src)/ContentView.swift:3:5: error: cannot find 'redd' in scope\n"
            + "\(src)/ContentView.swift:3:5: note: did you mean 'red'?\n"

        let result = await builder(compile: .errors(log: log)).build(projectID: try history.workingCopy.projectID())

        #expect(result == .failed([Diagnostic(file: "ContentView.swift", line: 3, column: 5, severity: .error,
                                              message: "cannot find 'redd' in scope", notes: ["did you mean 'red'?"])]))
        #expect(swaps.get().isEmpty)
        #expect(try recordedGood() == before)
    }

    @Test func aFailedBuildWithoutLocatedErrorsStillGivesTheAgentTheLog() async throws {
        let result = await builder(compile: .errors(log: "ld: symbol(s) not found for architecture arm64\n"))
            .build(projectID: try history.workingCopy.projectID())

        guard case .failed(let diagnostics) = result else { Issue.record("expected .failed, got \(result)"); return }
        #expect(diagnostics.map(\.message) == ["ld: symbol(s) not found for architecture arm64"])
    }

    @Test func aFailedBuildWithOnlyWarningsLocatedStillGivesTheAgentAnError() async throws {
        let src = temp.url.appendingPathComponent("Build/Edit1/src").path
        let log = "\(src)/Theme.swift:2:9: warning: initialization of 'x' was never used\n"
            + "ld: Undefined symbols for architecture arm64:\n  \"_missing\", referenced from: Edit1.o\n"

        let result = await builder(compile: .errors(log: log)).build(projectID: try history.workingCopy.projectID())

        guard case .failed(let diagnostics) = result else { Issue.record("expected .failed, got \(result)"); return }
        #expect(diagnostics.contains { $0.severity == .warning && $0.file == "Theme.swift" })
        #expect(diagnostics.contains { $0.severity == .error && $0.message.contains("Undefined symbols") })
    }

    @Test func anotherBuildHoldingTheLockMakesTheBuildUnavailable() async throws {
        #expect(lock.tryAcquire())

        let result = await builder().build(projectID: try history.workingCopy.projectID())

        #expect(result == .unavailable("A build is already running"))
        #expect(compiles.get() == 0)
    }

    @Test func aSignFailureLeavesTheLastGoodUnchanged() async throws {
        let id = try history.workingCopy.projectID()
        #expect(await builder().build(projectID: id) == .succeeded)
        try history.confirmShown(1)
        let before = try #require(try recordedGood())

        let result = await builder(sign: .failure(ReloadMessage("no certificate"))).build(projectID: id)

        #expect(result == .unavailable(AgentUnrunnableBuild.reason("sign: no certificate")))
        #expect(try recordedGood() == before)
        #expect(swaps.get().count == 1)
    }

    @Test func aLoadFailureLeavesTheLastGoodUnchanged() async throws {
        let result = await builder(load: .failure(ReloadMessage("dlopen: code signature invalid")))
            .build(projectID: try history.workingCopy.projectID())

        #expect(result == .unavailable(AgentUnrunnableBuild.reason("load: dlopen: code signature invalid")))
        #expect(try candidate() == nil)
        #expect(swaps.get().isEmpty)
    }

    @Test func aSuccessfulBuildSwapsOnceStagesACandidateAndRecordsItsTiming() async throws {
        let id = try history.workingCopy.projectID()
        try history.workingCopy.store.write(file: "Theme.swift", contents: "enum Theme { static let red = 1 }\n", in: id)
        let files = try history.workingCopy.files()

        let result = await builder().build(projectID: id)

        #expect(result == .succeeded)
        #expect(swaps.get() == ["Edit1.dylib"])
        #expect(try recordedGood() == nil)
        let good = try #require(try candidate())
        #expect(good == LastGood(number: 1, sourceDigest: SourceDigest.of(files), files: files, libraryName: "Edit1.dylib"))
        #expect(try String(contentsOf: history.lastGood.libraryURL(for: good), encoding: .utf8) == "dylib 1")
        #expect(try EditTimingLog(file: history.timingFile).read()
                    == [EditTiming(at: Date(timeIntervalSince1970: 1_000), edit: 1,
                                   timings: ReloadTimings(compileMs: 100, signMs: 20, loadMs: 5), totalMs: 126)])
    }

    @Test func theCounterMovesOnAndTheLockIsReleasedAfterEachBuild() async throws {
        let id = try history.workingCopy.projectID()

        #expect(await builder(compile: .errors(log: "")).build(projectID: id) != .succeeded)
        #expect(await builder().build(projectID: id) == .succeeded)
        #expect(await builder().build(projectID: id) == .succeeded)

        #expect(swaps.get() == ["Edit2.dylib", "Edit3.dylib"])
        #expect(try candidate()?.number == 3)
        #expect(lock.tryAcquire())
    }

    @Test func aCrashedCandidateFallsBackToThePreviousConfirmedEdit() async throws {
        let id = try history.workingCopy.projectID()
        try history.workingCopy.store.write(file: "Theme.swift", contents: "enum Theme { static let red = 1 }\n", in: id)
        #expect(await builder().build(projectID: id) == .succeeded)
        try history.confirmShown(1)
        let confirmed = try #require(try recordedGood())
        try history.workingCopy.store.write(file: "Theme.swift", contents: "enum Theme { static let red = 2 }\n", in: id)
        #expect(await builder().build(projectID: id) == .succeeded)
        // Edit 2 crashed on render: it was never confirmed.

        let relaunched = EditHistory(root: history.root)
        let plan = try relaunched.launch(bundled: bundled)

        #expect(plan == .loadLibrary(confirmed))
        #expect(try relaunched.workingCopy.files() == confirmed.files)
        #expect(try relaunched.lastGood.candidate() == nil)
        #expect(FileManager.default.fileExists(atPath: relaunched.lastGood.libraryURL(for: confirmed).path))
    }

    @Test func aCrashedFirstEditFallsBackToTheBundledFiles() async throws {
        let id = try history.workingCopy.projectID()
        try history.workingCopy.store.write(file: "Theme.swift", contents: "enum Theme { static let red = 1 }\n", in: id)
        #expect(await builder().build(projectID: id) == .succeeded)

        let relaunched = EditHistory(root: history.root)

        #expect(try relaunched.launch(bundled: bundled) == .bundled)
        #expect(try relaunched.workingCopy.files() == bundled)
    }

    @Test func confirmShownPromotesTheCandidateAndFreesTheOldLibrary() async throws {
        let id = try history.workingCopy.projectID()
        #expect(await builder().build(projectID: id) == .succeeded)
        try history.confirmShown(1)
        let first = try #require(try recordedGood())
        #expect(await builder().build(projectID: id) == .succeeded)
        let second = try #require(try candidate())
        #expect(try recordedGood() == first)
        #expect(FileManager.default.fileExists(atPath: history.lastGood.libraryURL(for: first).path))

        try history.confirmShown(2)

        #expect(try recordedGood() == second)
        #expect(try candidate() == nil)
        #expect(!FileManager.default.fileExists(atPath: history.lastGood.libraryURL(for: first).path))
        #expect(FileManager.default.fileExists(atPath: history.lastGood.libraryURL(for: second).path))
    }

    @Test func aConfirmedEditLoadsNextLaunch() async throws {
        let id = try history.workingCopy.projectID()
        #expect(await builder().build(projectID: id) == .succeeded)
        try history.confirmShown(1)
        let good = try #require(try recordedGood())

        #expect(try EditHistory(root: history.root).launch(bundled: bundled) == .loadLibrary(good))
        // Loaded at launch but never confirmed: that launch crashed too.
        #expect(try EditHistory(root: history.root).launch(bundled: bundled) == .bundled)
    }

    @Test func confirmingAnOlderEditLeavesTheNewerOnePending() async throws {
        let id = try history.workingCopy.projectID()
        #expect(await builder().build(projectID: id) == .succeeded)
        #expect(await builder().build(projectID: id) == .succeeded)

        try history.confirmShown(1)

        #expect(try EditHistory(root: history.root).launch(bundled: bundled) == .bundled)
    }

    @Test func aLoadFailureLeavesNoMarkerBehind() async throws {
        let id = try history.workingCopy.projectID()
        #expect(await builder().build(projectID: id) == .succeeded)
        try history.confirmShown(1)
        let good = try #require(try recordedGood())

        _ = await builder(load: .failure(ReloadMessage("dlopen failed"))).build(projectID: id)

        #expect(try EditHistory(root: history.root).launch(bundled: bundled) == .loadLibrary(good))
    }

    @Test func revertDuringABuildIsRefusedNotSilentlyUndone() async throws {
        let id = try history.workingCopy.projectID()
        try history.workingCopy.store.write(file: "Theme.swift", contents: "enum Theme { static let red = 1 }\n", in: id)
        let edited = try history.workingCopy.files()
        let revertError = Locked<(any Error)?>(nil)
        let steps = ReloadSteps<String>(
            compile: { [history, bundled, lock] plan, _ in
                do { try history.revert(bundled: bundled, lock: lock) } catch { revertError.update { $0 = error } }
                try? Data("dylib".utf8).write(to: plan.libraryURL)
                return .library(plan.libraryURL)
            },
            sign: { _ in .success(()) }, load: { .success($0.lastPathComponent) }, swap: { _, _ in }, nowMs: { 0 })
        let building = ReloadBuilder(history: history, entrySource: EntrySource.make(rootName: "ContentView"),
                                     buildRoot: temp.url.appendingPathComponent("Build"), lock: lock, steps: steps)

        #expect(await building.build(projectID: id) == .succeeded)

        #expect(revertError.get() as? EditHistory.RevertError == .buildRunning)
        #expect(try history.workingCopy.files() == edited)
        #expect(try candidate()?.files == edited)
    }

    @Test func aBuildOfAnotherProjectIsUnavailable() async throws {
        let result = await builder().build(projectID: UUID())

        guard case .unavailable = result else { Issue.record("expected .unavailable, got \(result)"); return }
        #expect(compiles.get() == 0)
    }
}
