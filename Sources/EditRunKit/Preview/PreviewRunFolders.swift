// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Names preview run folders and picks which old ones to delete. Previews build on every edit, so they'd fill the
/// runs folder; the newest few stay for the log, and the one still on screen always stays.
public enum PreviewRunFolders {
    public static let keepCount = 3
    static let marker = "-preview-b"

    /// `<stamp>-<module>-b<N>`, with `-preview` before the build number for a preview.
    public static func name(stamp: String, module: String, buildNumber: Int, isPreview: Bool) -> String {
        "\(stamp)-\(module)\(isPreview ? "-preview" : "")-b\(buildNumber)"
    }

    /// A warm-up's run folder: `<stamp>-<module>-warmup-<token>`. It is deleted when the warm-up ends, so it carries a
    /// random `token` and never the `-b<N>` of an app or preview folder, which a real build could be using at the same
    /// stamp and number.
    public static func warmUpName(stamp: String, module: String, buildNumber: Int, token: String) -> String {
        "\(stamp)-\(module)-warmup-\(token)-n\(buildNumber)"
    }

    public static func isPreview(_ folderName: String) -> Bool { folderName.contains(marker) }

    /// The preview folders (oldest first; stamps sort by time) to delete: all but the newest `keepCount` and anything in `keep`.
    /// App and tests folders aren't touched.
    public static func toDelete(_ folderNames: [String], keep: Set<String>) -> [String] {
        let previews = folderNames.filter(isPreview).sorted()
        return previews.dropLast(keepCount).filter { !keep.contains($0) }
    }

    /// Per module, the newest preview folder that holds a packaged app: what is on screen, and what Retry reinstalls.
    /// Later builds can fail and leave folders without one, so "newest" alone would delete it.
    public static func newestPackaged(_ folderNames: [String], hasApp: (String) -> Bool) -> Set<String> {
        let newestFirst = folderNames.filter(isPreview).sorted(by: >)
        var seen = Set<String>(), kept = Set<String>()
        for name in newestFirst where hasApp(name) {
            if seen.insert(module(of: name)).inserted { kept.insert(name) }
        }
        return kept
    }

    /// Module names are identifiers, so the last `-` before the marker starts one (the stamp has dashes of its own).
    private static func module(of folderName: String) -> String {
        let head = folderName.components(separatedBy: marker).first ?? folderName
        return String(head.split(separator: "-", omittingEmptySubsequences: false).last ?? "")
    }
}
