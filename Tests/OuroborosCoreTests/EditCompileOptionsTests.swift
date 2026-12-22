// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation
import Testing
@testable import OuroborosCore

/// What an app asks for, resolved against its bundle: interfaces from `OuroborosInterfaces`, the copies the edit
/// loads from the app's Frameworks folder.
struct EditCompileOptionsTests {
    let resources = URL(fileURLWithPath: "/App.app")
    let frameworks = URL(fileURLWithPath: "/App.app/Frameworks")

    /// The demo compiles against the SDK alone, exactly as before.
    @Test func noOptionsResolveToNoBuildOptions() {
        #expect(EditCompileOptions.none.buildOptions(resources: resources, frameworks: frameworks) == .none)
    }

    @Test func anAppsFrameworksCompileAgainstTheInterfacesAndLinkTheAppsCopies() {
        let options = EditCompileOptions(frameworks: ["API", "CommonUI"], swiftVersion: 6, defines: ["DEBUG"],
                                         minOS: "26.0", threads: 4)

        let resolved = options.buildOptions(resources: resources, frameworks: frameworks)

        #expect(resolved == BuildOptions(frameworkSearchPaths: ["/App.app/OuroborosInterfaces"],
                                         importSearchPaths: ["/App.app/OuroborosInterfaces"],
                                         linkFrameworkSearchPaths: ["/App.app/Frameworks"], frameworks: ["API", "CommonUI"],
                                         rpaths: ["@executable_path/Frameworks"], minOS: "26.0", swiftVersion: 6,
                                         defines: ["DEBUG"], threads: 4))
    }

    /// Language settings alone (no frameworks) add no search paths or rpaths.
    @Test func languageSettingsAloneAddNoPaths() {
        let resolved = EditCompileOptions(swiftVersion: 6, upcomingFeatures: ["ExistentialAny"], defaultIsolation: "MainActor")
            .buildOptions(resources: resources, frameworks: frameworks)

        #expect(resolved == BuildOptions(swiftVersion: 6, upcomingFeatures: ["ExistentialAny"], defaultIsolation: "MainActor"))
    }
}
