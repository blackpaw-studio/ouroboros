// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

@Suite struct ContainerCopyTests {
    private static let now = Date(timeIntervalSince1970: 1_000)

    private func replaced(_ f: VersionFixture, io: VersionStoreIO = .live, now: Date = Self.now) -> ReplacedData {
        ReplacedData(root: f.storeRoot.appendingPathComponent("replaced-data"), io: io, now: { now })
    }

    private func names(_ folder: URL) -> Set<String> {
        Set((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? [])
    }

    // MARK: Copying

    @Test func theCopyLeavesOutCapturesCachesAndTemporaryFiles() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer([
            "Documents/tape.json": "tape", "Library/Preferences/p.plist": "prefs", "Library/Logs/other.log": "log",
            "Documents/tmp/mine.txt": "mine", "Library/Caches/c": "x", "tmp/t": "x", "SystemData/s": "x",
            "Library/Logs/Appwright/run/shot.png": "x",
        ])
        let copy = f.root.appendingPathComponent("copy")
        try ContainerCopy.copy(container, to: copy)
        #expect(names(copy) == ["Documents", "Documents/tape.json", "Documents/tmp", "Documents/tmp/mine.txt", "Library",
                                "Library/Preferences", "Library/Preferences/p.plist", "Library/Logs", "Library/Logs/other.log"])
        #expect(textOnDisk(copy.appendingPathComponent("Documents/tape.json")) == "tape")
    }

    @Test func changingTheContainerLaterDoesNotChangeTheCopy() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer(["Documents/tape.json": "tape"])
        let copy = f.root.appendingPathComponent("copy")
        try ContainerCopy.copy(container, to: copy)
        let handle = try FileHandle(forWritingTo: container.appendingPathComponent("Documents/tape.json"))
        try handle.write(contentsOf: Data("XXXX".utf8))
        try handle.close()
        #expect(textOnDisk(copy.appendingPathComponent("Documents/tape.json")) == "tape")
    }

    @Test func linksAreCopiedAsLinksAndNeverFollowed() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let fm = FileManager.default
        let outside = try f.makeContainer(["secret.txt": "secret", "Caches/keep.txt": "keep"])
        let container = try f.makeContainer(["Documents/tape.json": "tape"])
        let links = ["Library": outside.path, "Documents/file": outside.appendingPathComponent("secret.txt").path,
                     "Documents/dangling": "/nowhere/at/all", "Documents/loop": ".."]
        for (name, target) in links { try fm.createSymbolicLink(atPath: container.appendingPathComponent(name).path, withDestinationPath: target) }

        let copy = f.root.appendingPathComponent("copy")
        try ContainerCopy.copy(container, to: copy)
        for (name, target) in links {
            #expect(try fm.destinationOfSymbolicLink(atPath: copy.appendingPathComponent(name).path) == target)
        }
        try fm.removeItem(at: copy)
        #expect(names(outside) == ["secret.txt", "Caches", "Caches/keep.txt"])
    }

    @Test func aContainerThatIsItselfALinkIsRefused() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let link = f.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: try f.makeContainer(["a": "a"]))
        #expect(throws: ContainerCopyError.notAFolder) { try ContainerCopy.copy(link, to: f.root.appendingPathComponent("copy")) }
        #expect(!isOnDisk(f.root.appendingPathComponent("copy")))
    }

    // MARK: Exchanging

    @Test func afterAnExchangeTheOldDataIsInReplacedData() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer(["Documents/tape.json": "current", "tmp/t": "x"])
        let data = try f.makeContainer(["Documents/tape.json": "version's own"])
        let replaced = replaced(f)
        let stamp = try replaced.stage(data, for: container)
        #expect(textOnDisk(container.appendingPathComponent("Documents/tape.json")) == "current", "staging changes nothing")
        try replaced.exchange(stamp, with: container)
        try replaced.exchange(stamp, with: container)  // repeatable

        #expect(textOnDisk(container.appendingPathComponent("Documents/tape.json")) == "version's own")
        #expect(textOnDisk(data.appendingPathComponent("Documents/tape.json")) == "version's own", "the version keeps its copy")
        #expect(textOnDisk(try #require(replaced.data(stamp)).appendingPathComponent("Documents/tape.json")) == "current")
        replaced.sweep()
        #expect(replaced.data(stamp) != nil)
    }

    /// What was there when the copy was made comes back, whatever the version did to it since.
    @Test func puttingBackReturnsTheExactDataAndKeepsWhatItReplaces() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer([Self.tape: "current"])
        let replaced = replaced(f)
        let kept = try replaced.stageCopy(of: container, usedBy: 3)
        try f.put("changed", at: Self.tape, in: container)
        for _ in 0..<2 {
            #expect(try replaced.putBack(kept, into: container) == .settled)
            #expect(textOnDisk(container.appendingPathComponent(Self.tape)) == "current")
            #expect(textOnDisk(try #require(replaced.data(kept)).appendingPathComponent(Self.tape)) == "changed")
        }
    }

    /// The journal names both stamps before the exchange, so recovery calls `putBack` without knowing how far it got.
    @Test(arguments: [true, false])
    func puttingBackIsRightWhereverTheRetryOrThePutBackDied(sweepingFirst: Bool) throws {
        for steps in 0..<20 {
            let f = try VersionFixture(); defer { f.cleanUp() }
            let container = try f.makeContainer([Self.tape: "current"])
            let kept = try replaced(f).stageCopy(of: container, usedBy: 3)
            let own = try replaced(f).stage(try f.makeContainer([Self.tape: "own"]), for: container)
            let disk = DyingDisk(stepsBeforeDeath: steps)
            let dying = replaced(f, io: disk.io)
            try? dying.exchange(own, with: container)
            _ = try? dying.putBack(kept, into: container)

            if sweepingFirst { replaced(f).sweep() }
            #expect(try replaced(f).putBack(kept, into: container) == .settled)
            #expect(textOnDisk(container.appendingPathComponent(Self.tape)) == "current")
            if !disk.died { return }
        }
        Issue.record("the work never finished")
    }

    @Test func aCopyFromBeforeAChangeIsItsVersionsUntilItIsPutBack() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer([Self.tape: "current"])
        let replaced = replaced(f)
        let kept = try replaced.stageCopy(of: container, usedBy: 3)
        _ = try replaced.stageCopy(of: container, usedBy: nil)
        replaced.sweep()
        #expect(replaced.stamps().count == 2 && replaced.latest(usedBy: 3) == kept)
        try replaced.putBack(kept, into: container)
        #expect(replaced.latest(usedBy: 3) == nil, "it holds what the other version left")
    }

    @Test func aStageKilledAtAnyStepIsSweptAway() throws {
        for steps in 0..<20 {
            let f = try VersionFixture(); defer { f.cleanUp() }
            let container = try f.makeContainer(["Documents/tape.json": "current"])
            let data = try f.makeContainer(["Documents/tape.json": "own"])
            let disk = DyingDisk(stepsBeforeDeath: steps)
            _ = try? replaced(f, io: disk.io).stage(data, for: container)
            replaced(f).sweep()
            #expect(replaced(f).stamps().isEmpty && f.leftovers().isEmpty)
            #expect(textOnDisk(container.appendingPathComponent("Documents/tape.json")) == "current")
            if !disk.died { return }
        }
        Issue.record("the work never finished")
    }

    /// Copies a folder over itself, so that it gets a new identity, as a restore from a backup gives it.
    private func recreate(_ folder: URL, _ f: VersionFixture) throws {
        let copy = f.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: folder, to: copy)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: copy, to: folder)
    }

    private static let tape = "Documents/tape.json"

    @Test(arguments: [false, true])
    func puttingBackWorksAfterARestoreToAnotherPhone(exchanged: Bool) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer([Self.tape: "current"])
        let replaced = replaced(f)
        let stamp = try replaced.stageCopy(of: container, usedBy: 3)
        try f.put("changed", at: Self.tape, in: container)
        if exchanged { try replaced.putBack(stamp, into: container) }
        try recreate(f.storeRoot, f)
        try recreate(container, f)

        #expect(try replaced.putBack(stamp, into: container) == .settled)
        #expect(textOnDisk(container.appendingPathComponent(Self.tape)) == "current")
    }

    /// The guest can delete the marker in its own container. Undoing doesn't depend on it: the copy has its own.
    @Test func aGuestThatDeletesItsMarkerStillGetsTheOldDataBack() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer([Self.tape: "current"])
        let replaced = replaced(f)
        let kept = try replaced.stageCopy(of: container, usedBy: 3)
        let own = try replaced.stage(try f.makeContainer([Self.tape: "own"]), for: container)
        try replaced.exchange(own, with: container)
        try FileManager.default.removeItem(at: container.appendingPathComponent(ContainerCopy.markerName))
        replaced.sweep()
        #expect(try replaced.putBack(kept, into: container) == .settled)
        #expect(textOnDisk(container.appendingPathComponent(Self.tape)) == "current")
    }

    @Test func aMissingContainerGetsItsDataBack() throws {
        for steps in 0..<20 {
            let f = try VersionFixture(); defer { f.cleanUp() }
            let container = try f.makeContainer([Self.tape: "current"])
            let stamp = try replaced(f).stageCopy(of: container, usedBy: 3)
            try FileManager.default.removeItem(at: container.deletingLastPathComponent())
            let disk = DyingDisk(stepsBeforeDeath: steps)
            _ = try? replaced(f, io: disk.io).putBack(stamp, into: container)

            #expect(try replaced(f).putBack(stamp, into: container) == .settled)
            #expect(textOnDisk(container.appendingPathComponent(Self.tape)) == "current")
            if !disk.died { return }
        }
        Issue.record("the work never finished")
    }

    @Test(arguments: ["no note", "no data", "linked container"])
    func aDamagedEntryNeverBlocksBoot(_ damage: String) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let fm = FileManager.default
        let container = try f.makeContainer([Self.tape: "current"])
        let replaced = replaced(f)
        let stamp = try replaced.stageCopy(of: container, usedBy: 3)
        try f.put("changed", at: Self.tape, in: container)
        let entry = try #require(replaced.data(stamp)).deletingLastPathComponent()
        switch damage {
        case "no note": try fm.removeItem(at: entry.appendingPathComponent("exchange.json"))
        case "no data": try fm.removeItem(at: entry.appendingPathComponent("data"))
        default:
            let aside = f.root.appendingPathComponent("aside")
            try fm.moveItem(at: container, to: aside)
            try fm.createSymbolicLink(at: container, withDestinationURL: aside)
        }
        #expect(try replaced.putBack(stamp, into: container) == .unsure)
        #expect(textOnDisk(container.appendingPathComponent(Self.tape)) == "changed")
        if damage != "no data" { #expect(textOnDisk(entry.appendingPathComponent("data/\(Self.tape)")) == "current") }
    }

    @Test func theMarkerIsLeftOutOfLaterCopies() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer([Self.tape: "current"])
        let replaced = replaced(f)
        try replaced.exchange(try replaced.stage(try f.makeContainer([Self.tape: "own"]), for: container), with: container)
        #expect(isOnDisk(container.appendingPathComponent(ContainerCopy.markerName)))
        let copy = f.root.appendingPathComponent("copy")
        try ContainerCopy.copy(container, to: copy)
        #expect(names(copy) == ["Documents", Self.tape])
    }

    @Test func onlyTheLatestTenReplacedCopiesAreKept() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer(["Documents/tape.json": "0"])
        let own = try f.makeContainer([:])
        for n in 1...12 {
            // The clock going back must not make the newest copy look like the oldest.
            let replaced = replaced(f, now: Self.now.addingTimeInterval(Double(-n)))
            try f.put("\(n)", at: "n", in: own)
            try replaced.exchange(try replaced.stage(own, for: container), with: container)
        }
        let replaced = replaced(f)
        replaced.prune()
        #expect(replaced.stamps().map { textOnDisk(replaced.data($0)!.appendingPathComponent("n")) } == (2...11).map { "\($0)" })
        #expect(textOnDisk(container.appendingPathComponent("n")) == "12")
        #expect(f.leftovers().isEmpty)
    }

    // MARK: Copies from before an edit that failed

    @Test func aKeptCopyIsFoundByItsVersionAndCanBeGivenBack() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let replaced = replaced(f)
        for (version, text) in [(3, "old"), (3, "new"), (4, "other")] { try replaced.keep(f.makeContainer([Self.tape: text]), usedBy: version) }
        replaced.sweep()
        #expect(replaced.stamps().count == 3 && replaced.latest(usedBy: 5) == nil)

        let container = try f.makeContainer([Self.tape: "emptied"])
        let kept = try #require(replaced.latest(usedBy: 3).flatMap { replaced.data($0) })
        let stamp = try replaced.stage(kept, for: container)
        #expect(replaced.latest(usedBy: 3) != stamp, "a staged copy is not a kept one")
        try replaced.exchange(stamp, with: container)
        #expect(textOnDisk(container.appendingPathComponent(Self.tape)) == "new")
        #expect(textOnDisk(kept.appendingPathComponent(Self.tape)) == "new", "it can be given back again")
    }

    @Test func aKeepKilledAtAnyStepLeavesTheCopyInOnePlace() throws {
        for steps in 0..<20 {
            let f = try VersionFixture(); defer { f.cleanUp() }
            let data = try f.makeContainer([Self.tape: "own"])
            let disk = DyingDisk(stepsBeforeDeath: steps)
            try? replaced(f, io: disk.io).keep(data, usedBy: 3)
            replaced(f).sweep()
            let kept = replaced(f).stamps().compactMap { replaced(f).data($0) }
            #expect(kept.count == replaced(f).stamps().count, "an empty entry would take one of the ten places")
            #expect((kept + [data]).filter(isOnDisk).map { textOnDisk($0.appendingPathComponent(Self.tape)) } == ["own"])
            if !disk.died { return }
        }
        Issue.record("the work never finished")
    }

    @Test func aCopyIsCurrentOnlyWhileEverythingThatWouldBeCopiedIsTheSame() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let files = [Self.tape: "1+1", "Library/Preferences/p.plist": "p"]
        let changes: [(String, Bool, (URL) throws -> Void)] = [
            ("nothing", true, { _ in }),
            ("a cache", true, { try f.put("c", at: "Library/Caches/c", in: $0) }),
            ("the marker", true, { try f.put("m", at: ContainerCopy.markerName, in: $0) }),
            ("an edit", false, { try f.put("2+2", at: Self.tape, in: $0) }),
            ("a new file", false, { try f.put("n", at: "Documents/new", in: $0) }),
            ("a lost file", false, { try FileManager.default.removeItem(at: $0.appendingPathComponent(Self.tape)) }),
            ("a link in its place", false, {
                try FileManager.default.removeItem(at: $0.appendingPathComponent(Self.tape))
                try FileManager.default.createSymbolicLink(atPath: $0.appendingPathComponent(Self.tape).path, withDestinationPath: "/etc/hosts")
            }),
            ("a lost container", false, { try FileManager.default.removeItem(at: $0) }),
        ]
        for (name, isCurrent, change) in changes {
            let container = try f.makeContainer(files), copy = f.root.appendingPathComponent(UUID().uuidString)
            try ContainerCopy.copy(container, to: copy)
            try change(container)
            #expect(ContainerCopy.isCurrent(copy, of: container) == isCurrent, "\(name)")
        }
    }

    @Test func committingAVersionPrunesReplacedData() throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        let container = try f.makeContainer(["a": "a"])
        for _ in 0..<11 {
            try f.store.replacedData.exchange(try f.store.replacedData.stage(container, for: container), with: container)
        }
        #expect(f.store.replacedData.stamps().count == 11)
        try f.add(0)
        #expect(f.store.replacedData.stamps().count == ReplacedData.keptCount)
    }
}
