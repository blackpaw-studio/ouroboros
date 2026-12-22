// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

/// What a go-back and a failed edit leave of a build's non-Swift inputs, through the swap driver and not just the store.
@MainActor @Suite struct RestoreThroughDriverTests {
    typealias Host = SwapTestHost

    /// Version 0 has no images, 1 has `logo.png` and 2 has that and `added.png`; each has its own flag.
    private static func prepare(_ files: VersionFixture, _ n: Int) throws {
        let assets = files.projects.assetStore(for: files.project.id)
        for asset in assets.list() { try assets.delete(name: asset.name) }
        if n >= 1 { try assets.write(name: "logo.png", data: Data("logo \(n)".utf8)) }
        if n >= 2 { try assets.write(name: "added.png", data: Data("added".utf8)) }
        var build = try files.projects.load(files.project.id).build
        build.customFlags = ["V\(n)"]
        _ = try files.projects.setBuildSettings(files.project.id, build)
    }

    private func names(_ host: Host) -> [String] {
        host.files.files.projects.assetStore(for: host.files.files.project.id).list().map(\.name).sorted()
    }

    private func logo(_ host: Host) throws -> String {
        let store = host.files.files.projects.assetStore(for: host.files.files.project.id)
        return String(decoding: try store.read(name: "logo.png", limit: 1 << 10), as: UTF8.self)
    }

    private func flags(_ host: Host) throws -> [String] {
        try host.files.files.projects.load(host.files.files.project.id).build.customFlags
    }

    @Test func goingBackTakesAwayImagesALaterVersionAddedAndBringsBackTheOnesItHad() async throws {
        let host = try Host(versions: 3, prepare: Self.prepare)
        #expect(await host.open())
        #expect(names(host) == ["added.png", "logo.png"])
        #expect(try flags(host) == ["V2"])

        #expect(await host.go(to: 1) == .swapped)
        #expect(names(host) == ["logo.png"])
        #expect(try logo(host) == "logo 1")
        #expect(try flags(host) == ["V1"])

        #expect(await host.go(to: 0) == .swapped)
        #expect(names(host).isEmpty)
        #expect(try flags(host) == ["V0"])

        #expect(await host.go(to: 2) == .swapped, "and forward again")
        #expect(names(host) == ["added.png", "logo.png"])
        #expect(try flags(host) == ["V2"])
        try host.expectAgreement()
    }

    /// An edit adds an image, changes a data file and a setting; its version fails to start.
    @Test func aFailedEditTakesAwayWhatItAddedAndBringsBackWhatItChanged() async throws {
        let host = try Host(versions: 2, prepare: Self.prepare)
        let edit = try await host.readyToSwap()
        let store = host.files.files.projects.assetStore(for: host.files.files.project.id)
        try store.write(name: "click.wav", data: Data("click".utf8))
        try store.write(name: "logo.png", data: Data("changed by the edit".utf8))
        var build = try host.files.files.projects.load(host.files.files.project.id).build
        build.customFlags = ["EDIT"]
        _ = try host.files.files.projects.setBuildSettings(host.files.files.project.id, build)
        host.guests[2] = .isKilled

        guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("it swapped"); return }

        #expect(names(host) == ["logo.png"], "the added image is gone")
        #expect(try logo(host) == "logo 1")
        #expect(try flags(host) == ["V1"])
        try host.expectAgreement()
    }

    // MARK: Packages

    private static let packages = ["apple/swift-algorithms", "apple/swift-numerics"]

    private static func list(_ names: ArraySlice<String>) -> PackagesResolved {
        PackagesResolved(requirements: names.map { .init(url: "https://github.com/\($0)", version: "from: 1.0.0") },
                         pins: names.map { .init(url: "https://github.com/\($0)", tag: "1.0.\(names.count)", commit: String(repeating: "a", count: 40)) })
    }

    /// Version 0 has no packages, 1 has one and 2 has two.
    private static func preparePackages(_ files: VersionFixture, _ n: Int) throws {
        try list(packages.prefix(n)).save(to: files.projects.directory(files.project.id))
    }

    /// The file as it is on disk, not what it decodes to.
    private func packageFile(_ host: Host) -> Data? {
        try? Data(contentsOf: host.files.files.projects.directory(host.files.files.project.id).appendingPathComponent(PackagesResolved.fileName))
    }

    @Test func goingBackPutsThePackageListBackExactly() async throws {
        let host = try Host(versions: 3, prepare: Self.preparePackages)
        #expect(await host.open())
        let two = try #require(packageFile(host))
        #expect(await host.go(to: 1) == .swapped)
        let one = try #require(packageFile(host))
        #expect(one != two)
        #expect(await host.go(to: 0) == .swapped)
        #expect(packageFile(host) == nil, "a version without packages has no list")
        #expect(await host.go(to: 2) == .swapped)
        #expect(packageFile(host) == two)
    }

    @Test(arguments: [true, false], ["adds", "removes"])
    func aCancelledOrFailedEditPutsThePackageListBackExactly(isCancelled: Bool, change: String) async throws {
        let host = try Host(versions: 2, prepare: Self.preparePackages)
        let before = try #require(packageFile(host)), edit = try await host.readyToSwap()
        try Self.list(Self.packages.prefix(change == "adds" ? 2 : 0)).save(to: host.files.files.projects.directory(host.files.files.project.id))
        #expect(packageFile(host) != before)
        if isCancelled {
            await host.driver.restoreSource(edit)
        } else {
            host.guests[2] = .isKilled
            guard case .failed = await host.swap(to: "new", edit: edit) else { Issue.record("it swapped"); return }
        }
        #expect(packageFile(host) == before)
    }
}
