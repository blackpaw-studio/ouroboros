// SPDX-License-Identifier: Apache-2.0
import Foundation

/// How much memory a process used over a stretch of time. `lowestAvailable` is nil when the system couldn't say: an
/// available-memory reading of 0 means "unknown" (the simulator and macOS report it), never "none left".
public struct MemoryWindow: Codable, Equatable, Sendable {
    public let peakFootprint: UInt64
    public let lowestAvailable: UInt64?
    public let samples: Int

    public init(peakFootprint: UInt64, lowestAvailable: UInt64?, samples: Int) {
        self.peakFootprint = peakFootprint; self.lowestAvailable = lowestAvailable; self.samples = samples
    }

    /// From raw readings, where an available value of 0 doesn't count.
    public init?(footprints: [UInt64], availables: [UInt64]) {
        guard let peak = footprints.max() else { return nil }
        self.init(peakFootprint: peak, lowestAvailable: availables.filter { $0 > 0 }.min(), samples: footprints.count)
    }
}

/// One reading from the guest's memory log.
public struct GuestMemorySample: Equatable, Sendable {
    public let time: Date
    public let footprint: UInt64
    public let available: UInt64
}

/// The guest's `memlog.txt`: one `<unix ms> <footprint bytes> <available bytes>` line per second.
public enum GuestMemoryLog {
    public static let fileName = "memlog.txt"

    /// Lines that don't read as three numbers are skipped; a log cut off mid-write loses only its last line.
    public static func parse(_ text: String) -> [GuestMemorySample] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count == 3, let ms = Double(parts[0]), let footprint = UInt64(parts[1]), let available = UInt64(parts[2])
            else { return nil }
            return GuestMemorySample(time: Date(timeIntervalSince1970: ms / 1000), footprint: footprint, available: available)
        }
    }

    /// The window of the samples taken from `start` to `end`, and no others: the log also holds earlier builds.
    public static func window(_ samples: [GuestMemorySample], from start: Date, to end: Date) -> MemoryWindow? {
        let inside = samples.filter { $0.time >= start && $0.time <= end }
        return MemoryWindow(footprints: inside.map(\.footprint), availables: inside.map(\.available))
    }
}

/// Time spent in each phase of an edit, in the order first entered.
public struct PhaseClock: Sendable {
    private var order: [String] = []
    private var spent: [String: TimeInterval] = [:]
    private var current: (name: String, since: Date)?

    public init(startedAt: Date) {}

    public mutating func enter(_ name: String?, at time: Date) {
        close(at: time)
        if let name { current = (name, time); if !order.contains(name) { order.append(name) } }
    }

    public mutating func finish(at time: Date) -> [GateRecord.PhaseTime] {
        close(at: time)
        return order.map { GateRecord.PhaseTime(name: $0, ms: Int(((spent[$0] ?? 0) * 1000).rounded())) }
    }

    private mutating func close(at time: Date) {
        if let current { spent[current.name, default: 0] += max(0, time.timeIntervalSince(current.since)) }
        current = nil
    }
}

/// What one edit, warm-up or first build cost, for the device gate: phases, build and swap times, both processes' memory,
/// the compiler cache it started from and how it ended. It holds no free text: never the prompt, a key or a certificate.
public struct GateRecord: Codable, Equatable, Sendable {
    /// `hostDied` is an edit during which the app was killed.
    public enum Kind: String, Codable, Sendable { case edit, warmUp, firstBuild, hostDied }

    /// The compiler's module cache when a build began (`CompilerCache`). `partial` has modules, but no build for this
    /// install finished with them: neither a cold compile nor a warm one.
    public enum Cache: String, Codable, Sendable { case cold, partial, warm }

    public enum AppState: String, Codable, Sendable { case active, inactive, background, terminating }

    public enum Outcome: Codable, Equatable, Sendable {
        case succeeded, buildFailed, cancelled, answered, interrupted, swapFailed, failed
        /// The app was killed while it was active. `phase` is the journal's phase, "first build" or "warm-up".
        case hostDied(phase: String)
        /// The app was quit, or iOS ended it while it wasn't active. Not a kill.
        case appEnded(phase: String)

        var name: String {
            switch self {
            case .succeeded: "succeeded"
            case .buildFailed: "buildFailed"
            case .cancelled: "cancelled"
            case .answered: "answered"
            case .interrupted: "interrupted"
            case .swapFailed: "swapFailed"
            case .failed: "failed"
            case .hostDied: "hostDied"
            case .appEnded: "appEnded"
            }
        }
    }

    public struct PhaseTime: Codable, Equatable, Sendable {
        public let name: String
        public let ms: Int
        public init(name: String, ms: Int) { self.name = name; self.ms = ms }
    }

    /// One call to the compiler, without any wait for an earlier build to finish.
    public struct Build: Codable, Equatable, Sendable {
        public let startedAt: Date
        public let ms: Int
        public let cache: Cache
        public let succeeded: Bool
        /// The source hadn't changed since the last build, so nothing was compiled.
        public let skipped: Bool
        public var endedAt: Date { startedAt + TimeInterval(ms) / 1000 }

        public init(startedAt: Date, ms: Int, cache: Cache, succeeded: Bool, skipped: Bool = false) {
            self.startedAt = startedAt; self.ms = ms; self.cache = cache; self.succeeded = succeeded; self.skipped = skipped
        }
    }

    /// The calculator ended while it ran beside a build.
    public struct GuestExit: Codable, Equatable, Sendable {
        /// `killed`: it was gone without a crash file, which is what running out of memory looks like.
        public enum Reason: String, Codable, Sendable { case killed, crashed, stopped, replaced, launchFailed }
        public let reason: Reason
        public let appActive: Bool
        public var isKill: Bool { reason == .killed && appActive }

        public init(reason: Reason, appActive: Bool) { self.reason = reason; self.appActive = appActive }

        /// Whether the app was in front when the calculator ended. iOS ends a suspended one silently and the app hears of
        /// it only after it is back, so one that wrote nothing since the app came back, no memory sample and no crash report
        /// (`crashedAt`), ended while it was away.
        public static func happenedWhileActive(isActive: Bool, becameActiveAt: Date?, samples: [GuestMemorySample],
                                               crashedAt: Date? = nil) -> Bool {
            guard isActive else { return false }
            guard let becameActiveAt else { return true }
            return samples.contains { $0.time >= becameActiveAt } || crashedAt.map { $0 >= becameActiveAt } ?? false
        }
    }

    public struct Guest: Codable, Equatable, Sendable {
        /// Nil while it kept running.
        public let exit: GuestExit?
        /// Nil when its log had no samples.
        public let window: MemoryWindow?
    }

    public struct Verdict: Codable, Equatable, Sendable {
        public enum Result: String, Codable, Sendable { case pass, fail, noData }
        public let result: Result
        /// What failed, then what wasn't measured.
        public let reasons: [String]

        public init(result: Result, reasons: [String]) { self.result = result; self.reasons = reasons }
    }

    /// Either process killed during a compile, or either one's lowest known available memory under this.
    public static let minimumAvailable: UInt64 = 500 << 20
    /// The limit for a warm build plus its swap.
    public static let longestBuildToDrawnMs = 8_000

    public let kind: Kind
    public let startedAt: Date
    public let finishedAt: Date
    public let phases: [PhaseTime]
    public let captureMs: Int?
    public let builds: [Build]
    /// The compile that made the new version, and the swap from its start to the first drawing. The gate judges their sum.
    public let buildMs: Int?
    public let swapMs: Int?
    public let buildToDrawnMs: Int?
    public let leftDuringSwap: Bool?
    /// Cold if any compile was.
    public let cache: Cache?
    public let host: MemoryWindow?
    /// Nil for the first build, which has no calculator beside it, and for a death.
    public let guest: Guest?
    /// For a death: where the app was, and whether a compile was running. Nil when no note says.
    public let appState: AppState?
    public let compiling: Bool?
    public let outcome: Outcome
    public let verdict: Verdict

    public init(_ m: GateMeasurements) {
        kind = m.kind; startedAt = m.startedAt; finishedAt = m.finishedAt; phases = m.phases; captureMs = m.captureMs
        builds = m.builds; buildMs = m.timedBuild?.ms; swapMs = m.swapMs; buildToDrawnMs = m.buildToDrawnMs
        leftDuringSwap = m.leftDuringSwap ? true : nil
        let caches = m.compiles.map(\.cache)
        cache = [.cold, .partial, .warm].first(where: caches.contains)
        host = m.host
        guest = m.kind == .firstBuild ? nil
            : Guest(exit: m.guestExit, window: GuestMemoryLog.window(m.guestSamples, from: m.startedAt, to: m.finishedAt))
        appState = nil; compiling = nil
        outcome = m.outcome
        verdict = GateJudge.verdict(m)
    }

    init(died kind: Kind, startedAt: Date, noticedAt: Date, phase: String, appState: AppState?, compiling: Bool?, cache: Cache?,
         wasKilled: Bool) {
        self.kind = kind; self.startedAt = startedAt; finishedAt = noticedAt; phases = []; captureMs = nil; builds = []
        buildMs = nil; swapMs = nil; buildToDrawnMs = nil; leftDuringSwap = nil; self.cache = cache; host = nil; guest = nil
        self.appState = appState; self.compiling = compiling
        outcome = wasKilled ? .hostDied(phase: phase) : .appEnded(phase: phase)
        verdict = wasKilled ? Verdict(result: .fail, reasons: ["the app was killed in \(phase)"])
            : Verdict(result: .noData, reasons: ["the app was quit, or ended by iOS while it wasn't active, in \(phase)"])
    }
}

/// `gate.jsonl`: one record per line.
public struct GateLog: Sendable {
    public struct Summary: Equatable, Sendable {
        public let records: Int
        public let kills: Int
        public let lowestAvailable: UInt64?
        /// Nothing failed, nothing lacks data, and there is something to judge.
        public let passes: Bool
    }

    public let file: URL

    public init(file: URL) { self.file = file }

    /// False when the record couldn't be written.
    @discardableResult
    public func append(_ record: GateRecord) -> Bool { append(line: record) }

    func append(line record: some Encodable) -> Bool {
        guard let data = try? Self.encoder.encode(record) else { return false }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = data + Data("\n".utf8)
        guard let handle = try? FileHandle(forWritingTo: file) else {
            return (try? line.write(to: file, options: .atomic)) != nil
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        return (try? handle.write(contentsOf: line)) != nil
    }

    public func records() -> [GateRecord] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { try? Self.decoder.decode(GateRecord.self, from: Data($0.utf8)) }
    }

    /// The death file is never removed, so each death is recorded once, by its date.
    public func recordWarmUpDeathIfNew(_ death: WarmUpMarker.Death) {
        let record = GateRecord.warmUpDied(death)
        let isSeen = records().contains { $0.kind == record.kind && $0.outcome == record.outcome && $0.finishedAt == record.finishedAt }
        if !isSeen { append(record) }
    }

    public func summary() -> Summary {
        let all = records()
        let lows = all.flatMap { [$0.host?.lowestAvailable, $0.guest?.window?.lowestAvailable] }.compactMap { $0 }
        return Summary(records: all.count, kills: all.filter { $0.guest?.exit?.isKill == true || isDeath($0) }.count,
                       lowestAvailable: lows.min(), passes: !all.isEmpty && all.allSatisfy { $0.verdict.result == .pass })
    }

    private func isDeath(_ record: GateRecord) -> Bool {
        if case .hostDied = record.outcome { return true }
        return false
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; e.outputFormatting = [.sortedKeys]; return e
    }
    private static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }
}

extension GateRecord.Outcome {
    /// How an edit ended, from the session's phase once it is settled; nil while the edit is still going.
    /// `reachedFinishing` is whether the new version drew: it tells a finished edit from a cancelled one, which both end idle.
    public init?(endingIn phase: EditSession.Phase, reachedFinishing: Bool) {
        switch phase {
        case .idle: self = reachedFinishing ? .succeeded : .cancelled
        case .failed(let failure):
            switch failure {
            case .didNotBuild: self = .buildFailed
            case .answered: self = .answered
            case .interrupted: self = .interrupted
            case .swapFailed: self = .swapFailed
            default: self = .failed
            }
        default: return nil
        }
    }
}
