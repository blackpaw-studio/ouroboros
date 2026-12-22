// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

/// The compiler's module cache: the SDK and interface modules an edit's first compile builds (about a minute for a
/// real app) are kept for later launches of the same app build, and never reused by another build.
struct EditModuleCacheTests {
    let temp: TempDirectory
    let build1 = ["1.0/1", "100/2000", "100/64", "100/64"]
    let build2 = ["1.0/2", "200/2100", "200/64", "200/64"]

    init() throws { temp = try TempDirectory() }

    private func cache(_ stamps: [String], sdk: String = "27.2") -> URL {
        EditModuleCache.url(caches: temp.url, target: "sim", sdkVersion: sdk, appBuild: EditModuleCache.key(stamps: stamps))
    }

    @Test func theSameAppBuildFindsItsCacheAgainAtTheNextLaunch() {
        #expect(cache(build1) == cache(build1))
    }

    /// A new app build carries new interfaces (and maybe a new compiler): its modules go in a new cache.
    @Test func aNewAppBuildOrSDKGetsAFreshCache() {
        #expect(cache(build2) != cache(build1))
        #expect(cache(build1, sdk: "27.3") != cache(build1))
    }

    @Test func theKeyIsAShortPlainName() {
        let key = EditModuleCache.key(stamps: ["1.0/1", "/a b/c", "-", "-"])
        #expect(key.count == 16)
        #expect(key.allSatisfy { $0.isHexDigit })
    }

    /// Each process's build folder is wiped at launch; the cache beside it is not.
    @Test func makingAProcessBuildFolderLeavesTheCache() throws {
        let current = cache(build1)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)

        _ = try BuildFolders.makeProcessFolder(root: temp.url.appendingPathComponent("Build"))
        _ = try BuildFolders.makeProcessFolder(root: temp.url.appendingPathComponent("Build"))

        #expect(FileManager.default.fileExists(atPath: current.path))
    }

    /// Caches of earlier builds and SDKs are hundreds of MB each and never read again.
    @Test func otherCachesAreRemovedAndEverythingElseIsKept() throws {
        let fm = FileManager.default
        let old = cache(build1), legacy = temp.url.appendingPathComponent("ModuleCache-sim-27.2")
        let current = cache(build2), build = temp.url.appendingPathComponent("Build")
        for folder in [old, legacy, current, build] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }

        EditModuleCache.removeOthers(in: temp.url, keeping: current)

        #expect(!fm.fileExists(atPath: old.path))
        #expect(!fm.fileExists(atPath: legacy.path))
        #expect(fm.fileExists(atPath: current.path))
        #expect(fm.fileExists(atPath: build.path))
    }
}
