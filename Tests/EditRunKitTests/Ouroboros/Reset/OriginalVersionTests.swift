// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// Which saved version is the calculator the app ships with. Nil means it has to be built.
@Suite struct OriginalVersionTests {
    private func withStore(_ body: (VersionFixture) throws -> Void) throws {
        let f = try VersionFixture(); defer { f.cleanUp() }
        try body(f)
    }

    @Test func aFreshInstallHasItAsVersionZero() throws {
        try withStore { f in
            for n in 0...2 { try f.add(n) }
            #expect(f.store.original(matching: try f.seed("source 0")) == 0)
        }
    }

    /// The first version of the app kept no versions, so its calculator was adopted as version 0, with whatever had been done to it.
    @Test(arguments: [false, true])
    func anAdoptedCalculatorIsItOnlyWithoutAddedKeys(hasAddedKeys: Bool) throws {
        try withStore { f in
            try f.setSource(hasAddedKeys ? "source 0 and a tip key" : "source 0")
            try f.store.saveCandidate(VersionDraft(prompt: "", summary: "", date: .distantPast, parent: nil, app: f.makeApp(build: 0), isAdopted: true))
            try f.store.promote(as: 0)
            #expect(f.store.original(matching: try f.seed("source 0")) == (hasAddedKeys ? nil : 0))
        }
    }

    @Test func aFileMoreOrLessIsNotIt() throws {
        try withStore { f in
            let seed = try f.seed("source 0")
            _ = try f.projects.addFile(f.project.id, name: "Tip.swift", contents: "")
            try f.add(0)
            #expect(f.store.original(matching: seed) == nil)
            #expect(f.store.original(matching: try f.seed("source 0")) == 0)
            #expect(f.store.original(matching: CalculatorSeed(files: [])) == nil)
        }
    }

    @Test(arguments: ["app", "source"])
    func aDamagedVersionZeroIsNotIt(part: String) throws {
        try withStore { f in
            try f.add(0)
            try f.add(1)
            if part == "app" { try f.spoilApp(of: 0) } else { try FileManager.default.removeItem(at: f.entry(0).appendingPathComponent("source/App.swift")) }
            #expect(f.store.original(matching: try f.seed("source 0")) == nil)
        }
    }

    /// An edit that happens to end at the same text is still that edit in the history.
    @Test func onlyVersionZeroOrOneBuiltAsTheOriginalCounts() throws {
        try withStore { f in
            try f.add(0)
            try f.add(1, source: "the original")
            let seed = try f.seed("the original")
            #expect(f.store.original(matching: seed) == nil)
            try f.add(2, source: "the original", isOriginal: true)
            try f.add(3)
            #expect(f.store.original(matching: seed) == 2, "built once")
            #expect(f.store.original(matching: try f.seed("a newer original")) == nil, "the app ships with another one now")
            try f.spoilApp(of: 2)
            #expect(f.store.original(matching: seed) == nil)
        }
    }

    /// Otherwise the button would be offered on the original itself.
    @Test func ofTwoThatMatchTheRunningOneIsMeant() throws {
        try withStore { f in
            try f.add(0)
            try f.add(1)
            try f.add(2, source: "source 0", isOriginal: true)
            let seed = try f.seed("source 0")
            #expect(f.store.original(matching: seed) == 2)
            try f.store.setCurrent(0)
            #expect(f.store.original(matching: seed) == 0)
            try f.store.setCurrent(1)
            #expect(f.store.original(matching: seed) == 2, "else the newest")
        }
    }

    /// The history can be long, and most versions can't be it.
    @Test func lookingForItHashesOneApp() throws {
        try withStore { f in
            try f.add(0)
            try f.cloneVersionZero(upTo: 50)
            let hashes = HashLog()
            #expect(f.reopened(io: hashes.io).original(matching: try f.seed("source 0")) == 0)
            #expect(hashes.takeVersions() == [0])
        }
    }

    @Test func itIsCalledTheOriginalCalculator() throws {
        try withStore { f in
            try f.add(0)
            try f.setSource("the original")
            try f.store.saveCandidate(VersionDraft(prompt: "", summary: "", date: .distantPast, parent: 0, app: f.makeApp(build: 1), isOriginal: true))
            try f.store.promote(as: 1)
            #expect(f.store.listed().map(\.request) == ["prompt 0", "Original calculator"])
        }
    }

    // MARK: When it is offered

    @Test func itIsOfferedOnlyWhenItCanBeDoneAndChangesSomething() {
        func offers(_ phase: EditSession.Phase = .idle, _ activity: SwapCover.Activity? = nil, pending: Bool = false, exposed: Bool = false, current: Int? = 3, original: Int? = 0) -> Bool {
            ResetRule.isOffered(phase: phase, activity: activity, isRecoveryPending: pending, isExposed: exposed, current: current, original: original)
        }
        #expect(offers() && offers(original: nil) && offers(.failed(.interrupted)))
        #expect(!offers(current: 0), "it is running already")
        #expect(!offers(current: nil), "nothing is")
        #expect(!offers(.building) && !offers(.readyToSwap) && !offers(nil ?? .proving))
        #expect(!offers(.idle, .checking) && !offers(.idle, .switching))
        #expect(!offers(pending: true))
        #expect(!offers(exposed: true) && !offers(exposed: true, original: nil), "the original would be refused too")
    }

    // MARK: The bundled files

    @Test func theSeedIsTheSwiftFilesOfItsFolder() throws {
        try withStore { f in
            let folder = f.root.appendingPathComponent("Seed")
            for (name, text) in [("B.swift", "b"), ("A.swift", "a"), ("notes.txt", "n")] { try f.put(text, at: name, in: folder) }
            #expect(try CalculatorSeed(folder: folder) == CalculatorSeed(files: [.init(name: "A.swift", contents: "a"), .init(name: "B.swift", contents: "b")]))
            #expect(throws: (any Error).self) { try CalculatorSeed(folder: f.root.appendingPathComponent("nowhere")) }
        }
    }
}
