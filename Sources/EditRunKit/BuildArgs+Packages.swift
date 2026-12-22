// SPDX-License-Identifier: Apache-2.0
import Foundation
import AgentKit

/// The host's side of the package-build seam: package plans and runners take a `PackageBuildEnvironment` and a
/// `PackageModuleArguments`, both derived here from the full build environment. `BuildArgs.swift` stays unchanged
/// because the SDK-index scripts read it by path.
extension BuildEnvironment {
    public var packageBuild: PackageBuildEnvironment {
        PackageBuildEnvironment(triple: triple, sdk: sdk, resourceDir: resourceDir, moduleCachePath: moduleCachePath,
                                compilerID: compilerID, sdkVersion: sdkVersion)
    }

    /// `BuildArgs.module` for one package module in this environment.
    public var packageModuleArguments: PackageModuleArguments {
        { [self] compile in
            try BuildArgs.module(sources: compile.sources, moduleName: compile.moduleName, swiftVersion: compile.swiftVersion,
                                 settings: compile.settings, importPaths: compile.importPaths, env: self,
                                 objectOut: compile.objectOut, moduleOut: compile.moduleOut)
        }
    }
}
