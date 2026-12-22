// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation

/// The working copy, the last good edit and the edit counter, kept together under one folder
/// (`Application Support/SelfEditing` in the app).
public struct EditHistory: Sendable {
    public let root: URL
    public let workingCopy: WorkingCopy
    public let lastGood: LastGoodStore
    public let counter: EditCounter
    public let pending: PendingEditMarker
    public let baseline: EditBaselineStore
    /// Build start to swap, for each edit that reached the screen (`EditTimingLog`).
    public var timingFile: URL { root.appendingPathComponent("timings.jsonl") }

    public init(root: URL) {
        self.root = root
        workingCopy = WorkingCopy(root: root)
        lastGood = LastGoodStore(root: root)
        counter = EditCounter(file: root.appendingPathComponent("edit-counter.json"))
        pending = PendingEditMarker(file: root.appendingPathComponent("pending-edit.json"))
        baseline = EditBaselineStore(root: root)
    }

    /// Seeds the working copy if needed, settles what an earlier run left pending, then resets the working copy to what
    /// will be on screen (R2): the last good edit, or the bundled files when there is none.
    /// - The marker still set means the app died with that edit: an unconfirmed candidate is dropped, and a last good
    ///   edit that crashed while loading at launch is dropped too, so neither comes back.
    /// - A candidate with no marker was confirmed but not yet promoted, and is promoted now.
    /// Loading the last good library sets the marker until the UI confirms it again.
    /// With no last good edit, the edit baseline becomes this build's `bundled` files and `manifest`.
    public func launch(bundled: [SourceFile], manifest: OuroborosManifest? = nil) throws -> StartupPlan.Decision {
        let seed = try workingCopy.seed(from: bundled)
        if let crashed = pending.load() {
            if try lastGood.candidate() != nil {
                try lastGood.dropCandidate()
            } else if let good = try lastGood.load(), good.number == crashed || crashed == PendingEditMarker.unknownEdit {
                try lastGood.clear()
            }
            try pending.clear()
        } else if let confirmed = try lastGood.candidate() {
            try lastGood.promote(confirmed.number)
        }
        let good = try lastGood.load()
        try workingCopy.replace(with: good?.files ?? bundled)
        let current = EditBaseline(files: bundled, manifest: manifest)
        if good == nil { try startOver(from: current) } else { try adopt(current, seed: seed) }
        let libraryExists = good.map { FileManager.default.fileExists(atPath: lastGood.libraryURL(for: $0).path) } ?? false
        let decision = StartupPlan.decide(lastGood: good, libraryExists: libraryExists)
        if case .loadLibrary(let loading) = decision { try pending.set(loading.number) }
        return decision
    }

    /// The next edit's number: never one the last good, candidate or pending edit already has, even if the counter was lost.
    public func nextEdit() throws -> ReloadEdit {
        let known = [(try? lastGood.load())?.number, (try? lastGood.candidate())?.number, pending.load()].compactMap { $0 }
        return try counter.next(after: known.max() ?? 0)
    }

    public enum RevertError: Error, Equatable, LocalizedError {
        case buildRunning
        public var errorDescription: String? { "A build is running. Revert once it finishes." }
    }

    /// Edits an earlier version left without a baseline, or a baseline that lacks the paths this build knows: `current`
    /// stands in only when it is provably what they began from.
    private func adopt(_ current: EditBaseline, seed: WorkingCopy.Seed) throws {
        if !baseline.exists {
            if seed.seedDigest == SourceDigest.of(current.files) { try baseline.save(current) }
        } else if let stored = try? baseline.load(), stored.manifest == nil, stored.files == current.files {
            try baseline.save(current)
        }
    }

    /// The old baseline goes first: if the write fails there is none, which fails closed rather than diffing against it.
    private func startOver(from current: EditBaseline) throws {
        try baseline.remove()
        try baseline.save(current)
    }

    /// Puts the bundled files back in the working copy and forgets the last good edit and any candidate. Takes the builds' `lock`, so a
    /// running build can't record its edit over the revert; refused while one holds it.
    public func revert(bundled: [SourceFile], manifest: OuroborosManifest? = nil, lock: any BuildLock) throws {
        guard lock.tryAcquire() else { throw RevertError.buildRunning }
        defer { lock.release() }
        try workingCopy.replace(with: bundled)
        try lastGood.clear()
        try pending.clear()
        try startOver(from: EditBaseline(files: bundled, manifest: manifest))
    }

    /// The last good edit against what it began from.
    public enum Edits: Equatable, Sendable {
        /// No edit has reached the screen.
        case none
        /// The edits began under an earlier build and what that build bundled wasn't kept: nothing can be diffed, so
        /// nothing is shared or sent until a Revert.
        case outdated
        case since(EditBaseline, edited: [SourceFile])
    }

    public static let outdatedMessage = "The app was updated since these edits began. Revert to start again."

    public func edits() throws -> Edits {
        guard let good = try lastGood.load() else { return .none }
        guard let began = try? baseline.load() else { return .outdated }
        return .since(began, edited: good.files)
    }

    /// The edits as a diff from what they began from to the last good edit (R4); empty when nothing reached the screen or
    /// the edits are outdated. With a manifest, each file is named by its repo path, so `git apply` takes the diff at the
    /// repo root.
    public func shareableDiff() throws -> String {
        guard case .since(let began, let edited) = try edits() else { return "" }
        guard let manifest = began.manifest else { return UnifiedDiff.make(from: began.files, to: edited) }
        return UnifiedDiff.make(from: began.files, to: edited, path: manifest.repoPath(for:))
    }

    /// The UI calls this once edit `number` has stayed on screen: it becomes the last good edit (the one it replaces
    /// frees its library) and no longer counts as a crash at the next launch. Confirming an older edit changes nothing.
    /// The marker goes first: a crash in between leaves a candidate with no marker, which the next launch promotes.
    public func confirmShown(_ number: Int) throws {
        guard pending.load() == number else { return }
        try pending.clear()
        try lastGood.promote(number)
    }
}
