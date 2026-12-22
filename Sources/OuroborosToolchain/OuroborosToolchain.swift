// SPDX-License-Identifier: Apache-2.0
import AgentKit
import EditRunKit
import Foundation
import os
import OuroborosCore

/// Where the app's compiler finds its inputs, and where its caches go. The bundle script puts the resource dir and the
/// SDK index in the app's resources and the plugin server and macro plugins in its Frameworks folder; SDKs are
/// downloaded or imported into Application Support (the simulator's comes bundled).
public struct OuroborosToolchain: Sendable {
    public enum Failure: Error, LocalizedError {
        case missingBundleFolders

        public var errorDescription: String? { "The app bundle has no resources or Frameworks folder for the compiler." }
    }

    public let layout: ToolchainLayout
    /// The SDK versions the app offers (the locator's catalog, which it keeps private).
    public let catalog: SDKCatalog.Catalog
    /// `Caches/Ouroboros`: module caches and the per-process build folders.
    public let caches: URL
    public let platform: BuildPlatform
    /// This app build's module cache key (`EditModuleCache.key`).
    public let appBuild: String

    public init(layout: ToolchainLayout, catalog: SDKCatalog.Catalog, caches: URL, platform: BuildPlatform = .current,
                appBuild: String) {
        self.layout = layout
        self.catalog = catalog
        self.caches = caches
        self.platform = platform
        self.appBuild = appBuild
    }

    /// The app's own bundle, the bundled SDK catalog and `Application Support/SDK`.
    public static func live(bundle: Bundle = .main, catalog: SDKCatalog.Catalog = .bundled) throws -> OuroborosToolchain {
        guard let resources = bundle.resourceURL, let frameworks = bundle.privateFrameworksURL else {
            throw Failure.missingBundleFolders
        }
        let sdks = SDKLocator(sdkRoot: SDKLocator.defaultRoot(), bundleResources: resources, catalog: catalog)
        let stamps = ToolchainInfo.stamps(info: bundle.infoDictionary ?? [:], executable: bundle.executableURL,
                                          resources: resources, frameworks: frameworks)
            + [ToolchainInfo.fileStamp(resources.appendingPathComponent(EditCompileOptions.interfacesFolderName))]
        return OuroborosToolchain(layout: ToolchainLayout(resources: resources, frameworks: frameworks, sdks: sdks),
                                    catalog: catalog,
                                    // Kept as `SelfEditing` on purpose, like the other on-device folder names.
                                    caches: URL.cachesDirectory.appendingPathComponent("SelfEditing", isDirectory: true),
                                    appBuild: EditModuleCache.key(stamps: stamps))
    }

    /// The folders this process builds into, by root, made once each: making one again would delete libraries this
    /// process has loaded.
    private static let buildRoots = OSAllocatedUnfairLock<[String: URL]>(initialState: [:])

    /// Where this process's edits are built. The first call deletes the folders earlier processes left; later calls
    /// return the same folder.
    public func buildRoot() throws -> URL {
        let root = caches.appendingPathComponent("Build", isDirectory: true)
        return try Self.buildRoots.withLock { made in
            if let folder = made[root.path] { return folder }
            let folder = try BuildFolders.makeProcessFolder(root: root)
            made[root.path] = folder
            return folder
        }
    }

    /// The newest installed SDK, at this device's iOS capped to it. Throws
    /// `SDKLocatorError.notInstalled` until an SDK is downloaded or imported.
    public func environment() throws -> BuildEnvironment {
        let resolved = layout.resolveTarget(platform: platform, deviceOS: ProcessInfo.processInfo.operatingSystemVersion)
        let cache = EditModuleCache.url(caches: caches, target: platform.cacheName, sdkVersion: resolved.sdkVersion,
                                        appBuild: appBuild)
        EditModuleCache.removeOthers(in: caches, keeping: cache)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        return try layout.environment(platform: platform, minOS: resolved.minOS, sdkVersion: resolved.sdkVersion,
                                      moduleCache: cache, compilerID: ToolchainInfo.swiftVersion)
    }
}

extension BuildPlatform {
    /// The platform this app is running on.
    public static var current: BuildPlatform {
        #if targetEnvironment(simulator)
        .simulator
        #else
        .device
        #endif
    }

    /// The module cache's folder name, as Ouroboros names its targets.
    var cacheName: String { self == .device ? "ios" : "sim" }
}
