// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation
import Testing
@testable import EditRunKit

/// Extra compile and link inputs for a library built against an app's own frameworks (the Ouroboros package on a real app).
@Suite struct BuildOptionsTests {
    let env = BuildEnvironment(
        triple: "arm64-apple-ios26.1-simulator", sdk: "/sdk", resourceDir: "/res", moduleCachePath: "/cache",
        pluginServerPath: "/fw/libSwiftInProcPluginServer.dylib", pluginPath: "/fw",
        linkPlatform: "ios-simulator", minOS: "26.1", sdkVersion: "27.2", clangRuntime: "/res/clang_rt.a")
    let sources = ["/src/A.swift", "/src/B.swift"].map(URL.init(fileURLWithPath:))

    private func values(after flag: String, in args: [String]) -> [String] {
        args.indices.dropLast().filter { args[$0] == flag }.map { args[$0 + 1] }
    }

    /// Today's exact arguments: Ouroboros and the SelfEditing demo must build as they did before the options existed.
    @Test func withoutOptionsTheArgumentsAreExactlyTodays() throws {
        let frontend = try BuildArgs.frontend(sources: sources, moduleName: "Edit1", env: env, output: "/o/Edit1.o")
        #expect(frontend == ["-c", "/src/A.swift", "/src/B.swift", "-target", "arm64-apple-ios26.1-simulator", "-sdk", "/sdk",
                             "-resource-dir", "/res", "-module-name", "Edit1", "-Onone", "-swift-version", "5",
                             "-module-cache-path", "/cache", "-diagnostic-style", "llvm", "-no-color-diagnostics",
                             "-enable-cross-import-overlays", "-parse-as-library",
                             "-in-process-plugin-server-path", "/fw/libSwiftInProcPluginServer.dylib", "-plugin-path", "/fw",
                             "-o", "/o/Edit1.o"])
        let link = BuildArgs.linkDylib(objects: ["/o/Edit1.o"], installName: "@rpath/Edit1.dylib", output: "/o/Edit1.dylib",
                                       env: env)
        #expect(link == ["-dylib", "-install_name", "@rpath/Edit1.dylib", "-arch", "arm64",
                         "-platform_version", "ios-simulator", "26.1", "27.2", "-syslibroot", "/sdk", "-L/sdk/usr/lib/swift",
                         "-rpath", "/usr/lib/swift", "/o/Edit1.o", "-lSystem", "/res/clang_rt.a", "-fixup_chains",
                         "-headerpad_max_install_names", "-adhoc_codesign", "-o", "/o/Edit1.dylib"])
    }

    @Test func emptyOptionsChangeNothing() throws {
        let plain = try BuildArgs.frontend(sources: sources, moduleName: "Edit1", env: env, output: "/o/Edit1.o",
                                           settings: BuildSettings(swiftMode: .six, customFlags: ["DEBUG"]))
        let withNone = try BuildArgs.frontend(sources: sources, moduleName: "Edit1", env: env, output: "/o/Edit1.o",
                                              settings: BuildSettings(swiftMode: .six, customFlags: ["DEBUG"]), options: .none)
        #expect(withNone == plain)
        #expect(BuildArgs.linkDylib(objects: ["/o/a.o"], installName: "@rpath/E.dylib", output: "/o/E", env: env, options: .none)
                == BuildArgs.linkDylib(objects: ["/o/a.o"], installName: "@rpath/E.dylib", output: "/o/E", env: env))
    }

    /// The edit compiles against the frameworks' interfaces (`-F`, and `-I` for a bare module such as GRDB) with the
    /// app target's language settings.
    @Test func compileOptionsSearchTheInterfacesWithTheAppsLanguageSettings() throws {
        let options = BuildOptions(frameworkSearchPaths: ["/ifaces"], importSearchPaths: ["/ifaces"], swiftVersion: 6,
                                   defines: ["DEBUG", "OUROBOROS"], upcomingFeatures: ["ExistentialAny"],
                                   defaultIsolation: "MainActor")
        let args = try BuildArgs.frontend(sources: sources, moduleName: "Edit1", env: env, output: "/o/Edit1.o",
                                          settings: BuildSettings(customFlags: ["DEBUG"]), options: options)

        #expect(values(after: "-F", in: args) == ["/ifaces"])
        #expect(values(after: "-I", in: args) == ["/ifaces"])
        #expect(values(after: "-swift-version", in: args) == ["6"])
        #expect(values(after: "-D", in: args) == ["DEBUG", "OUROBOROS"])
        #expect(values(after: "-enable-upcoming-feature", in: args) == ["ExistentialAny"])
        #expect(values(after: "-default-isolation", in: args) == ["MainActor"])
        #expect(args.suffix(2) == ["-o", "/o/Edit1.o"])
    }

    /// The edit library loads the copies inside the app: linked from the app's Frameworks folder, found at run time
    /// through the app's rpath.
    @Test func linkOptionsLinkTheAppsFrameworksAndAddTheRpaths() {
        let options = BuildOptions(linkFrameworkSearchPaths: ["/App.app/Frameworks"], frameworks: ["API", "CommonUI"],
                                   rpaths: ["@executable_path/Frameworks"])
        let args = BuildArgs.linkDylib(objects: ["/o/Edit1.o"], installName: "@rpath/Edit1.dylib", output: "/o/Edit1.dylib",
                                       env: env, options: options)

        #expect(values(after: "-F", in: args) == ["/App.app/Frameworks"])
        #expect(values(after: "-framework", in: args) == ["API", "CommonUI"])
        #expect(values(after: "-rpath", in: args) == ["/usr/lib/swift", "@executable_path/Frameworks"])
        #expect(args.suffix(2) == ["-o", "/o/Edit1.dylib"])
    }

    /// The app's frameworks may need a newer iOS than the device-derived target; the override moves the triple and
    /// the link's platform version together, keeping the simulator suffix.
    @Test func aMinOSOverrideMovesTheTripleAndTheLinkTogether() throws {
        let options = BuildOptions(minOS: "26.0")
        let args = try BuildArgs.frontend(sources: sources, moduleName: "Edit1", env: env, output: "/o/Edit1.o", options: options)
        let link = BuildArgs.linkDylib(objects: ["/o/Edit1.o"], installName: "@rpath/Edit1.dylib", output: "/o/Edit1.dylib",
                                       env: env, options: options)

        #expect(values(after: "-target", in: args) == ["arm64-apple-ios26.0-simulator"])
        #expect(link.contains(sequence: ["-platform_version", "ios-simulator", "26.0", "27.2"]))
    }

    /// Multi-threaded code generation writes one object per source, so it takes one output per source.
    @Test func threadsGenerateOneObjectPerSource() throws {
        let args = try BuildArgs.frontend(sources: sources, moduleName: "Edit1", env: env, outputs: ["/o/0.o", "/o/1.o"],
                                          options: BuildOptions(threads: 4))

        #expect(values(after: "-num-threads", in: args) == ["4"])
        #expect(values(after: "-o", in: args) == ["/o/0.o", "/o/1.o"])
    }

    @Test func outputsThatDoNotMatchTheThreadingAreRefused() {
        #expect(throws: BuildArgsError.outputCount(expected: 2, got: 1)) {
            try BuildArgs.frontend(sources: sources, moduleName: "Edit1", env: env, outputs: ["/o/Edit1.o"],
                                   options: BuildOptions(threads: 4))
        }
        #expect(throws: BuildArgsError.outputCount(expected: 1, got: 2)) {
            try BuildArgs.frontend(sources: sources, moduleName: "Edit1", env: env, outputs: ["/o/0.o", "/o/1.o"])
        }
    }
}

private extension Array where Element: Equatable {
    func contains(sequence: [Element]) -> Bool {
        guard sequence.count <= count else { return false }
        return (0...(count - sequence.count)).contains { Array(self[$0..<($0 + sequence.count)]) == sequence }
    }
}
