// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

private struct Boom: Error {}

private final class Reports: @unchecked Sendable {
    private let lock = NSLock(); private var items: [String] = []
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ChangeLogTests-\(UUID().uuidString)")
    let reports = Reports()
    var store: ChangeLogStore { ChangeLogStore(root: root) }

    func recorder(io: ChangeLogIO = .live) -> ChangeLogRecorder {
        ChangeLogRecorder(store: ChangeLogStore(root: root, io: io),
                          clock: { Date(timeIntervalSince1970: 1_800_000_000) },
                          report: reports.add)
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private let failingIO = ChangeLogIO(
    read: { _ in throw Boom() }, write: { _, _ in throw Boom() },
    remove: { _ in throw Boom() }, list: { _ in throw Boom() })

private final class Gate: @unchecked Sendable {
    private let lock = NSLock(); private var done = 0
    let semaphore = DispatchSemaphore(value: 0)
    var completedWrites: Int { lock.lock(); defer { lock.unlock() }; return done }
    func finishedWrite() { lock.lock(); done += 1; lock.unlock() }
}

private final class TickClock: @unchecked Sendable {
    private let lock = NSLock(); private var t: TimeInterval
    init(_ start: TimeInterval) { t = start }
    func set(_ v: TimeInterval) { lock.lock(); t = v; lock.unlock() }
    func advance(_ d: TimeInterval) { lock.lock(); t += d; lock.unlock() }
    var now: Date { lock.lock(); defer { lock.unlock() }; return Date(timeIntervalSince1970: t) }
}

private func recorder(_ f: Fixture, clock: TickClock) -> ChangeLogRecorder {
    ChangeLogRecorder(store: f.store, clock: { clock.now }, report: f.reports.add)
}

@Suite struct ChangeLogTests {
    @Test func idsSortOldestToNewestAcrossMinutesAndMonths() {
        let f = Fixture(); defer { f.cleanup() }
        let clock = TickClock(1_800_000_000)
        let log = recorder(f, clock: clock)
        var ids: [String] = []
        for step: TimeInterval in [0, 1, 60, 3600, 86_400, 30 * 86_400] { clock.advance(step); ids.append(log.began(prompt: "p")) }
        #expect(ids == ids.sorted())
        #expect(Set(ids).count == ids.count)
    }

    @Test func the201stEntryRemovesNothing() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let clock = TickClock(1_781_000_000)    // June 2026; a day per entry crosses the 32-bit millisecond wrap
        let log = recorder(f, clock: clock)
        for n in 1...201 { clock.advance(86_400); log.picture(log.began(prompt: "p\(n)"), .before, Data([1])) }
        log.closeInterrupted()
        await log.flush()
        let entries = try f.store.entries()
        #expect(entries.map(\.prompt) == (1...201).reversed().map { "p\($0)" })
        #expect(entries.allSatisfy { f.store.picture($0.id, .before) != nil })
    }

    @Test func aClockThatStepsBackStillGivesTheNewestEntryTheLastId() {
        let f = Fixture(); defer { f.cleanup() }
        let clock = TickClock(1_800_000_000)
        let log = recorder(f, clock: clock)
        let first = log.began(prompt: "a")
        clock.set(1_700_000_000)
        let second = log.began(prompt: "b")
        #expect(second > first)
    }

    @Test func slowWritesNeverHoldUpBeganPictureOrEnded() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let gate = Gate()
        let io = ChangeLogIO(
            read: ChangeLogIO.live.read,
            write: { data, url in
                // Released by the test; the timeout only fires if the recorder blocked the caller.
                _ = gate.semaphore.wait(timeout: .now() + 2)
                try ChangeLogIO.live.write(data, url)
                gate.finishedWrite()
            },
            remove: ChangeLogIO.live.remove, list: ChangeLogIO.live.list)
        let log = f.recorder(io: io)
        let id = log.began(prompt: "p")
        log.picture(id, .before, Data([1]))
        log.ended(id, .kept(version: 1))
        #expect(gate.completedWrites == 0)       // all three returned while the first write is still blocked
        for _ in 0..<10 { gate.semaphore.signal() }
        await log.flush()
        #expect(try f.store.entries().first?.outcome == .kept(version: 1))
    }

    @Test func theFirstFinalOutcomeStands() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        let id = log.began(prompt: "p")
        log.ended(id, .cancelled(reason: "stopped"))
        log.ended(id, .failed(reason: "thrown after cancel"))
        await log.flush()
        #expect(try f.store.entries().first?.outcome == .cancelled(reason: "stopped"))
    }

    /// It is one entry however it ends, also when the app dies in the repair.
    @Test(arguments: [ChangeLogOutcome.kept(version: 2), .failed(reason: "no"), .interrupted(compile: "repair")])
    func anAttemptThatWasRepairedIsOneEntryThatSaysSo(outcome: ChangeLogOutcome) async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        log.ended(log.began(prompt: "earlier"), .kept(version: 1))
        let id = log.began(prompt: "p")
        log.neededRepair(id)
        await log.flush()
        #expect(try f.store.entries().first?.outcome == .running)
        if case .interrupted(let compile) = outcome { log.closeInterrupted(compile: compile) } else { log.ended(id, outcome) }
        await log.flush()
        let entries = try f.store.entries()
        #expect(entries.map(\.neededRepair) == [true, nil])
        #expect(entries.first?.outcome == outcome)
    }

    @Test func anAnsweredAttemptKeepsOnlyTheBeforePicture() async {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        let id = log.began(prompt: "p")
        log.picture(id, .before, Data([1])); log.picture(id, .after, Data([2]))
        log.ended(id, .answered)
        log.picture(id, .after, Data([3]))
        await log.flush()
        #expect(f.store.picture(id, .before) != nil && f.store.picture(id, .after) == nil)
    }

    @Test func endedSavesTheCleanedSummaryAndEndTime() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let clock = TickClock(1_800_000_000)
        let log = recorder(f, clock: clock)
        let id = log.began(prompt: "p")
        clock.advance(42)
        log.ended(id, .kept(version: 2), summary: "Made it **blue**.")
        await log.flush()
        let entry = try #require(try f.store.entries().first)
        #expect(entry.summary == "Made it blue.")
        #expect(entry.endedAt == Date(timeIntervalSince1970: 1_800_000_042))
    }

    @Test func aBootCloseDropsTheAfterPictureOfAnOpenEntry() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        let id = log.began(prompt: "p")
        log.picture(id, .before, Data([1])); log.picture(id, .after, Data([2]))
        log.closeInterrupted()
        await log.flush()
        #expect(f.store.picture(id, .before) != nil && f.store.picture(id, .after) == nil)
        #expect(try f.store.entries().first?.outcome == .interrupted(compile: nil))
    }

    @Test func summaryKeepsLoneOperatorsAndSnakeCase() {
        #expect(ChangeLogSummary.clean("Added a * key") == "Added a * key")
        #expect(ChangeLogSummary.clean("Computes 2 * 3 * 4") == "Computes 2 * 3 * 4")
        #expect(ChangeLogSummary.clean("Renamed `tip_total` and tip_total_2") == "Renamed tip_total and tip_total_2")
        #expect(ChangeLogSummary.clean("Formulas 2*3*4, a*b*c and 2 ** 3 ** 2") == "Formulas 2*3*4, a*b*c and 2 ** 3 ** 2")
        #expect(ChangeLogSummary.clean("Made **bold** and *word*.") == "Made bold and word.")
        #expect(ChangeLogSummary.clean("Now _italic_ and ~~gone~~ and ***loud***") == "Now italic and gone and loud")
    }

    @Test func everyWriteFailingNeverBlocksOrThrows() async {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder(io: failingIO)
        let id = log.began(prompt: "make it blue")
        log.picture(id, .before, Data([1]))
        log.picture(id, .after, Data([2]))
        log.ended(id, .kept(version: 2), summary: "Done.")
        log.closeInterrupted()
        await log.flush()
        #expect(!f.reports.all.isEmpty)
        #expect(f.reports.all.allSatisfy { !$0.contains("make it blue") })
    }

    @Test func aFullDiskRemovesNoEntry() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let earlier = f.recorder()
        for n in 1...3 { earlier.picture(earlier.began(prompt: "p\(n)"), .before, Data([1])) }
        await earlier.flush()
        let before = try f.store.entries()
        var io = ChangeLogIO.live
        io.write = { _, _ in throw POSIXError(.ENOSPC) }
        let full = f.recorder(io: io)
        full.ended(full.began(prompt: "one too many"), .failed(reason: "full"))
        full.closeInterrupted()
        await full.flush()
        #expect(try f.store.entries() == before && before.count == 3)
        #expect(before.allSatisfy { f.store.picture($0.id, .before) != nil })
    }

    /// Boot looks for the edit the app died in, and there may be a thousand entries.
    @Test func theNewestEntryIsFoundWithoutReadingTheRest() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        let ids = (1...5).map { log.began(prompt: "p\($0)") }
        await log.flush()
        let reads = ReadCount()
        var io = ChangeLogIO.live
        io.read = { reads.add(); return try ChangeLogIO.live.read($0) }
        let store = ChangeLogStore(root: f.root, io: io)
        #expect(try store.newest()?.id == ids[4] && reads.value == 1)
        try Data("garbled".utf8).write(to: f.root.appendingPathComponent("entries/\(ids[4]).json"))
        #expect(try store.newest()?.id == ids[3], "a damaged one says nothing")
    }

    /// The list shows a thousand entries at once, and a picture only when its entry is opened.
    @Test func listingAThousandEntriesOpensNoPicture() throws {
        let root = URL(fileURLWithPath: "/log"), reads = Reports()
        let names = (0..<1_000).map { String(format: "%04d", $0) }
        let io = ChangeLogIO(
            read: { url in
                reads.add(url.path)
                return Data(#"{"id":"\#(url.deletingPathExtension().lastPathComponent)","prompt":"p","startedAt":"2026-12-16T21:00:00Z","outcome":{"kept":{"version":1}}}"#.utf8)
            },
            write: { _, _ in throw Boom() }, remove: { _ in throw Boom() },
            list: { folder in names.map { folder.appendingPathComponent("\($0).json") } })
        let store = ChangeLogStore(root: root, io: io)
        #expect(try store.entries().map(\.id) == names.reversed())
        #expect(reads.all.sorted() == names.map { root.appendingPathComponent("entries/\($0).json").path }, "each entry once, and nothing else")
    }

    private final class ReadCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    @Test func entriesComeBackNewestFirstInCallOrder() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        let ids = (1...5).map { log.began(prompt: "p\($0)") }   // same clock tick: order comes from the sequence
        await log.flush()
        #expect(try f.store.entries().map(\.prompt) == ["p5", "p4", "p3", "p2", "p1"])
        #expect(ids == ids.sorted())
    }

    @Test func aDamagedFileLosesOnlyItsEntry() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        let a = log.began(prompt: "a"); let b = log.began(prompt: "b"); _ = log.began(prompt: "c")
        await log.flush()
        try Data("{not json".utf8).write(to: f.root.appendingPathComponent("entries/\(b).json"))
        #expect(try f.store.entries().map(\.prompt) == ["c", "a"])
        _ = a
    }

    @Test func anOpenEntryClosesAsInterruptedNamingTheCompile() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        let done = log.began(prompt: "done"); log.ended(done, .answered, summary: "Nothing to change.")
        _ = log.began(prompt: "open")
        log.closeInterrupted(compile: "edit")
        await log.flush()
        let byPrompt = Dictionary(uniqueKeysWithValues: try f.store.entries().map { ($0.prompt, $0) })
        #expect(byPrompt["open"]?.outcome == .interrupted(compile: "edit"))
        #expect(byPrompt["done"]?.outcome == .answered)
    }

    @Test func failedAndCancelledKeepOnlyTheBeforePicture() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        let failed = log.began(prompt: "f"), cancelled = log.began(prompt: "c"), kept = log.began(prompt: "k")
        for id in [failed, cancelled, kept] { log.picture(id, .before, Data([1])); log.picture(id, .after, Data([2])) }
        log.ended(failed, .failed(reason: "build failed"))
        log.ended(cancelled, .cancelled(reason: "stopped"))
        log.ended(kept, .kept(version: 3))
        log.picture(failed, .after, Data([9]))               // late picture after the end is refused too
        await log.flush()
        let store = f.store
        #expect(store.picture(failed, .before) != nil && store.picture(failed, .after) == nil)
        #expect(store.picture(cancelled, .before) != nil && store.picture(cancelled, .after) == nil)
        #expect(store.picture(kept, .after) == Data([2]))
        #expect(try store.entries().first { $0.id == failed }?.outcome == .failed(reason: "build failed"))
    }

    @Test func summaryIsPlainTextAndCut() {
        let raw = "## Done\n- Made the **keys** blue, see [docs](http://x.y) and `Color.blue`.\n```swift\nlet a = 1\n```"
        #expect(ChangeLogSummary.clean(raw) == "Done Made the keys blue, see docs and Color.blue. let a = 1")
        let long = ChangeLogSummary.clean(String(repeating: "word ", count: 200))
        #expect(long.count == ChangeLogSummary.limit && long.hasSuffix("…"))
        #expect(ChangeLogSummary.clean("Short.") == "Short.")
    }
}

@Suite struct ChangeLogAttachmentsTests {
    /// An entry as 0.3 wrote it: none of the new fields.
    @Test func a03EntryStillDecodes() throws {
        let json = #"{"id":"1","prompt":"p","startedAt":0,"outcome":{"running":{}}}"#
        let entry = try JSONDecoder().decode(ChangeLogEntry.self, from: Data(json.utf8))
        #expect(entry.attachments == nil && entry.questions == nil)
    }

    @Test func attachmentsAndAnsweredQuestionsSurviveTheDisk() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        let id = log.began(prompt: "use my logo", attachments: ["logo.png"])
        let asked = [ChangeLogQuestion(question: "Which colour?", answer: "Blue", youDecided: false),
                     ChangeLogQuestion(question: "Which size?", answer: nil, youDecided: true)]
        log.asked(id, asked)
        await log.flush()
        let entry = try #require(try f.store.entries().first)
        #expect(entry.attachments == ["logo.png"])
        #expect(entry.questions == asked)
    }

    @Test func anEditWithNoAttachmentsRecordsNone() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let log = f.recorder()
        log.began(prompt: "plain")
        await log.flush()
        let entry = try #require(try f.store.entries().first)
        #expect(entry.attachments == nil && entry.questions == nil)
    }
}
