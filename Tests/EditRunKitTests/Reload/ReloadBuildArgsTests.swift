// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

/// A reload's library build: a dylib with its own module and install name per reload, linked like the app otherwise.
@Suite struct ReloadBuildArgsTests {
    let env = BuildEnvironment(
        triple: "arm64-apple-ios\(testMinOS)", sdk: "/sdk", resourceDir: "/res", moduleCachePath: "/cache",
        pluginServerPath: "/fw/libSwiftInProcPluginServer.dylib", pluginPath: "/fw",
        linkPlatform: "2", minOS: testMinOS, sdkVersion: "18.0", clangRuntime: "/res/clang_rt.a")

    private func value(after flag: String, in args: [String]) -> String? {
        args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    @Test func aDylibLinkMakesALibraryNamedForItsEdit() {
        let edit = ReloadEdit(number: 3)
        let args = BuildArgs.linkDylib(objects: ["/o/Edit3.o"], installName: edit.installName, output: "/o/Edit3.dylib", env: env)
        #expect(args.contains("-dylib"))
        #expect(value(after: "-install_name", in: args) == "@rpath/Edit3.dylib")
        #expect(args.contains("/o/Edit3.o"))
        #expect(args.suffix(2) == ["-o", "/o/Edit3.dylib"])
    }

    /// Everything but the product kind is the app's link: same platform, SDK, runtime and signing flags.
    @Test func aDylibLinkIsTheAppLinkPlusTheLibraryFlags() {
        let app = BuildArgs.link(objects: ["/o/a.o"], output: "/o/out", env: env)
        let dylib = BuildArgs.linkDylib(objects: ["/o/a.o"], installName: "@rpath/Edit1.dylib", output: "/o/out", env: env)
        #expect(dylib.filter { !["-dylib", "-install_name", "@rpath/Edit1.dylib"].contains($0) } == app)
        #expect(!app.contains("-dylib"))
    }

    @Test func eachReloadHasItsOwnModuleFileAndInstallName() {
        let edits = (1...4).map(ReloadEdit.init(number:))
        #expect(edits.map(\.moduleName) == ["Edit1", "Edit2", "Edit3", "Edit4"])
        #expect(Set(edits.map(\.fileName)).count == 4)
        #expect(Set(edits.map(\.installName)).count == 4)
        #expect(edits.allSatisfy { $0.installName == "@rpath/\($0.fileName)" })
    }

    /// v1 is the app's own view, so the first reload shows v2.
    @Test func theFirstReloadIsVersionTwo() {
        #expect(ReloadEdit(number: 1).label == "v2")
        #expect(ReloadEdit(number: 7).label == "v8")
    }

    /// A library has no entry point to rename, and its frontend call is the app's for a one-file module.
    @Test func theLibraryCompilesAsALibraryUnderItsModuleName() throws {
        let edit = ReloadEdit(number: 2)
        let args = try BuildArgs.frontend(sources: [URL(fileURLWithPath: "/src/\(edit.sourceFileName)")], moduleName: edit.moduleName,
                                          env: env, output: "/o/Edit2.o")
        #expect(value(after: "-module-name", in: args) == "Edit2")
        #expect(args.contains("-parse-as-library"))
        #expect(!args.contains("-entry-point-function-name"))
    }
}
