// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The untouched copy of a build that Export packages. See `GuestInstaller.pristine(bundleId:)`.
public struct PristineApp: Equatable, Sendable {
    /// `<root>/Pristine/<bundleId>.app`
    public let appURL: URL
    /// `CFBundleExecutable` from the snapshot's Info.plist.
    public let executable: String
    /// `CFBundleVersion` as an integer, when it is one.
    public let buildNumber: Int?
}

extension GuestInstaller {
    /// `<root>/Pristine`, a sibling of `Applications/` and never scanned by LiveContainer, which only reads
    /// `Applications/` and `Data/`. Nothing in it is ever patched, signed or launched.
    var pristineRootURL: URL { root.appendingPathComponent("Pristine", isDirectory: true) }

    func pristineURL(bundleId: String) -> URL {
        pristineRootURL.appendingPathComponent("\(bundleId).app", isDirectory: true)
    }

    /// The build exactly as it was handed to `install`, before LiveContainer patches the installed copy in place
    /// (it rewrites the executable to `MH_DYLIB`, clears `MH_PIE` and re-signs). Export reads this, never the install.
    public func pristine(bundleId: String) throws -> PristineApp {
        guard let app = try snapshot(in: pristineRootURL, bundleId: bundleId) else { throw GuestInstallerError.noSnapshot }
        return app
    }

    /// The finished copy of `bundleId` in `folder`: a real directory (never a link) with a readable Info.plist, or nil.
    func snapshot(in folder: URL, bundleId: String) throws -> PristineApp? {
        guard Self.isSafeBundleId(bundleId) else { throw GuestInstallerError.invalidBundleId }
        let url = folder.appendingPathComponent("\(bundleId).app", isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isSymbolicLink != true, values.isDirectory == true, Self.isDirectChild(url, of: folder),
              let info = Self.plist(at: url.appendingPathComponent("Info.plist")),
              let executable = info["CFBundleExecutable"] as? String
        else { return nil }
        return PristineApp(appURL: url, executable: executable, buildNumber: (info["CFBundleVersion"] as? String).flatMap(Int.init))
    }

    func snapshotPristine(of source: URL, bundleId: String) throws {
        try takeSnapshot(of: source, in: pristineRootURL, bundleId: bundleId)
    }

    /// Clones `source` into `<folder>/<bundleId>.app`, replacing any earlier copy in one step: the new tree is built
    /// under a temporary name and swapped in, so a failure never leaves a half-written or missing copy.
    func takeSnapshot(of source: URL, in folder: URL, bundleId: String) throws {
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(Self.temporarySnapshotName(bundleId: bundleId), isDirectory: true)
        defer { try? fileManager.removeItem(at: temporary) }
        try clone(source, to: temporary)
        let destination = folder.appendingPathComponent("\(bundleId).app", isDirectory: true)
        if (try? fileManager.attributesOfItem(atPath: destination.path)) != nil {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
    }

    private static let snapshotTempPrefix = "."
    private static let snapshotTempSuffix = ".tmp"
    /// Marks this process's temporary names, so the startup sweep can tell a clone in progress from an abandoned one.
    private static let snapshotProcessMark = UUID().uuidString

    static func temporarySnapshotName(bundleId: String) -> String {
        "\(snapshotTempPrefix)\(bundleId).app.\(snapshotProcessMark).\(UUID().uuidString)\(snapshotTempSuffix)"
    }

    /// Deletes temp folders a crash left mid-clone, in `Pristine/` and `Previous/`. Only entries named like
    /// `takeSnapshot`'s temporary (`.<id>.app.<…>.tmp`) go, and never this process's own, which may be in use; finished
    /// `<id>.app` copies never match. `removeItem` doesn't follow symlinks.
    public func sweepAbandonedSnapshots() {
        for folder in [pristineRootURL, previousRootURL] {
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasPrefix(Self.snapshotTempPrefix) && name.hasSuffix(Self.snapshotTempSuffix)
                && name.contains(".app.") && !name.contains(Self.snapshotProcessMark) {
                try? fileManager.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    /// Removes the snapshot, if any.
    func removePristine(bundleId: String) throws { try removeSnapshot(pristineURL(bundleId: bundleId)) }

    /// Never follows a symlink: removing one deletes the link itself.
    func removeSnapshot(_ url: URL) throws {
        guard (try? fileManager.attributesOfItem(atPath: url.path)) != nil else { return }
        try fileManager.removeItem(at: url)
    }

    /// An APFS clone (copy-on-write, so the snapshot costs no extra space until the install diverges). A clone is a
    /// separate inode, not a hard link. Falls back to a plain copy where the volume can't clone.
    private func clone(_ source: URL, to destination: URL) throws {
        if clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0 { return }
        try? fileManager.removeItem(at: destination)
        try fileManager.copyItem(at: source, to: destination)
    }
}
