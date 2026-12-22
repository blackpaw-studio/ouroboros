// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Remembers a warm-up that never finished. A cold compile after an install can take the app down (memory), and
/// without this every launch would start the same compile again.
///
/// `begin()` writes the marker before the compile and `finish()` removes it. A marker found at the next boot means that
/// warm-up died: a death record is kept for the gate's memory record, the next warm-up is skipped once, and the one after
/// that runs. One bad launch never turns warm-up off for good.
///
/// Call `settleAtBoot()` before anything can call `suspend()`: until then the marker is the last process's, and leaving
/// the app would put a real death aside as a quit.
public struct WarmUpMarker: Sendable {
    public enum Decision: Equatable, Sendable {
        case run
        /// The last warm-up started at `startedAt` and never finished. Skipped this launch only.
        case skippedAfterDeath(startedAt: Date)
    }

    public struct Death: Codable, Equatable, Sendable {
        public let startedAt: Date
        public let noticedAt: Date
        /// The compiler cache when the warm-up began; nil when the marker didn't say.
        public let cache: GateRecord.Cache?

        public init(startedAt: Date, noticedAt: Date, cache: GateRecord.Cache? = nil) {
            self.startedAt = startedAt; self.noticedAt = noticedAt; self.cache = cache
        }
    }

    public static let markerFileName = "warm-up-in-progress"
    public static let deathFileName = "warm-up-died.json"
    /// Where the marker waits while the app is in the background.
    public static let suspendedFileName = "warm-up-suspended"
    /// A death was found at boot and the warm-up it costs hasn't been skipped yet.
    public static let skipFileName = "warm-up-skip-once"

    private let folder: URL
    private let now: @Sendable () -> Date

    public init(folder: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.folder = folder; self.now = now
    }

    var markerFile: URL { folder.appendingPathComponent(Self.markerFileName) }
    private var suspendedFile: URL { folder.appendingPathComponent(Self.suspendedFileName) }
    private var deathFile: URL { folder.appendingPathComponent(Self.deathFileName) }
    private var skipFile: URL { folder.appendingPathComponent(Self.skipFileName) }

    /// Once per process, first: turns a marker the last process left into a death record. One left while that app was in
    /// the background, or quit, is dropped.
    public func settleAtBoot() {
        let fm = FileManager.default
        try? fm.removeItem(at: suspendedFile)
        guard let data = try? Data(contentsOf: markerFile) else { return }
        let stamp = try? Self.decoder.decode(Stamp.self, from: data)
        let death = Death(startedAt: stamp?.startedAt ?? .distantPast, noticedAt: now(), cache: stamp?.cache)
        write(death, to: deathFile)
        write(death, to: skipFile)
        try? fm.removeItem(at: markerFile)
    }

    public func begin(cache: GateRecord.Cache? = nil) -> Decision {
        settleAtBoot()   // for a caller that hasn't
        if let data = try? Data(contentsOf: skipFile) {
            try? FileManager.default.removeItem(at: skipFile)
            return .skippedAfterDeath(startedAt: (try? Self.decoder.decode(Death.self, from: data))?.startedAt ?? .distantPast)
        }
        write(Stamp(startedAt: now(), cache: cache), to: markerFile)
        return .run
    }

    public func finish() {
        try? FileManager.default.removeItem(at: markerFile)
        try? FileManager.default.removeItem(at: suspendedFile)
    }

    /// The app is leaving the foreground, or ending: a suspended app that iOS later kills, or a quit, isn't a warm-up
    /// that took the app down. The marker waits under another name until `resume()`.
    public func suspend() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: markerFile.path) else { return }
        try? fm.removeItem(at: suspendedFile)
        try? fm.moveItem(at: markerFile, to: suspendedFile)
    }

    /// The app is back and the compile is still running: put the marker back, with its original start time. Does nothing
    /// if the warm-up finished meanwhile.
    public func resume() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: suspendedFile.path), !fm.fileExists(atPath: markerFile.path) else { return }
        try? fm.moveItem(at: suspendedFile, to: markerFile)
    }

    /// The latest warm-up known to have died, for the gate's record.
    public func lastDeath() -> Death? {
        (try? Data(contentsOf: deathFile)).flatMap { try? Self.decoder.decode(Death.self, from: $0) }
    }

    private struct Stamp: Codable { let startedAt: Date; let cache: GateRecord.Cache? }

    private func write(_ value: some Encodable, to file: URL) {
        if let data = try? Self.encoder.encode(value) { try? RecoveryFile.write(data, to: file) }
    }

    private static var encoder: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }
    private static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }
}
