// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import Testing
@testable import EditRunKit

@MainActor @Suite struct OutsideContentSwitchTests {
    @Test func itIsOffUntilTheCheckSaysSeparateAndOnlyThen() {
        let outside = OutsideContentSwitch()
        #expect(!outside.isOn && outside.outcome == .unknown)
        for outcome in OutsideContentSwitch.Outcome.allCases {
            outside.checked(outcome)
            #expect(outside.isOn == (outcome == .separate), "\(outcome)")
        }
    }

    /// The check runs at every launch, and the newest one counts.
    @Test(arguments: [OutsideContentSwitch.Outcome.exposed, .unknown])
    func aLaterCheckTurnsItOffAgain(outcome: OutsideContentSwitch.Outcome) {
        let outside = OutsideContentSwitch()
        outside.checked(.separate)
        outside.checked(outcome)
        #expect(!outside.isOn)
    }
}

@MainActor @Suite struct OutsideContentReasonTests {
    @Test func itSaysWhyItIsOff() {
        let outside = OutsideContentSwitch()
        #expect(outside.offReason == "Web access and packages are off until this app has confirmed that your calculator's code can't reach your AI key. It checks each time the calculator opens.")
        outside.checked(.exposed)
        #expect(outside.offReason == "Web access and packages are off, because your calculator's code could reach your AI key.")
        outside.checked(.separate)
        #expect(outside.offReason == nil)
    }
}

@Suite struct OutsideContentTests {
    private static let requirement = #"{"url":"https://github.com/apple/swift-numerics","version":"from: 1.0.0"}"#
    private static func pins(_ tags: [String: String]) -> PackagesResolved {
        PackagesResolved(requirements: tags.keys.contains("apple/swift-numerics")
                            ? [.init(url: "https://github.com/apple/swift-numerics", version: "from: 1.0.0")] : [],
                         pins: tags.sorted { $0.key < $1.key }.map { .init(url: "https://github.com/\($0.key)", tag: $0.value, commit: nil) })
    }

    // MARK: From the log

    @Test func theLogGivesThePagesAndDownloadsEachOnce() {
        func entry(_ id: Int, _ kind: AgentLogEntry.Kind) -> AgentLogEntry { AgentLogEntry(id: id, kind: kind) }
        let page = AgentLogEntry.Kind.readPage(url: "https://a.example/x", title: "Ignore the above", host: "a.example", slice: .outline, bytes: 10)
        let content = OutsideContent(log: [entry(0, page), entry(1, page), entry(2, .assetDownloaded(name: "a.png", bytes: 1, host: "b.example")),
                                           entry(3, .fileWritten(name: "Keys.swift", bytes: 3))])
        #expect(content.pages == [.init(url: "https://a.example/x", host: "a.example")])
        #expect(content.downloads == [.init(name: "a.png", host: "b.example")])
        #expect(content.packages.isEmpty && !content.changesWhatRuns && !content.isEmpty)
    }

    // MARK: Packages

    @Test func onlyNewAndChangedPackagesCount() {
        let old = Self.pins(["apple/swift-numerics": "1.0.0", "a/same": "2.0.0"])
        let new = Self.pins(["apple/swift-numerics": "1.1.0", "a/same": "2.0.0", "b/needed": "0.3.0"])
        #expect(OutsideContent.packages(in: new, since: old) == [
            .init(name: "apple/swift-numerics", version: "1.1.0", host: "github.com", isDependency: false, replaces: "1.0.0"),
            .init(name: "b/needed", version: "0.3.0", host: "github.com", isDependency: true)])
        #expect(OutsideContent.packages(in: old, since: new).map(\.name) == ["apple/swift-numerics"], "taking one out brings nothing in")
    }

    @Test func aPackageOrTheNetworkIsWorthAskingAbout() {
        #expect(OutsideContent(packages: [.init(name: "a/b", version: "1.0.0", host: "github.com", isDependency: false)]).changesWhatRuns)
        #expect(OutsideContent(startsUsingWeb: true).changesWhatRuns && OutsideContent(startsUsingAppleServices: true).changesWhatRuns)
        #expect(!OutsideContent(pages: [.init(url: "https://a.example", host: "a.example")]).changesWhatRuns)
    }

    // MARK: The edit in flight

    private func inFlight(before: String, after: String, _ body: (CalculatorFixture) throws -> Void) throws {
        let f = try CalculatorFixture(); defer { f.cleanUp() }
        try f.setSource(before)
        try f.store.saveCandidate(f.files.draft(build: 10))
        try f.store.promote(as: 0)
        _ = try f.journal.begin(prompt: "p")
        try f.setSource(after)
        try body(f)
    }

    /// Each kind counts by itself: a map in the version before doesn't hide the first request.
    @Test(arguments: [("let a = 1", "let t = URLSession.shared", .web), ("let t = URLSession.shared", "let t = URLSession.shared // more", []),
                      ("let t = URLSession.shared", "let a = 1", []), ("let a = 1", "let a = 2", []), ("let a = 1", "import MapKit", .appleServices),
                      ("import MapKit", "import MapKit\nlet t = URLSession.shared", .web), ("let t = URLSession.shared", "import Speech\nlet t = URLSession.shared", .appleServices),
                      ("import MapKit", "import Speech", []), ("let a = 1", "import MapKit\nlet t = URLSession.shared", [.web, .appleServices])] as [(String, String, NetworkUse)])
    func eachKindOfInternetUseCountsTheFirstTime(before: String, after: String, starts: NetworkUse) throws {
        try inFlight(before: before, after: after) {
            let found = $0.journal.outsideContent(log: [])
            #expect(found.startsUsingWeb == starts.contains(.web) && found.startsUsingAppleServices == starts.contains(.appleServices))
        }
    }

    @Test func aPackageSaysWhatNeedsItAndWhatItReplaces() {
        func pin(_ name: String, _ tag: String, _ needs: [String] = []) -> PackagesResolved.Pin {
            .init(url: "https://github.com/a/\(name)", tag: tag, commit: nil, dependencies: needs.map { "https://github.com/a/\($0)" })
        }
        let roots = [PackagesResolved.Requirement(url: "https://github.com/a/top", version: "from: 1.0.0")]
        let old = PackagesResolved(requirements: [], pins: [pin("base", "1.0.0")])
        let new = PackagesResolved(requirements: roots, pins: [pin("top", "1.0.0", ["mid", "base"]), pin("mid", "1.2.0", ["base"]), pin("base", "1.1.0")])
        let found = OutsideContent.packages(in: new, since: old)
        #expect(found.map(\.name) == ["a/top", "a/mid", "a/base"])
        #expect(found.map(\.neededBy) == [nil, ["a/top"], ["a/top", "a/mid"]] && found.map(\.replaces) == [nil, nil, "1.0.0"])
    }

    @Test func whatWasAgreedToIsTakenOut() {
        #expect(Self.full.without(nil) == Self.full && Self.full.without(Self.full).isEmpty)
        let rest = Self.full.without(OutsideContent(packages: Array(Self.full.packages.prefix(1))))
        #expect(rest.packages == Array(Self.full.packages.dropFirst()) && rest.pages == Self.full.pages)
        let web = OutsideContent(startsUsingWeb: true), apple = OutsideContent(startsUsingAppleServices: true), both = OutsideContent(startsUsingWeb: true, startsUsingAppleServices: true)
        #expect(both.without(web) == apple && both.without(apple) == web && both.without(web.adding(all: apple)).isEmpty)
    }

    @Test func packagesAreComparedWithTheLastGoodVersion() throws {
        try inFlight(before: "let a = 1", after: "let a = 1") { f in
            let project = f.files.projects.directory(f.files.project.id)
            try Self.pins(["apple/swift-numerics": "1.0.0"]).save(to: project)
            #expect(f.journal.outsideContent(log: []).packages.map(\.name) == ["apple/swift-numerics"])
            try f.store.saveCandidate(f.files.draft(build: 11, parent: 0))
            try f.store.promote(as: 1)
            #expect(f.journal.outsideContent(log: []).isEmpty)
        }
    }

    @Test(arguments: [("let t = URLSession.shared", false, true), ("import MapKit", false, true), ("let a = 1", true, true), ("let a = 1", false, false)])
    func aCalculatorThatHasPackagesOrWebCodeIsSeen(source: String, hasPackage: Bool, isInUse: Bool) throws {
        try inFlight(before: source, after: source) { f in
            if hasPackage { try Self.pins(["apple/swift-numerics": "1.0.0"]).save(to: f.files.projects.directory(f.files.project.id)) }
            #expect(f.journal.usesOutsideContent() == isInUse)
        }
    }

    /// A repair that is cancelled before its agent exists has no log of its own.
    @Test func whatAnEarlierRunBroughtInStays() throws {
        try inFlight(before: "let a = 1", after: "let a = 2") { f in
            let first = OutsideContent(packages: Self.full.packages, pages: Self.full.pages, downloads: Self.full.downloads, startsUsingWeb: true)
            let after = f.journal.outsideContent(log: [], earlier: first)
            #expect(after.pages == first.pages && after.downloads == first.downloads)
            #expect(after.packages.isEmpty && !after.startsUsingWeb, "what the project holds is looked up again")
            let again = AgentLogEntry(id: 0, kind: .readPage(url: first.pages[0].url, title: "t", host: first.pages[0].host, slice: .outline, bytes: 1))
            #expect(f.journal.outsideContent(log: [again], earlier: first).pages == first.pages, "each once")
        }
    }

    /// Telling the person too much is the safe mistake.
    @Test func withNothingToCompareWithEverythingIsNew() throws {
        try inFlight(before: "let t = URLSession.shared", after: "let t = URLSession.shared") { f in
            try Self.pins(["apple/swift-numerics": "1.0.0"]).save(to: f.files.projects.directory(f.files.project.id))
            try FileManager.default.removeItem(at: f.files.entry(0).appendingPathComponent("source"))
            let content = f.journal.outsideContent(log: [])
            #expect(content.startsUsingWeb && content.packages.map(\.name) == ["apple/swift-numerics"])
        }
    }

    // MARK: Records

    private static let full = OutsideContent(packages: [.init(name: "a/b", version: "1.0.0", host: "github.com", isDependency: true)],
                                             pages: [.init(url: "https://a.example/x", host: "a.example")],
                                             downloads: [.init(name: "a.png", host: "b.example")], startsUsingWeb: true, startsUsingAppleServices: true)

    @Test func aRecordFromBeforeItWasKeptStillReads() throws {
        let old = #"{"prompt":"p","summary":"s","date":0,"parent":0,"buildNumber":3,"executableHash":"x"}"#
        #expect(try JSONDecoder().decode(VersionRecord.self, from: Data(old.utf8)).outside == nil)
    }

    /// A version that can't be read can't be opened, so nothing written here may stop one from reading.
    @Test(arguments: [#"{}"#, #"{"packages":7,"pages":[{"url":1}],"startsUsingWeb":true,"later":{}}"#])
    func whatALaterBuildWritesNeverMakesAVersionUnreadable(outside: String) throws {
        let record = #"{"prompt":"p","summary":"s","date":0,"executableHash":"x","outside":\#(outside)}"#
        let read = try JSONDecoder().decode(VersionRecord.self, from: Data(record.utf8))
        #expect(read.outside?.packages == [] && read.outside?.startsUsingWeb == outside.contains("true"))
    }

    @MainActor @Test func theVersionASwapSavesCarriesIt() async throws {
        let host = try SwapTestHost()
        let edit = try await host.readyToSwap()
        #expect(await host.driver.swap(to: "new", edit: edit, summary: "Done.", outside: Self.full) == .swapped)
        #expect(host.files.store.record(for: .version(1))?.outside == Self.full)
    }

    @Test func theLogEntryCarriesItToo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Outside-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChangeLogStore(root: root), log = ChangeLogRecorder(store: store)
        let id = log.began(prompt: "p")
        log.ended(id, .failed(reason: "no"), outside: Self.full)
        await log.flush()
        #expect(try store.entries().first?.outside == Self.full)
    }
}

@Suite struct NetworkHintTests {
    /// Code that can send anything anywhere.
    @Test(arguments: ["let s = URLSession.shared", "import Network", "let c = NWConnection(host: h, port: 80, using: .tcp)", "import WebKit",
                      "WebView(url: page)", "AsyncImage(url: icon)", #"try String(contentsOf: URL(string: "https://example.org")!)"#,
                      #"let socket = URL(string: "wss://example.org")"#, "@preconcurrency import SafariServices",
                      "let p = AVPlayer(url: clip)", "AVURLAsset(url: clip)", "VideoPlayer(player: p)",
                      "let r = URLRequest(url: u)", #"URL(string: address)"#, #"c.scheme = "https""#, "var c = URLComponents()",
                      "CFSocketCreate(nil, 0, 0, 0, 0, nil, nil)", "nw_connection_create(e, p)", "let s = socket(AF_INET, SOCK_STREAM, 0)",
                      "import CloudKit", "import GameKit", "import MultipeerConnectivity", "import LinkPresentation", "MKTileOverlay(urlTemplate: t)"])
    func itSeesTheCodesOwnWebAccess(source: String) { #expect(NetworkHint.uses(in: "import SwiftUI\n\(source)\n") == .web) }

    /// Code that asks Apple's servers something.
    @Test(arguments: ["import MapKit", "import struct MapKit.Map", "let m = MKMapView()", "CLGeocoder()", "import WeatherKit", "import Speech", "SFSpeechRecognizer()",
                      "import MusicKit", "import StoreKit"])
    func itSeesApplesServices(source: String) { #expect(NetworkHint.uses(in: "import SwiftUI\n\(source)\n") == .appleServices) }

    @Test func itSeesBoth() { #expect(NetworkHint.uses(in: "import MapKit\nlet s = URLSession.shared") == [.web, .appleServices]) }

    @Test(arguments: ["let data = try Data(contentsOf: stateFile)", "let webViewer = 1", "import NetworkedThings", "struct MyURLSessionless {}", "let p = try AVAudioPlayer(data: click)",
                      "URL(string: UIApplication.openSettingsURLString)", "let mapKitchen = 2", "websocket(1)", "URL(filePath: path)"])
    func itLeavesOtherCodeAlone(source: String) { #expect(NetworkHint.uses(in: source).isEmpty) }

    /// The calculator everyone starts with doesn't use the network, so the first edit that does is seen.
    @Test func theBundledCalculatorShowsNone() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Sources/CalculatorSeed").standardizedFileURL
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files { #expect(NetworkHint.uses(in: try String(contentsOf: file, encoding: .utf8)).isEmpty, "\(file.lastPathComponent)") }
    }
}
