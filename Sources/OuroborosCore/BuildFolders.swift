// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Each process builds into its own folder under one root (Caches in the app), so a build never writes over a library
/// this process has loaded. Earlier processes' folders are deleted when the next one makes its own.
public enum BuildFolders {
    /// Makes an empty `root/<id>` and deletes everything else under `root`.
    public static func makeProcessFolder(root: URL, id: String = UUID().uuidString) throws -> URL {
        let fm = FileManager.default
        let mine = root.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for entry in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try fm.removeItem(at: entry)
        }
        try fm.createDirectory(at: mine, withIntermediateDirectories: true)
        return mine
    }
}
