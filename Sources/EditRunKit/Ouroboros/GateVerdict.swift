// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Everything measured about one edit, warm-up or first build.
public struct GateMeasurements: Sendable {
    public var kind: GateRecord.Kind
    public var startedAt: Date
    public var finishedAt: Date
    public var outcome: GateRecord.Outcome
    public var phases: [GateRecord.PhaseTime] = []
    public var captureMs: Int?
    public var builds: [GateRecord.Build] = []
    public var swapMs: Int?
    public var leftDuringSwap = false
    public var host: MemoryWindow?
    public var guestSamples: [GuestMemorySample] = []
    public var guestExit: GateRecord.GuestExit?

    public init(kind: GateRecord.Kind, startedAt: Date, finishedAt: Date, outcome: GateRecord.Outcome) {
        self.kind = kind; self.startedAt = startedAt; self.finishedAt = finishedAt; self.outcome = outcome
    }

    /// The build whose result was used. One that reused an earlier executable compiled nothing, so it timed nothing.
    var timedBuild: GateRecord.Build? { builds.last { $0.succeeded && !$0.skipped } }
    var compiles: [GateRecord.Build] { builds.filter { !$0.skipped } }
    var buildToDrawnMs: Int? { timedBuild.flatMap { build in swapMs.map { build.ms + $0 } } }
}

/// From the swap's start to the new version's first drawing. The agent's work after a build, and the wait for a sheet to
/// close or the app to come back, happen before the start and don't count.
public struct SwapClock: Sendable {
    private var startedAt: ContinuousClock.Instant?
    public private(set) var milliseconds: Int?
    /// The app was left while the swap ran, so its time includes the time away.
    public private(set) var appLeftDuringSwap = false

    public init() {}

    /// Again if the swap was blocked and starts over.
    public mutating func started(at time: ContinuousClock.Instant) { startedAt = time; milliseconds = nil; appLeftDuringSwap = false }

    public mutating func appLeft() { if startedAt != nil, milliseconds == nil { appLeftDuringSwap = true } }

    public mutating func drew(at time: ContinuousClock.Instant) {
        guard let startedAt, milliseconds == nil else { return }
        milliseconds = Int((startedAt.duration(to: time) / .milliseconds(1)).rounded())
    }
}

/// The gate's rules. A failure seen is a fail. Without one, a pass needs every measurement the rules depend on; a
/// missing one is "no data", with a reason that names it.
enum GateJudge {
    /// The guest writes its memory once a second. A longer silence during a compile is a hole nothing can be said about.
    static let longestSilence: TimeInterval = 5

    static func verdict(_ m: GateMeasurements) -> GateRecord.Verdict {
        let failures = failures(m), missing = missing(m)
        return GateRecord.Verdict(result: failures.isEmpty ? (missing.isEmpty ? .pass : .noData) : .fail, reasons: failures + missing)
    }

    private static func failures(_ m: GateMeasurements) -> [String] {
        var reasons: [String] = []
        if let exit = m.guestExit, exit.isKill { reasons.append("the calculator was killed") }
        if isLow(m.host) { reasons.append("the app's available memory fell under 500 MiB") }
        if isLow(GuestMemoryLog.window(m.guestSamples, from: m.startedAt, to: m.finishedAt)) {
            reasons.append("the calculator's available memory fell under 500 MiB")
        }
        if isSlow(m), m.timedBuild?.cache == .warm, !m.leftDuringSwap { reasons.append("build to new version took over 8 s") }
        return reasons
    }

    private static func missing(_ m: GateMeasurements) -> [String] {
        var reasons: [String] = []
        if m.outcome != .succeeded { reasons.append("it didn't finish (\(m.outcome.name))") }
        if m.compiles.isEmpty { reasons.append("nothing was compiled") }
        if m.host?.lowestAvailable == nil { reasons.append("no reading of the app's available memory") }
        if m.kind != .firstBuild { reasons += missingFromGuest(m) }
        if m.kind == .edit { reasons += missingFromTime(m) }
        return reasons
    }

    private static func missingFromGuest(_ m: GateMeasurements) -> [String] {
        var reasons: [String] = []
        if let exit = m.guestExit, !exit.isKill {
            switch exit.reason {
            case .crashed: reasons.append("the calculator crashed by itself")
            case .killed: reasons.append("the calculator was ended while the app wasn't active")
            case .stopped, .replaced, .launchFailed: reasons.append("the calculator ended (\(exit.reason.rawValue))")
            }
        }
        if !m.compiles.allSatisfy({ covers($0, m.guestSamples) }) {
            reasons.append("the calculator's memory wasn't read all through the build")
        } else if !m.compiles.allSatisfy({ covers($0, m.guestSamples.filter { $0.available > 0 }) }) {
            reasons.append("no reading of the calculator's available memory")
        }
        return reasons
    }

    private static func missingFromTime(_ m: GateMeasurements) -> [String] {
        guard m.buildToDrawnMs != nil else { return ["no build-to-screen time"] }
        guard isSlow(m), let cache = m.timedBuild?.cache, cache != .cold else { return [] }
        if m.leftDuringSwap { return ["the app was left during the swap, so its time can't be judged"] }
        return cache == .partial ? ["the compiler cache was only partly filled, so its time can't be judged"] : []
    }

    private static func isLow(_ window: MemoryWindow?) -> Bool { (window?.lowestAvailable ?? .max) < GateRecord.minimumAvailable }
    private static func isSlow(_ m: GateMeasurements) -> Bool { (m.buildToDrawnMs ?? 0) > GateRecord.longestBuildToDrawnMs }

    /// Whether the samples say what memory was like from the build's start to its end, with no long silence. A build
    /// shorter than the gap between two samples is covered by the ones around it.
    private static func covers(_ build: GateRecord.Build, _ samples: [GuestMemorySample]) -> Bool {
        let near = samples.map(\.time).filter { $0 >= build.startedAt - longestSilence && $0 <= build.endedAt + longestSilence }
        guard !near.isEmpty else { return false }
        let times = [build.startedAt] + near.filter { $0 > build.startedAt && $0 < build.endedAt }.sorted() + [build.endedAt]
        return zip(times, times.dropFirst()).allSatisfy { $1.timeIntervalSince($0) <= longestSilence }
    }
}
