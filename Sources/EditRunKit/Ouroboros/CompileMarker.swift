// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Remembers compiles that never finished. A compile can take the whole app down (memory), and without a marker the
/// next launch would just start the same compile again.
///
/// `begin(_:)` writes one marker per compile, with its kind, and returns a token; `finish(_:)` removes only that
/// compile's marker. Compiles may overlap (an edit sent while the warm-up still runs), and each stays protected until
/// it finishes. `recoverDeath()` is the only death check: the host calls it once at boot, before any compile, and gets
/// the compile that died (the earliest if several did). The caller decides what that means: Retry for a first build,
/// the prompt offered again for an edit, one skipped warm-up. One bad launch never turns compiling off for good.
///
/// Leaving the app or quitting mid-compile is not a death: `suspend()` parks every open marker and `resume()` puts them
/// back. That holds for every kind.
public struct CompileMarker: Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case firstBuild, edit, repair, rebuild, warmUp
    }

    public struct Death: Codable, Equatable, Sendable {
        /// Nil when the marker was too damaged to say.
        public let kind: Kind?
        public let startedAt: Date
        public let noticedAt: Date
    }

    /// Identifies one compile, so finishing it leaves any overlapping compile's marker alone.
    public struct Token: Hashable, Sendable { fileprivate let id: UUID }

    public static let markersFolderName = "compile-in-progress"
    public static let deathFileName = "compile-died.json"
    /// Where the markers wait while the app is in the background.
    public static let suspendedFolderName = "compile-suspended"

    private let folder: URL
    private let now: @Sendable () -> Date

    public init(folder: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.folder = folder; self.now = now
    }

    private var markers: URL { folder.appendingPathComponent(Self.markersFolderName, isDirectory: true) }
    private var suspended: URL { folder.appendingPathComponent(Self.suspendedFolderName, isDirectory: true) }
    private var deathFile: URL { folder.appendingPathComponent(Self.deathFileName) }

    var openMarkerFiles: [URL] { Self.files(in: markers) }
    var openMarkerCount: Int { openMarkerFiles.count }

    /// Starts protecting a compile. Never looks for a death: that is `recoverDeath()`'s job, once, at boot.
    public func begin(_ kind: Kind) -> Token {
        let token = Token(id: UUID())
        try? FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        if let data = try? Self.encoder.encode(Stamp(kind: kind, startedAt: now())) {
            try? data.write(to: markers.appendingPathComponent(token.id.uuidString), options: .atomic)
        }
        return token
    }

    public func finish(_ token: Token) {
        try? FileManager.default.removeItem(at: markers.appendingPathComponent(token.id.uuidString))
        try? FileManager.default.removeItem(at: suspended.appendingPathComponent(token.id.uuidString))
    }

    /// Call once at boot, before any compile. Reports the earliest compile that died, records it and clears every marker.
    /// Parked markers are not deaths: the app was away, not compiling.
    @discardableResult
    public func recoverDeath() -> Death? {
        let fm = FileManager.default
        try? fm.removeItem(at: suspended)
        let stamps = Self.files(in: markers).map { file in
            (try? Data(contentsOf: file)).flatMap { try? Self.decoder.decode(Stamp.self, from: $0) }
        }
        try? fm.removeItem(at: markers)
        guard !stamps.isEmpty else { return nil }
        let earliest = stamps.min { ($0?.startedAt ?? .distantPast) < ($1?.startedAt ?? .distantPast) } ?? nil
        let death = Death(kind: earliest?.kind, startedAt: earliest?.startedAt ?? .distantPast, noticedAt: now())
        if let data = try? Self.encoder.encode(death) { try? data.write(to: deathFile, options: .atomic) }
        return death
    }

    /// The app is leaving the foreground, or ending: a suspended app that iOS later kills, or a quit, isn't a compile
    /// that took the app down. Every open marker waits in another folder until `resume()`.
    public func suspend() { move(from: markers, to: suspended) }

    /// The app is back and compiles may still be running: put the markers back, with their original kinds and start
    /// times. A compile that finished meanwhile has no marker left to restore.
    public func resume() { move(from: suspended, to: markers) }

    /// The latest compile known to have died, for the gate's record.
    public func lastDeath() -> Death? {
        (try? Data(contentsOf: deathFile)).flatMap { try? Self.decoder.decode(Death.self, from: $0) }
    }

    private struct Stamp: Codable { let kind: Kind; let startedAt: Date }

    private func move(from source: URL, to destination: URL) {
        let fm = FileManager.default
        let files = Self.files(in: source)
        guard !files.isEmpty else { return }
        try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for file in files {
            let target = destination.appendingPathComponent(file.lastPathComponent)
            try? fm.removeItem(at: target)
            try? fm.moveItem(at: file, to: target)
        }
    }

    private static func files(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    private static var encoder: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }
    private static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }
}
