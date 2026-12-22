// SPDX-License-Identifier: Apache-2.0
import AgentKit
import EditRunKit
import Foundation

/// What compiling an edit's plan gave.
public enum CompileOutcome: Equatable, Sendable {
    /// The linked library.
    case library(URL)
    /// The compiler or linker failed; `log` is its output (`-diagnostic-style llvm`).
    case errors(log: String)
    /// The compile couldn't run (no SDK, no toolchain…).
    case unavailable(String)
}

/// The platform's steps, supplied by the toolchain glue on iOS and by fakes in tests.
public struct ReloadSteps<Entry: Sendable>: Sendable {
    public let compile: @Sendable (EditCompilePlan, BuildSettings) async -> CompileOutcome
    public let sign: @Sendable (URL) async -> Result<Void, ReloadMessage>
    public let load: @Sendable (URL) async -> Result<Entry, ReloadMessage>
    /// Puts the loaded root on screen.
    public let swap: @Sendable (ReloadEdit, Entry) async -> Void
    /// Milliseconds on a monotonic clock.
    public let nowMs: @Sendable () -> Double
    public let now: @Sendable () -> Date

    public init(compile: @escaping @Sendable (EditCompilePlan, BuildSettings) async -> CompileOutcome,
                sign: @escaping @Sendable (URL) async -> Result<Void, ReloadMessage>,
                load: @escaping @Sendable (URL) async -> Result<Entry, ReloadMessage>,
                swap: @escaping @Sendable (ReloadEdit, Entry) async -> Void,
                nowMs: @escaping @Sendable () -> Double, now: @escaping @Sendable () -> Date = Date.init) {
        self.compile = compile; self.sign = sign; self.load = load; self.swap = swap; self.nowMs = nowMs; self.now = now
    }
}

/// The agent's "build" tool: compiles the whole working copy into a new `EditN.dylib`, signs it, loads it and swaps the
/// root view, staging the edit as the candidate for last good. Anything short of the swap leaves the screen, the last
/// good edit and the candidate as they were.
public struct ReloadBuilder<Entry: Sendable>: AgentBuilding {
    public static var busyMessage: String { "A build is already running" }

    public let history: EditHistory
    public let entrySource: String
    /// What the app's edits compile and link against beyond the SDK.
    public let compileOptions: BuildOptions
    /// Per-process scratch for snapshots, objects and libraries (Caches in the app).
    public let buildRoot: URL
    public let lock: any BuildLock
    public let steps: ReloadSteps<Entry>

    public init(history: EditHistory, entrySource: String, compileOptions: BuildOptions = .none, buildRoot: URL,
                lock: any BuildLock, steps: ReloadSteps<Entry>) {
        self.history = history; self.entrySource = entrySource; self.compileOptions = compileOptions
        self.buildRoot = buildRoot; self.lock = lock; self.steps = steps
    }

    public func build(projectID: UUID) async -> AgentBuildResult {
        guard lock.tryAcquire() else { return .unavailable(Self.busyMessage) }
        defer { lock.release() }
        do {
            guard try history.workingCopy.projectID() == projectID else {
                return .unavailable("This project isn't the app's working copy.")
            }
            return try await buildLocked(projectID: projectID)
        } catch PreviewSnapshotError.halfTyped(let errors) {
            return .failed(errors)
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    private func buildLocked(projectID: UUID) async throws -> AgentBuildResult {
        let start = steps.nowMs()
        let edit = try history.nextEdit()
        let settings = try history.workingCopy.store.load(projectID).build
        let plan = try EditCompilePlan.prepare(edit: edit, workingCopy: history.workingCopy, entrySource: entrySource,
                                               buildRoot: buildRoot, options: compileOptions)
        var timings = ReloadTimings()

        var stepStart = steps.nowMs()
        let compiled = await steps.compile(plan, settings)
        timings.compileMs = steps.nowMs() - stepStart
        let library: URL
        switch compiled {
        case .library(let url): library = url
        case .errors(let log): return .failed(Self.diagnostics(log: log, plan: plan))
        case .unavailable(let message): return .unavailable(ReloadFailure.reason(.compile, message))
        }

        stepStart = steps.nowMs()
        let signed = await steps.sign(library)
        timings.signMs = steps.nowMs() - stepStart
        if case .failure(let message) = signed { return .unavailable(ReloadFailure.reason(.sign, message.text)) }

        // From here until the UI confirms it, a crash means this edit must not come back at launch.
        let previousPending = history.pending.load()
        try history.pending.set(edit.number)
        stepStart = steps.nowMs()
        let loaded = await steps.load(library)
        timings.loadMs = steps.nowMs() - stepStart
        let entry: Entry
        switch loaded {
        case .success(let value): entry = value
        case .failure(let message):
            try? history.pending.restore(previousPending)
            return .unavailable(ReloadFailure.reason(.load, message.text))
        }

        do { try keep(library, plan: plan) } catch {
            try? history.pending.restore(previousPending)
            throw error
        }
        await steps.swap(edit, entry)
        let timing = EditTiming(at: steps.now(), edit: edit.number, timings: timings, totalMs: steps.nowMs() - start)
        try? EditTimingLog(file: history.timingFile).append(timing)   // a lost timing never fails an edit on screen
        return .succeeded
    }

    /// Copies the signed library beside the last good record and stages the snapshot it was built from as the candidate.
    /// It becomes the last good edit only when the UI confirms it (`EditHistory.confirmShown`).
    private func keep(_ library: URL, plan: EditCompilePlan) throws {
        let store = history.lastGood
        let files = try plan.snapshotFiles()
        let good = LastGood(number: plan.edit.number, sourceDigest: SourceDigest.of(files), files: files,
                            libraryName: plan.edit.fileName)
        let kept = store.libraryURL(for: good)
        try FileManager.default.createDirectory(at: store.librariesFolder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: kept)
        try FileManager.default.copyItem(at: library, to: kept)
        try store.stage(good)
    }

    /// The compiler's diagnostics by working-copy name. When none of them is an error (a linker failure, which has no
    /// file and line), the whole log is added as one, so the agent always sees why the build failed.
    static func diagnostics(log: String, plan: EditCompilePlan) -> [Diagnostic] {
        let parsed = DiagnosticsParser.parse(log: log, snapshotDir: plan.sourcesFolder.path)
        guard !parsed.contains(where: { $0.severity == .error }) else { return parsed }
        let text = log.trimmingCharacters(in: .whitespacesAndNewlines)
        return parsed + [Diagnostic(file: nil, line: 0, column: 0, severity: .error,
                                    message: text.isEmpty ? "The build failed without a message." : text)]
    }
}
