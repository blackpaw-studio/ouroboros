// SPDX-License-Identifier: Apache-2.0
import AgentKit
import EditRunKit
import Foundation
import Testing
@testable import OuroborosCore

struct RootView {}
struct GenericRoot<Value> {}
enum Screens { struct Nested {} }

struct EditCompilePlanTests {
    let temp: TempDirectory
    let copy: WorkingCopy
    let env = BuildEnvironment(triple: "arm64-apple-ios17.0", sdk: "/sdk", resourceDir: "/res", moduleCachePath: "/cache",
                               pluginServerPath: "/plugin-server", pluginPath: "/plugins", linkPlatform: "ios",
                               minOS: "17.0", sdkVersion: "18.0", clangRuntime: "/clang_rt.ios.a")

    init() throws {
        temp = try TempDirectory()
        copy = WorkingCopy(root: temp.url.appendingPathComponent("Support"))
        try copy.seed(from: [SourceFile(name: "Theme.swift", contents: "enum Theme {}\n"),
                             SourceFile(name: "ContentView.swift", contents: "struct ContentView {}\n")])
    }

    @Test func frontendArgsIncludeEveryWorkingCopyFileAndTheEntry() throws {
        let plan = try EditCompilePlan.prepare(edit: ReloadEdit(number: 3), workingCopy: copy,
                                               entrySource: EntrySource.make(rootName: "ContentView"),
                                               buildRoot: temp.url.appendingPathComponent("Build"))

        let args = try plan.frontendArgs(env: env, settings: .default)

        let inputs = args.filter { $0.hasSuffix(".swift") }
        #expect(inputs.map { URL(fileURLWithPath: $0).lastPathComponent }
                    == ["Theme.swift", "ContentView.swift", WorkingCopy.entryFileName])
        #expect(inputs.allSatisfy { FileManager.default.fileExists(atPath: $0) })
        #expect(args.contains(sequence: ["-module-name", "Edit3"]))
        #expect(args.contains(sequence: ["-o", try #require(plan.objectURLs.first).path]))
        #expect(args.contains("-parse-as-library"))
    }

    @Test func linkArgsMakeALibraryNamedForTheEdit() throws {
        let plan = try EditCompilePlan.prepare(edit: ReloadEdit(number: 3), workingCopy: copy,
                                               entrySource: EntrySource.make(rootName: "ContentView"),
                                               buildRoot: temp.url.appendingPathComponent("Build"))

        let args = plan.linkArgs(env: env)

        #expect(args.contains(sequence: ["-dylib", "-install_name", "@rpath/Edit3.dylib"]))
        #expect(args.contains(sequence: ["-o", plan.libraryURL.path]))
        #expect(plan.libraryURL.lastPathComponent == "Edit3.dylib")
        #expect(plan.objectURLs.allSatisfy { args.contains($0.path) })
    }

    /// The options reach both calls: the interfaces for the compile, the app's frameworks for the link.
    @Test func theOptionsReachTheCompileAndTheLink() throws {
        let options = BuildOptions(frameworkSearchPaths: ["/ifaces"], linkFrameworkSearchPaths: ["/fw"], frameworks: ["API"])
        let plan = try EditCompilePlan.prepare(edit: ReloadEdit(number: 1), workingCopy: copy,
                                               entrySource: EntrySource.make(rootName: "ContentView"),
                                               buildRoot: temp.url.appendingPathComponent("Build"), options: options)

        #expect(try plan.frontendArgs(env: env, settings: .default).contains(sequence: ["-F", "/ifaces"]))
        #expect(plan.linkArgs(env: env).contains(sequence: ["-framework", "API"]))
    }

    /// Multi-threaded code generation writes an object per source; the link takes every one of them.
    @Test func threadsPlanAnObjectPerSourceAndLinkThemAll() throws {
        let plan = try EditCompilePlan.prepare(edit: ReloadEdit(number: 2), workingCopy: copy,
                                               entrySource: EntrySource.make(rootName: "ContentView"),
                                               buildRoot: temp.url.appendingPathComponent("Build"),
                                               options: BuildOptions(threads: 4))

        #expect(plan.objectURLs.count == plan.sources.count)
        #expect(Set(plan.objectURLs).count == plan.objectURLs.count)
        let args = try plan.frontendArgs(env: env, settings: .default)
        let link = plan.linkArgs(env: env)
        #expect(plan.objectURLs.allSatisfy { args.contains($0.path) && link.contains($0.path) })
    }

    @Test func theEntryMakesTheNamedRoot() throws {
        let source = EntrySource.make(rootName: "ContentView")

        #expect(source.contains("@_cdecl(\"\(EntrySource.symbol)\")"))
        #expect(source.contains("AnyView(ContentView())"))
    }

    @Test func aPlainTopLevelRootTypeGivesItsName() throws {
        #expect(try EntrySource.rootName(of: RootView.self) == "RootView")
    }

    @Test func anUnnamedRootTypeIsRefused() throws {
        for type in [GenericRoot<Int>.self, Screens.Nested.self] as [Any.Type] {
            #expect(throws: EntrySource.Failure.self) { try EntrySource.rootName(of: type) }
        }
        let error = try? #require(throws: EntrySource.Failure.self) { try EntrySource.rootName(of: Screens.Nested.self) }
        #expect(error?.errorDescription?.contains("top-level") == true)
    }
}

extension Array where Element: Equatable {
    func contains(sequence: [Element]) -> Bool {
        guard sequence.count <= count else { return false }
        return (0...(count - sequence.count)).contains { Array(self[$0..<($0 + sequence.count)]) == sequence }
    }
}
