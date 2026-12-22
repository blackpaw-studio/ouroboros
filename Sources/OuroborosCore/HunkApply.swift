// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Puts one file change onto the file as it is on the base branch now, strictly: no fuzz, no guessing.
/// - Modified: nothing to do when the base already equals the edited file; a base still equal to the bundled file takes
///   the edited file as is. Otherwise the edit's hunks (3 lines of context, as in the shared diff) are spliced in: each
///   hunk's old side must match the base exactly, at exactly one place after the previous hunk (an offset is fine). A
///   hunk that starts at the bundled file's first line must start the base, and one that ends at its last line must end
///   the base, as `git apply` anchors them. No match, or several, is a conflict.
/// - Added: written when the base has no such file, nothing to do when it has the same one, a conflict otherwise.
/// - Deleted: removed when the base still has the bundled file, nothing to do when it's gone, a conflict otherwise.
public enum HunkApply {
    public enum Outcome: Equatable, Sendable {
        case write(String)
        case delete
        case unchanged
        case conflict
    }

    /// `base`: the file on the base branch, nil when it has none.
    public static func apply(_ change: FileChange, base: String?) -> Outcome {
        switch change {
        case .modified(_, let bundled, let edited):
            guard let base else { return .conflict }
            guard base != edited else { return .unchanged }
            let patched = base == bundled ? edited : patch(base, from: bundled, to: edited)
            guard let patched else { return .conflict }
            return patched == base ? .unchanged : .write(patched)
        case .added(_, let contents):
            guard let base else { return .write(contents) }
            return base == contents ? .unchanged : .conflict
        case .deleted(_, let bundled):
            guard let base else { return .unchanged }
            return base == bundled ? .delete : .conflict
        }
    }

    /// `base` with the hunks from `bundled` to `edited` spliced in; nil when one doesn't match exactly once.
    static func patch(_ base: String, from bundled: String, to edited: String) -> String? {
        let baseLines = Line.split(base), bundledLines = Line.split(bundled)
        var placements: [(at: Int, oldCount: Int, new: [Line])] = []
        var searchFrom = 0
        for hunk in UnifiedDiff.hunks(LineDiff.ops(bundledLines, Line.split(edited))) {
            let old = hunk.ops.compactMap(\.old), new = hunk.ops.compactMap(\.new)
            let startsFile = hunk.oldStart == 1, endsFile = hunk.oldStart - 1 + old.count == bundledLines.count
            guard let at = place(old, in: baseLines, from: searchFrom, startsFile: startsFile, endsFile: endsFile)
            else { return nil }
            placements.append((at, old.count, new))
            searchFrom = at + old.count
        }
        var result = baseLines
        for placement in placements.reversed() {   // right to left, so earlier offsets stay put
            result.replaceSubrange(placement.at..<(placement.at + placement.oldCount), with: placement.new)
        }
        return result.map(\.contents).joined()
    }

    /// Where a hunk's old side goes in `lines`, at or after `start`. One that starts or ends the bundled file goes only at
    /// the start or the end of `lines` (an edit there would otherwise land again after the base's own copy of it, or a
    /// final line without a newline land mid-file); any other must match exactly once.
    private static func place(_ old: [Line], in lines: [Line], from start: Int, startsFile: Bool,
                              endsFile: Bool) -> Int? {
        guard startsFile || endsFile else { return onlyMatch(of: old, in: lines, from: start) }
        let at = startsFile ? 0 : lines.count - old.count
        guard at >= start, at + old.count <= lines.count, !endsFile || at + old.count == lines.count,
              lines[at..<(at + old.count)].elementsEqual(old) else { return nil }
        return at
    }

    /// Where `needle` sits in `lines` at or after `start`, when it sits there exactly once.
    private static func onlyMatch(of needle: [Line], in lines: [Line], from start: Int) -> Int? {
        guard start + needle.count <= lines.count else { return nil }
        var found: Int?
        for at in start...(lines.count - needle.count) where lines[at..<(at + needle.count)].elementsEqual(needle) {
            guard found == nil else { return nil }
            found = at
        }
        return found
    }
}
