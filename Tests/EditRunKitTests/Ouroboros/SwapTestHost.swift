// SPDX-License-Identifier: Apache-2.0
import Testing
import Foundation
@testable import EditRunKit

/// A clock that moves only when a test says so.
@MainActor
final class DeadlineClock {
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    private var last = 0

    func wait() async {
        last += 1
        let id = last
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { waiting[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume() }
        }
    }

    func tick() {
        let all = waiting.values
        waiting = [:]
        all.forEach { $0.resume() }
    }
}

/// The interrupted prompt as it is on disk.
final class KeptPrompt: @unchecked Sendable { var text: String? }

extension SwapLaunchEvent {
    /// It left a crash report.
    static let crashed = SwapLaunchEvent.ended(reason: "crashed", hasCrashReport: true)
    /// iOS ended it, so there is none.
    static let killed = SwapLaunchEvent.ended(reason: "killed")
}

/// A fault a test turns on and off.
final class Switch: @unchecked Sendable { var isOn: Bool; init(_ isOn: Bool) { self.isOn = isOn } }

/// A calculator on disk, a session and a fake screen and launcher that record every call in order. Version 0, "old", is
/// saved and installed; edits build "new".
@MainActor
final class SwapTestHost {
    struct Boom: Error {}
    enum Guest: Sendable { case draws, crashes, isKilled, hangs, failsToStart, diesInTheCheck, drawsThenWaits }

    static let builds = ["old": 10, "one": 11, "two": 12, "new": 14, "original": 15, "rebuilt": 20]

    let files: CalculatorFixture
    private(set) var disk: CalculatorDisk
    var session = EditSession()
    var log: [String] = []
    /// What each launch does, by attempt; a launch with no entry draws.
    var guests: [Int: Guest] = [:]
    var pictures: [Data?] = [Data("picture".utf8)]
    var coverCommits = true
    var rebuildFails = false, stops = true
    var isActive = true { didSet { if oldValue, !isActive { timesLeft += 1 } } }
    var timesLeft = 0
    var canCover = true
    /// The last process ended while the app was away.
    var endedAway = false
    /// A warm-up compile is running.
    var isCompiling = false
    /// The fallback build never finishes while this is true.
    var rebuildHangs = false
    /// Runs as an attempt's guest is launched, before it does anything. Capture the host unowned, or its files stay.
    var whileLaunching: (Int) -> Void = { _ in }
    /// Runs as the picture is taken, to slip an event in mid-swap.
    var whileCapturing: () -> Void = {}
    /// The tape as each launch found it.
    private(set) var tapes: [String?] = []
    var offered: [String] = []
    /// What the journal was about each time a prompt was offered.
    private(set) var journalsWhenOffered: [EditJournal.Kind?] = []
    let kept = KeptPrompt()
    /// How often a swap has started, for the gate's clock.
    var starts = 0
    var screens: [SwapCover.Screen] = []
    var events: [Int: @MainActor (SwapLaunchEvent) -> Void] = [:]
    private(set) var driver: SwapDriver<String>!

    /// Versions 0 to 2 are the builds "old", "one" and "two". The last is installed.
    init(versions: Int = 1, prepare: ((VersionFixture, Int) throws -> Void)? = nil) throws {
        files = try CalculatorFixture()
        try files.withVersions(versions, prepare: prepare)
        disk = files.disk()
        start()
    }

    deinit { files.cleanUp() }

    private var process = 0
    /// The app goes down, whatever it is doing, and is opened again.
    func restart(away: Bool = false) { endedAway = away; start() }

    /// A new process over the same files.
    func start(storeIO: VersionStoreIO = .live, journalIO: EditJournalIO = .live) {
        disk = files.disk(storeIO: storeIO, journalIO: journalIO)
        session = EditSession()
        events = [:]
        process += 1
        driver = SwapDriver(dependencies: dependencies, disk: disk) { [unowned self] in self.apply($0) }
    }

    var installed: String? { files.installedBuild().flatMap { build in Self.builds.first { $0.value == build }?.key } }
    var current: Int? { files.store.current(installedBuild: nil) }
    func installBuild(_ name: String) throws { try files.install(Self.builds[name]!) }
    /// The last good version's app is lost, so once a new build is installed there is no copy of it.
    func loseStoredApp() throws { try Data("rotten".utf8).write(to: files.files.app(0).appendingPathComponent("Calc")) }
    /// The version's own copy of the data.
    func giveOwnData(_ tape: String, to version: Int) throws {
        try files.files.put(tape, at: "Documents/tape.json", in: files.files.entry(version).appendingPathComponent("data"))
    }
    var launches: [String] { log.filter { $0.hasPrefix("launch") } }
    var hasCandidate: Bool { isOnDisk(files.files.candidate) }

    /// Nothing on disk disagrees with the last good version.
    func expectAgreement(_ location: SourceLocation = #_sourceLocation) throws {
        let current = try #require(self.current)
        #expect(files.installedBinary() == files.storedBinary(current), sourceLocation: location)
        #expect(try files.store.sourceChanged(since: .version(current)) == false, sourceLocation: location)
        #expect(phase == nil && !files.isJournalOnDisk, sourceLocation: location)
    }

    func apply(_ event: EditSession.Event) -> [EditSession.Effect] {
        let step = session.applying(event), old = session
        session = step.session
        switch EditLifecycle.interruptedPromptChange(from: old, to: session) {
        case .save(let prompt): kept.text = prompt
        case .clear: kept.text = nil
        case nil: break
        }
        return step.effects
    }

    var phase: EditJournal.Phase? { disk.journal.read()?.phase }
    func source() throws -> String { try files.source() }

    private var dependencies: SwapDependencies<String> {
        let mine = process
        var dependencies = SwapDependencies<String>(
            waitUntilActive: { [unowned self] in while !isActive { await Task.yield() } },
            isActive: { [unowned self] in isActive }, timesLeft: { [unowned self] in timesLeft },
            canCover: { [unowned self] in canCover },
            isEditing: { [unowned self] in session.isBusy },
            swapStarting: { [unowned self] in starts += 1 },
            capture: { [unowned self] in
                log.append("capture"); whileCapturing()
                return pictures.count > 1 ? pictures.removeFirst() : pictures[0]
            },
            show: { [unowned self] in screens.append($0) },
            commitCover: { [unowned self] picture in
                log.append("cover"); screens.append(.opaque(picture)); return coverCommits
            },
            app: { [files] in (try? files.files.makeApp(build: Self.builds[$0]!)) ?? files.documents },
            rebuildFromSource: { [unowned self] in
                log.append("rebuild")
                while rebuildHangs { await Task.yield() }
                if rebuildFails { throw Boom() }
                return "rebuilt"
            },
            offerPrompt: { [unowned self] in
                offered.append($0); kept.text = $0; journalsWhenOffered.append(disk.journal.read()?.kind)
            },
            rebuildLimit: .seconds(60),
            launch: { [unowned self] target, attempt, onEvent in
                events[attempt] = onEvent
                if case .build(let build, let beforeInstall) = target {
                    do { try beforeInstall(); try installBuild(build) } catch { return onEvent(.ended(reason: "install failed: \(error)")) }
                }
                log.append("launch \(installed ?? "nothing")(\(phase.map(\.rawValue) ?? "none"))")
                tapes.append(try? files.tape())
                whileLaunching(attempt)
                let guest = guests[attempt] ?? .draws
                if guest == .failsToStart { return onEvent(.ended(reason: "couldn't be signed")) }
                onEvent(.started)
                switch guest {
                case .draws: onEvent(.drawn)
                case .crashes: onEvent(.crashed)
                case .isKilled: onEvent(.killed)
                case .diesInTheCheck: onEvent(.drawn); onEvent(.crashed)
                case .hangs, .drawsThenWaits, .failsToStart: break
                }
            },
            stop: { [unowned self] _ in log.append("stop"); return stops },
            now: { [unowned self] in date },
            // Nothing waits in real time: a deadline's ticks pass at once, or when a test lets them.
            sleep: { [weak self] duration in
                await Task.yield()
                // A test can end with a deadline still running.
                guard let clock = await self?.clock else { try await Task.sleep(for: .seconds(3600)); return }
                if await duration == SwapDriver<String>.deadlineTick, await self?.ticksRun != true { await clock.wait() }
                if await self?.process != mine { try await Task.sleep(for: .seconds(3600)) }   // it is gone, and counts nothing
            })
        dependencies.endedAway = endedAway
        dependencies.isCompiling = { [unowned self] in isCompiling }
        dependencies.changeKept = { [unowned self] in kept.text = nil }
        return dependencies
    }
    /// Start and draw deadlines run out. A check always ends, unless `checksRun` is false.
    var deadlinesRun = false
    var checksRun = true
    private var ticksRun: Bool { deadlinesRun || checksRun && driver.state.isChecking }
    private let clock = DeadlineClock()
    /// Lets time pass, one tick of a deadline at a time.
    func pass(_ duration: Duration) async {
        for _ in 0..<Int(duration / SwapDriver<String>.deadlineTick) { await idle(); clock.tick() }
        await idle()
    }
    var date = Date(timeIntervalSince1970: 1_000)
    /// Lets whatever can run, run.
    func idle() async { for _ in 0..<300 { await Task.yield() } }

    /// Leaves the disk as a death during a new version's check does, and starts a new process.
    func dieInTheCheck(logEntryID: String? = nil, _ damage: () throws -> Void = {}) throws {
        try disk.journal.begin(prompt: "add a tip key", logEntryID: logEntryID)
        try files.setSource("// new\n")
        try disk.recordSwap(to: files.files.makeApp(build: Self.builds["new"]!), summary: "")
        try disk.saveDataBeforeFirstLaunch()
        try installBuild("new")
        try disk.journal.markProving()
        try damage()
        start()
    }

    /// Waits until the driver has nothing left to do. A test that sends it an event must, or it works on without a host.
    func settle() async {
        await idle()
        await wait { driver.isSettled }
        await idle()
    }

    // MARK: Waiting, with a limit

    /// How long anything here may take: real time, because the disk work is real, and turns on the main actor, which every
    /// suite shares. Only a test that fails waits it out.
    private static let patience = (time: Duration.seconds(10), turns: 20_000)
    /// A host whose driver is stuck. It has to outlive its test, because the driver's work runs on.
    private static var stuck: [SwapTestHost] = []

    /// Waits for what the driver gets to by itself, so that a broken rule fails a test instead of hanging the run.
    @discardableResult
    func wait(_ location: SourceLocation = #_sourceLocation, until isDone: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + Self.patience.time
        var turns = 0
        while !isDone() {
            turns += 1
            guard turns < Self.patience.turns || ContinuousClock.now < end else {
                Self.stuck.append(self)
                Issue.record("it never happened; the log ends \(log.suffix(4)), on \(driver.state.screen)", sourceLocation: location)
                return false
            }
            await Task.yield()
        }
        return true
    }

    /// What `task` returns; nil, and a failed test, if it never does.
    func value<T: Sendable>(of task: Task<T, Never>, _ location: SourceLocation = #_sourceLocation) async -> T? {
        var value: T?
        Task { value = await task.value }
        await wait(location) { value != nil }
        return value
    }

    func swap(to build: String, edit: EditSession.EditID, summary: String = "", _ location: SourceLocation = #_sourceLocation) async -> SwapResult {
        await value(of: Task { await driver.swap(to: build, edit: edit, summary: summary) }, location) ?? .cancelled
    }

    func go(to number: Int, picture: Data? = nil, _ location: SourceLocation = #_sourceLocation) async -> SwapResult {
        await value(of: Task { await driver.go(to: number, picture: picture) }, location) ?? .cancelled
    }

    @discardableResult
    func open(_ location: SourceLocation = #_sourceLocation) async -> Bool {
        await value(of: Task { await driver.open() }, location) ?? false
    }

    @discardableResult
    func openAnyway(_ location: SourceLocation = #_sourceLocation) async -> Bool {
        await value(of: Task { await driver.openAnyway() }, location) ?? false
    }

    /// Opens the installed version and runs an edit up to `readyToSwap`, with its source changed.
    func readyToSwap() async throws -> EditSession.EditID {
        #expect(await open())
        _ = apply(.submit("add a tip key"))
        try disk.journal.begin(prompt: "add a tip key")
        try files.setSource("// new\n")
        _ = apply(.agentEnded(session.editID, .succeeded(launched: false), sourceChanged: true))
        #expect(session.phase == .readyToSwap)
        log = []; screens = []
        return session.editID
    }

    // MARK: A reset

    static let seedText = "the original"
    /// The calculator the app ships with. None of the versions here is made from it.
    func seed() throws -> CalculatorSeed { try files.files.seed(Self.seedText) }

    /// What the owner does for `.reset`, up to `readyToSwap`.
    func resetReadyToSwap() async throws -> EditSession.EditID {
        #expect(await open())
        let effects = apply(.reset), id = session.editID
        #expect(effects == [.beginReset(id)])
        #expect(try await driver.beginReset(id, to: seed()))
        _ = apply(.agentEnded(id, .succeeded(launched: false), sourceChanged: true))
        #expect(session.phase == .readyToSwap)
        log = []; screens = []
        return id
    }

    func swapToOriginal(_ id: EditSession.EditID, _ location: SourceLocation = #_sourceLocation) async -> SwapResult {
        await value(of: Task { await driver.swap(to: "original", edit: id, isOriginal: true) }, location) ?? .cancelled
    }
}
