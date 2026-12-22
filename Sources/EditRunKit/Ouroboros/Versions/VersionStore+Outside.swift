// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

extension EditJournalStore {
    /// What the edit in flight has brought in so far, compared with the last good version. Call it while the edit's source is
    /// still in the project. When there is nothing to compare with, everything counts as new.
    ///
    /// `earlier` is what an earlier run of the same edit brought in: its pages and downloads count too.
    public func outsideContent(log: [AgentLogEntry], earlier: OutsideContent? = nil) -> OutsideContent {
        let now = versions.outsideContent(since: try? goodVersion(), log: log)
        return earlier.map { now.adding($0) } ?? now
    }

    /// The calculator has packages, or its Swift names something that uses the internet (`NetworkHint`).
    public func usesOutsideContent() -> Bool { versions.usesOutsideContent() }
}

extension VersionStore {
    func usesOutsideContent() -> Bool { lock.withLock { snapshots.usesOutsideContent() } }

    func outsideContent(since number: Int?, log: [AgentLogEntry]) -> OutsideContent {
        lock.withLock { snapshots.outsideContent(since: number.map { Self.sourceURL(in: entry(.version($0))) }, log: log) }
    }
}
