// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The folders builds and launches leave in `Documents/runs`, each named by the time it was made. They are for reading
/// what went wrong lately; nothing else needs an old one.
///
/// Only a real folder with such a name, directly in `root`, is ever touched. A link is never followed or counted, and the
/// gate's record isn't a run folder.
public struct RunFolders: Sendable {
    /// How many of the newest stay.
    public static let kept = 20
    /// `2026-12-17T034217Z-…`, as the host names its build and launch runs. Such names sort by time.
    private static let namePattern = #"^\d{4}-\d{2}-\d{2}T\d{6}Z-."#

    private let root: URL

    public init(root: URL) { self.root = root }

    public func prune(keeping limit: Int = RunFolders.kept) {
        for name in names().sorted(by: >).dropFirst(limit) { try? FileManager.default.removeItem(at: root.appendingPathComponent(name)) }
    }

    /// Deletes the built app in a run folder, once the version store has its own copy. The log stays.
    public func dropApp(in folder: URL) {
        // Found again by name under `root`, so a folder from anywhere else is never opened.
        let name = folder.lastPathComponent
        guard folder.deletingLastPathComponent().lastPathComponent == root.lastPathComponent, names().contains(name) else { return }
        let run = root.appendingPathComponent(name)
        for item in DiskEntry.names(in: run) where item.hasSuffix(".app") && DiskEntry.isFolder(run.appendingPathComponent(item)) {
            try? FileManager.default.removeItem(at: run.appendingPathComponent(item))
        }
    }

    private func names() -> [String] {
        DiskEntry.names(in: root).filter {
            $0.range(of: Self.namePattern, options: .regularExpression) != nil && DiskEntry.isFolder(root.appendingPathComponent($0))
        }
    }
}
