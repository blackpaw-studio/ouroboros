// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// Which executables were hashed, in order.
final class HashLog: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    var io: VersionStoreIO {
        var io = VersionStoreIO.live
        io.executableHash = { [self] url in
            lock.withLock { paths.append(url.path) }
            return try VersionStoreIO.live.executableHash(url)
        }
        return io
    }

    /// The stored versions hashed since the last call.
    func takeVersions() -> [Int] {
        lock.withLock {
            defer { paths = [] }
            return paths.compactMap { $0.firstMatch(of: #/\/versions\/(\d+)\//#).flatMap { Int($0.1) } }
        }
    }
}

/// Hashing an app reads all of it, so how often that happens must not grow with the history. An app that is damaged inside
/// is still found before it is launched.
@Suite struct VersionHashingTests {
    private static let many = 500

    /// `many` versions, each made from the one before and with a build number of its own. Their files are clones of one.
    private func withManyVersions(_ body: (VersionFixture, VersionStore, HashLog) throws -> Void) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try f.add(0)
        try f.cloneVersionZero(upTo: Self.many)
        let hashes = HashLog()
        try body(f, f.reopened(io: hashes.io), hashes)
    }

    @Test func listingEveryVersionHashesNone() throws {
        try withManyVersions { f, store, hashes in
            try f.spoilApp(of: 3)
            #expect(store.listed().map(\.number) == Array(0..<Self.many), "one that is damaged inside is listed too")
            #expect(hashes.takeVersions().isEmpty)
            #expect(store.record(for: .version(3)) == nil && store.readableRecord(for: .version(3)) != nil)
            #expect(throws: VersionStoreError.damaged(.version(3))) { try store.app(for: .version(3)) }
        }
    }

    /// Going to such a version could only fail.
    @Test func aVersionWithAPartMissingIsNotListed() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...4 { try f.add(n) }
        try FileManager.default.removeItem(at: f.app(1))
        try FileManager.default.removeItem(at: f.app(2).appendingPathComponent("Calc"))
        try FileManager.default.removeItem(at: f.entry(3).appendingPathComponent("source/order.json"))
        #expect(f.store.listed().map(\.number) == [0, 4])
        f.promoteOnFullDisk(as: 5)
        #expect(f.store.listed().map(\.number) == [0, 4], "nor one whose promote never finished")
    }

    @Test func aHoldHashesOnlyUntilItFindsAGoodVersion() throws {
        try withManyVersions { f, store, hashes in
            let last = Self.many - 1
            #expect(store.goBackTarget(checked: nil) == last - 1)
            #expect(hashes.takeVersions() == [last - 1])

            try f.spoilApp(of: last - 1)
            try f.spoilApp(of: last - 2)
            #expect(store.goBackTarget(checked: nil) == last - 3)
            #expect(store.previous(of: last) == last - 3)
            #expect(hashes.takeVersions() == [last - 1, last - 2, last - 3, last - 1, last - 2, last - 3])
        }
    }

    /// The version being checked isn't current yet, so leaving it goes to the one that is.
    @Test func aHoldDuringACheckGoesToTheLastGoodVersionOrNowhere() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        for n in 0...2 { try f.add(n) }
        #expect(f.store.goBackTarget(checked: 3) == 2)
        #expect(f.store.goBackTarget(checked: 2) == 1, "the current one, running on other data")
        try f.spoilApp(of: 2)
        #expect(f.store.goBackTarget(checked: 3) == nil)
        #expect(f.store.goBackTarget(checked: nil) == 1)
        try f.setState(current: 0, next: 3)
        #expect(f.store.goBackTarget(checked: nil) == nil, "nothing is older")
    }

    @Test func withTheStateLostOnlyTheInstalledBuildOrTheNewestIsHashed() throws {
        try withManyVersions { f, store, hashes in
            try FileManager.default.removeItem(at: f.stateFile)
            #expect(store.current(installedBuild: 7) == 7)
            #expect(hashes.takeVersions() == [7])

            try f.spoilApp(of: Self.many - 1)
            #expect(store.current(installedBuild: nil) == Self.many - 2)
            #expect(hashes.takeVersions() == [Self.many - 1, Self.many - 2])

            try f.spoilApp(of: 7)
            #expect(store.current(installedBuild: 7) == Self.many - 2, "what is installed has no good copy")
        }
    }

    /// What is installed is no saved version's build, so every version might have been asked.
    @Test func aRecoveryHashesOnlyWhatItNeeds() throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try f.withVersions(1)
        try f.files.cloneVersionZero(upTo: Self.many)
        let hashes = HashLog(), disk = f.disk(storeIO: hashes.io)
        try f.install(9_999)
        let facts = try disk.facts(isLive: false)
        #expect(facts.installed == .init(build: 9_999, isInStore: false) && facts.current?.number == Self.many - 1)
        #expect(Set(hashes.takeVersions()) == [Self.many - 1])

        try f.install(7)
        #expect(try disk.facts(isLive: false).installed?.isInStore == true)
        #expect(Set(hashes.takeVersions()) == [Self.many - 1, 7])
        try f.files.spoilApp(of: 7)
        #expect(try disk.facts(isLive: false).installed?.isInStore == false, "its saved copy can't stand in for it")
    }
}

/// However a damaged version is reached, it is never the one that runs.
@MainActor @Suite struct DamagedVersionTests {
    typealias Host = SwapTestHost

    private func open(damaged: [Int]) async throws -> Host {
        let host = try Host(versions: 3)
        for n in damaged { try host.files.files.spoilApp(of: n) }
        #expect(await host.open())
        host.log = []
        return host
    }

    @Test func choosingItInTheStripOpensNothingAndSaysSo() async throws {
        let host = try await open(damaged: [1])
        #expect(host.files.store.listed().map(\.number) == [0, 1, 2])
        guard case .notStarted(let reason) = await host.go(to: 1) else { Issue.record("it went"); return }
        #expect(GoBackRule.note(for: reason) == "Version 1 couldn't be opened.")
        #expect(host.launches.isEmpty && host.driver.state.screen == .guest && host.current == 2)
        try host.expectAgreement()
    }

    @Test func aHoldSkipsIt() async throws {
        let host = try await open(damaged: [1])
        let target = try #require(host.files.store.goBackTarget(checked: nil))
        #expect(await host.go(to: target) == .swapped)
        #expect(host.current == 0 && host.installed == "old")
        try host.expectAgreement()
    }

    @Test func aCrashSkipsItToo() async throws {
        let host = try await open(damaged: [1])
        host.guests[2] = .diesInTheCheck
        host.events[1]?(.crashed)
        await host.settle()
        #expect(host.launches.last == "launch old(swapping)" && host.current == 0, "\(host.log)")
        try host.expectAgreement()
    }

    /// Its damaged copy isn't installed. The build is made again from its source.
    @Test func undoingAChangeRebuildsItInstead() async throws {
        let host = try Host(versions: 3)
        let edit = try await host.readyToSwap()
        host.guests[2] = .crashes
        try host.files.files.spoilApp(of: 2)
        _ = await host.swap(to: "new", edit: edit)
        #expect(host.launches == ["launch new(swapping)", "launch rebuilt(none)"] && host.log.contains("rebuild"))
        try host.expectAgreement()
    }

    /// With `state.json` lost as well, nothing says which version was current, and the newest is damaged.
    @Test func aRecoveryGoesToTheNewestGoodVersion() async throws {
        let host = try Host(versions: 3)
        try FileManager.default.removeItem(at: host.files.files.stateFile)
        try host.files.files.spoilApp(of: 2)
        try FileManager.default.removeItem(at: host.files.installedApp)
        host.start()
        _ = await host.driver.recoverAtBoot()
        #expect(await host.open())
        #expect(host.current == 1 && host.installed == "one" && host.launches == ["launch one(none)"], "\(host.log)")
        try host.expectAgreement()
    }
}
