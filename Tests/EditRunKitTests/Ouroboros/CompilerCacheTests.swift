// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import EditRunKit

@Suite struct CompilerCacheTests {
    private let caches = FileManager.default.temporaryDirectory.appendingPathComponent("caches-\(UUID().uuidString)")
    private var folder: URL { caches.appendingPathComponent("ModuleCache-ios-27.2") }
    private func cache(_ identity: String = "app 1") -> CompilerCache { CompilerCache(folder: folder, identity: identity) }

    private func addModules(_ names: String...) throws {
        let hash = folder.appendingPathComponent("3A9F")
        try FileManager.default.createDirectory(at: hash, withIntermediateDirectories: true)
        for name in names { try Data("m".utf8).write(to: hash.appendingPathComponent(name)) }
    }

    @Test func aMissingOrEmptyFolderIsCold() throws {
        #expect(cache().state() == .cold)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("modules.timestamp"))
        #expect(cache().state() == .cold)
    }

    @Test func aCacheABuildFinishedWithIsWarm() throws {
        try addModules("SwiftUI.swiftmodule", "UIKit.pcm")
        cache().markComplete()
        #expect(cache().state() == .warm)
    }

    /// The app died partway through a cold compile.
    @Test func modulesNoBuildFinishedWithAreNeitherColdNorWarm() throws {
        try addModules("UIKit.pcm")
        #expect(cache().state() == .partial)
    }

    /// An update moves the app and its SDK, so the compiler builds its modules again.
    @Test func anotherInstallsCacheIsNotWarm() throws {
        try addModules("UIKit.pcm")
        cache("app 1").markComplete()
        #expect(cache("app 2").state() == .partial)
    }

    @Test func aCacheThatLostModulesIsNotWarm() throws {
        try addModules("UIKit.pcm", "SwiftUI.swiftmodule")
        cache().markComplete()
        try FileManager.default.removeItem(at: folder.appendingPathComponent("3A9F/UIKit.pcm"))
        #expect(cache().state() == .partial)
    }

    @Test func anEmptyCacheIsNeverMarkedComplete() throws {
        cache().markComplete()
        #expect(cache().state() == .cold)
    }

    @Test func emptyingTakesOnlyTheModuleCache() throws {
        try addModules("UIKit.pcm")
        cache().markComplete()
        let neighbour = caches.appendingPathComponent("Build/out.o")
        try FileManager.default.createDirectory(at: neighbour.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("o".utf8).write(to: neighbour)
        try cache().empty()
        #expect(cache().state() == .cold)
        #expect(FileManager.default.fileExists(atPath: neighbour.path))
        try cache().empty()   // already empty: no trouble
    }

    @Test func aFolderThatIsNotAModuleCacheIsNeverEmptied() throws {
        let projects = caches.appendingPathComponent("Projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        #expect(throws: CompilerCache.NotAModuleCache.self) { try CompilerCache(folder: projects, identity: "x").empty() }
        #expect(FileManager.default.fileExists(atPath: projects.path))
    }
}
