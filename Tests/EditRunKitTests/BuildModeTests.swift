// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

/// Guest tests (experimental): a tests build compiles `Tests/` into the app module and links Swift Testing; an app build never does.
@Suite struct BuildModeTests {
    let env = BuildEnvironment(
        triple: "arm64-apple-ios\(testMinOS)", sdk: "/sdk", resourceDir: "/res", moduleCachePath: "/cache",
        pluginServerPath: "/fw/libSwiftInProcPluginServer.dylib", pluginPath: "/fw",
        linkPlatform: "2", minOS: testMinOS, sdkVersion: "18.0", clangRuntime: "/res/clang_rt.a",
        testingFrameworksPath: "/testing")
    let sources = ["App.swift", "Model.swift", "Tests/TipTests.swift", BuildMode.testMainFileName]
        .map { URL(fileURLWithPath: "/src/\($0)") }

    func frontend(_ mode: BuildMode, env: BuildEnvironment? = nil) throws -> [String] {
        try BuildArgs.frontend(sources: sources, moduleName: "Demo", env: env ?? self.env, output: "/o/out.o", mode: mode)
    }

    @Test func appModeNeverCompilesOrLinksTests() throws {
        let args = try frontend(.app) + BuildArgs.link(objects: ["/o/out.o"], output: "/o/out", env: env, mode: .app)
        #expect(!args.contains { $0.contains("/Tests/") || $0.hasSuffix(BuildMode.testMainFileName) })
        #expect(!args.contains("Testing"))
        #expect(!args.contains("-entry-point-function-name"))
        #expect(!args.contains("/testing"))
        #expect(args.contains("/src/App.swift") && args.contains("/src/Model.swift"))
    }

    @Test func testsModeCompilesTestsAndLinksTesting() throws {
        let fe = try frontend(.tests)
        #expect(fe.contains("/src/Tests/TipTests.swift"))
        #expect(fe.contains("/src/\(BuildMode.testMainFileName)"))
        #expect(fe.containsPair("-F", "/testing"))
        #expect(fe.containsPair("-entry-point-function-name", BuildMode.appEntryPoint))
        let link = BuildArgs.link(objects: ["/o/out.o"], output: "/o/out", env: env, mode: .tests)
        #expect(link.containsPair("-F", "/testing"))
        #expect(link.containsPair("-framework", "Testing"))
        #expect(link.containsPair("-rpath", "@executable_path/Frameworks"))
        #expect(link.suffix(2) == ["-o", "/o/out"])
    }

    @Test func testsModeWithoutTestingFrameworksFailsClosed() throws {
        let bare = BuildEnvironment(triple: env.triple, sdk: env.sdk, resourceDir: env.resourceDir, moduleCachePath: env.moduleCachePath,
                                    pluginServerPath: env.pluginServerPath, pluginPath: env.pluginPath, linkPlatform: env.linkPlatform,
                                    minOS: env.minOS, sdkVersion: env.sdkVersion, clangRuntime: env.clangRuntime)
        #expect(throws: BuildArgsError.testingUnavailable) { try frontend(.tests, env: bare) }
    }

    @Test func theTwoModesHaveDifferentCacheKeys() throws {
        let files = [(name: "App.swift", contents: Data("app".utf8))]
        func key(_ mode: BuildMode) throws -> String {
            let args = try frontend(mode) + BuildArgs.link(objects: ["/o/out.o"], output: "/o/out", env: env, mode: mode)
            return SourceDigest.compute(files: files, salt: args)
        }
        #expect(try key(.app) != key(.tests))
    }

    // MARK: Preview builds

    static let preview = BuildMode.preview(file: "App.swift", index: 1)

    @Test func previewRenamesTheEntryPointAndExcludesTests() throws {
        let sources = self.sources + [URL(fileURLWithPath: "/src/\(BuildMode.previewMainFileName)")]
        let args = try BuildArgs.frontend(sources: sources, moduleName: "Demo", env: env, output: "/o/out.o", mode: Self.preview)
            + BuildArgs.link(objects: ["/o/out.o"], output: "/o/out", env: env, mode: Self.preview)
        #expect(args.containsPair("-entry-point-function-name", BuildMode.appEntryPoint))
        #expect(args.contains("/src/\(BuildMode.previewMainFileName)"))
        #expect(!args.contains { $0.contains("/Tests/") || $0.hasSuffix(BuildMode.testMainFileName) })
        #expect(!args.contains("Testing") && !args.contains("/testing"))
    }

    @Test func previewNeedsNoTestingFrameworks() throws {
        let bare = BuildEnvironment(triple: env.triple, sdk: env.sdk, resourceDir: env.resourceDir, moduleCachePath: env.moduleCachePath,
                                    pluginServerPath: env.pluginServerPath, pluginPath: env.pluginPath, linkPlatform: env.linkPlatform,
                                    minOS: env.minOS, sdkVersion: env.sdkVersion, clangRuntime: env.clangRuntime)
        #expect(throws: Never.self) { try frontend(Self.preview, env: bare) }
    }

    @Test func appAndTestsBuildsNeverCompileThePreviewMain() throws {
        let sources = self.sources + [URL(fileURLWithPath: "/src/\(BuildMode.previewMainFileName)")]
        for mode in [BuildMode.app, .tests] {
            let args = try BuildArgs.frontend(sources: sources, moduleName: "Demo", env: env, output: "/o/out.o", mode: mode)
            #expect(!args.contains { $0.hasSuffix(BuildMode.previewMainFileName) })
        }
    }

    @Test func appTestsAndPreviewHaveDifferentCacheKeys() throws {
        let files = [(name: "App.swift", contents: Data("app".utf8))]
        let keys = try [BuildMode.app, .tests, Self.preview].map { mode in
            SourceDigest.compute(files: files, salt: try frontend(mode) + BuildArgs.link(objects: ["/o/out.o"], output: "/o/out", env: env, mode: mode))
        }
        #expect(Set(keys).count == 3)
    }

    @Test func eachModeInstallsInItsOwnSlot() {
        let slots = [BuildMode.app, .tests, Self.preview].map { $0.bundleID(for: "com.me.app") }
        #expect(slots == ["com.me.app", "com.me.app.appwright-tests", "com.me.app.appwright-preview"])
        #expect(BuildMode.preview(file: "B.swift", index: 4).bundleID(for: "com.me.app") == slots[2])
    }

    @Test func onlyAnAppBuildRecordsLastBuildAndReusesExecutables() {
        #expect([BuildMode.app, .tests, Self.preview].map(\.recordsLastBuild) == [true, false, false])
        #expect([BuildMode.app, .tests, Self.preview].map(\.mayReuseExecutable) == [true, false, false])
    }

    @Test func previewSnapshotRewritesOnlyTheChosenFilesCopy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BuildModeTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let p = try store.create(name: "Tips")
        let text = "import SwiftUI\n#Preview { Text(\"a\") }\n#Preview { Text(\"b\") }\n"
        try store.replaceSources(of: p.id, with: [(name: "App.swift", contents: text), (name: "Other.swift", contents: text)])
        let tests = store.directory(p.id).appendingPathComponent(BuildMode.testsFolder)
        try FileManager.default.createDirectory(at: tests, withIntermediateDirectories: true)
        try Data("import Testing".utf8).write(to: tests.appendingPathComponent("TipTests.swift"))

        let snapshot = try store.snapshotSources(of: p.id, to: root.appendingPathComponent("snap"), mode: Self.preview)
        let contents = try Dictionary(uniqueKeysWithValues: snapshot.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) })
        #expect(Set(contents.keys) == ["App.swift", "Other.swift", BuildMode.previewMainFileName])
        #expect(contents["App.swift"]?.contains("#Preview") == false)
        #expect(contents["Other.swift"] == text)
        #expect(contents[BuildMode.previewMainFileName]?.contains("\(PreviewRewriter.typeName(index: 1)).root()") == true)
        #expect(try String(contentsOf: store.directory(p.id).appendingPathComponent("App.swift"), encoding: .utf8) == text)
    }

    @Test func aMissingPreviewFailsTheSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BuildModeTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let p = try store.create(name: "Tips")
        try store.replaceSources(of: p.id, with: [(name: "App.swift", contents: "#Preview { A() }")])
        for mode in [Self.preview, .preview(file: "Gone.swift", index: 0)] {
            #expect(throws: PreviewSnapshotError.self) {
                try store.snapshotSources(of: p.id, to: root.appendingPathComponent("snap"), mode: mode)
            }
        }
    }

    // Test IDs as Swift Testing prints them (`String(describing: Test.ID)`), which is what a filter pattern is matched against.
    static let ids = [
        "TestsE2E.SplitTests",
        "TestsE2E.SplitTests/evenSplit()/TipTests.swift:5:6",
        "TestsE2E.SplitTests/evenSplit2()/TipTests.swift:9:6",
        "TestsE2E.SplitTests/splitSumsToTotal(people:)/TipTests.swift:12:6",
        "TestsE2E.SplitTestsMore",
        "TestsE2E.SplitTestsMore/oddSplit()/TipTests.swift:30:6",
        "TestsE2E.aXb()/TipTests.swift:40:6",
    ]

    /// The IDs a launch-time filter selects, matched the way Swift Testing does (`id.contains(Regex(pattern))`).
    static func selected(by filter: String) throws -> [String] {
        let regex = try Regex(GuestTestMain.filterPattern(for: filter))
        return ids.filter { $0.contains(regex) }
    }

    @Test func aFilterNamesOneTestExactlyNotEveryTestItPrefixes() throws {
        #expect(try Self.selected(by: "evenSplit") == ["TestsE2E.SplitTests/evenSplit()/TipTests.swift:5:6"])
        #expect(try Self.selected(by: "evenSplit()") == ["TestsE2E.SplitTests/evenSplit()/TipTests.swift:5:6"])
        #expect(try Self.selected(by: "SplitTests/evenSplit") == ["TestsE2E.SplitTests/evenSplit()/TipTests.swift:5:6"])
        #expect(try Self.selected(by: "Split").isEmpty)
    }

    @Test func aFilterNamingASuiteSelectsItsTestsButNotASuiteItPrefixes() throws {
        #expect(try Self.selected(by: "SplitTests") == Array(Self.ids[0...3]))
    }

    @Test func aParameterizedTestIsNamedWithoutItsArgumentLabels() throws {
        #expect(try Self.selected(by: "splitSumsToTotal") == ["TestsE2E.SplitTests/splitSumsToTotal(people:)/TipTests.swift:12:6"])
    }

    @Test func regexCharactersInAFilterAreLiteral() throws {
        #expect(try Self.selected(by: "a.b").isEmpty)
        #expect(try Self.selected(by: "evenSplit|oddSplit").isEmpty)
        #expect(try Self.selected(by: "(").isEmpty)  // not a regex syntax error
    }

    @Test func snapshotIncludesTestsFolderOnlyInTestsMode() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BuildModeTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let p = try store.create(name: "Tips")
        let tests = store.directory(p.id).appendingPathComponent(BuildMode.testsFolder)
        try FileManager.default.createDirectory(at: tests, withIntermediateDirectories: true)
        try Data("import Testing".utf8).write(to: tests.appendingPathComponent("TipTests.swift"))

        let app = try store.snapshotSources(of: p.id, to: root.appendingPathComponent("app"), mode: .app)
        #expect(!app.contains { $0.path.contains("/\(BuildMode.testsFolder)/") })
        let withTests = try store.snapshotSources(of: p.id, to: root.appendingPathComponent("tests"), mode: .tests)
        #expect(withTests.map(\.lastPathComponent).contains("TipTests.swift"))
        #expect(withTests.count == app.count + 1)
    }

    @Test func derivedSlotsAreRecognisedAndMapBackToTheirApp() {
        let app = "studio.blackpaw.guest.pa1b2c3d4"
        #expect(!BuildMode.isDerivedSlot(app))
        #expect(BuildMode.isDerivedSlot(BuildMode.testsBundleID(for: app)))
        #expect(BuildMode.isDerivedSlot(BuildMode.previewBundleID(for: app)))
        #expect(BuildMode.ownerBundleID(of: app) == app)
        #expect(BuildMode.ownerBundleID(of: BuildMode.testsBundleID(for: app)) == app)
        #expect(BuildMode.ownerBundleID(of: BuildMode.previewBundleID(for: app)) == app)
    }
}

private extension Array where Element == String {
    func containsPair(_ flag: String, _ value: String) -> Bool {
        indices.contains { self[$0] == flag && $0 + 1 < count && self[$0 + 1] == value }
    }
}

// MARK: Warm-up builds

/// A warm-up compiles and links the calculator's sources only to warm the compiler, then throws everything away.
@Suite struct BuildModeWarmUpTests {
    let env = BuildEnvironment(
        triple: "arm64-apple-ios\(testMinOS)", sdk: "/sdk", resourceDir: "/res", moduleCachePath: "/cache",
        pluginServerPath: "/fw/libSwiftInProcPluginServer.dylib", pluginPath: "/fw",
        linkPlatform: "2", minOS: testMinOS, sdkVersion: "18.0", clangRuntime: "/res/clang_rt.a")
    let sources = ["App.swift", "Model.swift", "Tests/TipTests.swift", BuildMode.testMainFileName, BuildMode.previewMainFileName]
        .map { URL(fileURLWithPath: "/src/\($0)") }

    @Test func neverReusesAnExecutableOrLeavesOneBehind() {
        #expect(!BuildMode.warmUp.mayReuseExecutable)
        #expect(BuildMode.app.mayReuseExecutable)
    }

    @Test func neverRecordsALastBuild() {
        #expect(!BuildMode.warmUp.recordsLastBuild)
        #expect(BuildMode.app.recordsLastBuild)
    }

    @Test func yieldsToARealEditLikeAPreview() {
        #expect(BuildMode.warmUp.slotKind == .preview)
        #expect(BuildMode.app.slotKind == .foreground)
    }

    @Test func isDisposableWhereNoOtherModeIs() {
        #expect(BuildMode.warmUp.isDisposable)
        for mode in [BuildMode.app, .tests, .preview(file: "App.swift", index: 1)] { #expect(!mode.isDisposable) }
    }

    @Test func compilesLikeTheAppBuildItWarms() throws {
        let warm = try BuildArgs.frontend(sources: sources, moduleName: "Demo", env: env, output: "/o/out.o", mode: .warmUp)
        let app = try BuildArgs.frontend(sources: sources, moduleName: "Demo", env: env, output: "/o/out.o", mode: .app)
        #expect(warm == app)
        #expect(!warm.contains("-entry-point-function-name"))
        #expect(!warm.contains { $0.contains("/Tests/") || $0.hasSuffix(BuildMode.testMainFileName) || $0.hasSuffix(BuildMode.previewMainFileName) })
        let link = BuildArgs.link(objects: ["/o/out.o"], output: "/o/out", env: env, mode: .warmUp)
        #expect(link == BuildArgs.link(objects: ["/o/out.o"], output: "/o/out", env: env, mode: .app))
    }

    @Test func installsInASlotOfItsOwnThatIsNeverTrusted() {
        let id = BuildMode.warmUp.bundleID(for: "studio.example.calc")
        #expect(id != "studio.example.calc")
        #expect(BuildMode.isDerivedSlot(id))
        #expect(BuildMode.ownerBundleID(of: id) == "studio.example.calc")
    }

    @Test func aWarmUpGuestIsNeverALaunchedApp() {
        #expect(GuestLaunchKind(.warmUp) == .preview)
    }
}
