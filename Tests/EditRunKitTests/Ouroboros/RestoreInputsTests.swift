// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// Going back and a failed edit both put the source back with `VersionStore.restoreSource`. A build is made from more than
/// Swift files, so images, data files and build settings must come back with them, and anything the edit added must go.
@Suite struct RestoreInputsTests {
    private struct Inputs: Equatable {
        var assets: [String: String]
        var flags: [String]
    }

    private func put(_ f: VersionFixture, assets: [String: String], flags: [String]) throws {
        let store = f.projects.assetStore(for: f.project.id)
        for asset in store.list() { try store.delete(name: asset.name) }
        for (name, text) in assets { try store.write(name: name, data: Data(text.utf8)) }
        var build = try f.projects.load(f.project.id).build
        build.customFlags = flags
        _ = try f.projects.setBuildSettings(f.project.id, build)
    }

    private func inputs(_ f: VersionFixture) throws -> Inputs {
        let store = f.projects.assetStore(for: f.project.id)
        let assets = try Dictionary(uniqueKeysWithValues: store.list().map {
            ($0.name, String(decoding: try store.read(name: $0.name, limit: 1 << 20), as: UTF8.self))
        })
        return Inputs(assets: assets, flags: try f.projects.load(f.project.id).build.customFlags)
    }

    private let first = Inputs(assets: ["logo.png": "logo one", "tips.json": "[1]"], flags: ["ONE"])
    private let second = Inputs(assets: ["tips.json": "[1,2]", "click.wav": "click"], flags: ["TWO", "THREE"])

    private func withTwoVersions(_ body: (VersionFixture) throws -> Void) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try put(f, assets: first.assets, flags: first.flags)
        try f.add(0)
        try put(f, assets: second.assets, flags: second.flags)
        try f.add(1)
        try body(f)
    }

    @Test func goingBackBringsBackImagesDataFilesAndSettings() throws {
        try withTwoVersions { f in
            #expect(try inputs(f) == second)
            try f.store.restoreSource(.version(0))
            #expect(try inputs(f) == first)
        }
    }

    /// An edit that adds an image, rewrites a data file and changes a setting, then fails.
    @Test func aFailedEditTakesAwayWhatItAddedAndRestoresWhatItChanged() throws {
        try withTwoVersions { f in
            try put(f, assets: second.assets.merging(["added.png": "new image", "tips.json": "[]"]) { $1 }, flags: ["FOUR"])
            try f.store.restoreSource(.version(1))
            #expect(try inputs(f) == second)
            #expect(!f.projects.assetStore(for: f.project.id).list().map(\.name).contains("added.png"))
        }
    }

    @Test func aCandidateIsComparedWithTheSettingsToo() throws {
        try withTwoVersions { f in
            try f.store.saveCandidate(f.draft(build: 20, parent: 1))
            #expect(try f.store.sourceChanged(since: .candidate) == false)
            try put(f, assets: second.assets, flags: ["CHANGED"])
            #expect(try f.store.sourceChanged(since: .candidate))
        }
    }
}
