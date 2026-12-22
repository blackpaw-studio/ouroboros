// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A git-style unified diff between two sets of sources (3 lines of context), which `git apply` takes. Files are
/// matched by name; `path` names each one in the diff (its repo path, from `OuroborosManifest`, so the diff applies at
/// the repo root), and files are listed in path order. An unchanged file contributes nothing.
public enum UnifiedDiff {
    static let context = 3

    public static func make(from old: [SourceFile], to new: [SourceFile], path: (String) -> String = { $0 }) -> String {
        let before = Dictionary(old.map { ($0.name, $0.contents) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(new.map { ($0.name, $0.contents) }, uniquingKeysWith: { first, _ in first })
        return Set(before.keys).union(after.keys)
            .map { (name: $0, path: path($0)) }
            .sorted { $0.path < $1.path }
            .map { fileDiff(name: $0.path, old: before[$0.name], new: after[$0.name]) }
            .joined()
    }

    private static func fileDiff(name: String, old: String?, new: String?) -> String {
        guard old != new else { return "" }
        var header = "diff --git a/\(name) b/\(name)\n"
        if old == nil { header += "new file mode 100644\n" }
        if new == nil { header += "deleted file mode 100644\n" }
        header += "--- \(old == nil ? "/dev/null" : "a/\(name)")\n+++ \(new == nil ? "/dev/null" : "b/\(name)")\n"
        let ops = LineDiff.ops(Line.split(old ?? ""), Line.split(new ?? ""))
        return header + hunks(ops).map(render).joined()
    }

    // MARK: Hunks

    /// A run of ops to print (or to apply, `HunkApply`), with the 1-based line each side starts at.
    struct Hunk {
        let ops: ArraySlice<LineDiff.Op>
        let oldStart: Int
        let newStart: Int
    }

    /// Changes closer than twice the context share a hunk.
    static func hunks(_ ops: [LineDiff.Op]) -> [Hunk] {
        let changed = ops.indices.filter { !ops[$0].isEqual }
        guard let first = changed.first else { return [] }
        var ranges: [ClosedRange<Int>] = []
        var lower = first, upper = first
        for index in changed.dropFirst() {
            if index - upper > 2 * context { ranges.append(lower...upper); lower = index }
            upper = index
        }
        ranges.append(lower...upper)

        // Lines each side has consumed before each op.
        var oldBefore: [Int] = [], newBefore: [Int] = []
        var oldCount = 0, newCount = 0
        for op in ops {
            oldBefore.append(oldCount); newBefore.append(newCount)
            if op.old != nil { oldCount += 1 }
            if op.new != nil { newCount += 1 }
        }
        return ranges.map { range in
            let start = max(range.lowerBound - context, 0), end = min(range.upperBound + context, ops.count - 1)
            return Hunk(ops: ops[start...end], oldStart: oldBefore[start] + 1, newStart: newBefore[start] + 1)
        }
    }

    private static func render(_ hunk: Hunk) -> String {
        let oldCount = hunk.ops.filter { $0.old != nil }.count
        let newCount = hunk.ops.filter { $0.new != nil }.count
        var text = "@@ -\(range(hunk.oldStart, oldCount)) +\(range(hunk.newStart, newCount)) @@\n"
        for op in hunk.ops {
            switch (op.old, op.new) {
            case (let line?, _?): text += line.rendered(" ")
            case (let line?, nil): text += line.rendered("-")
            case (nil, let line?): text += line.rendered("+")
            case (nil, nil): break
            }
        }
        return text
    }

    /// `start,count`, with GNU diff's conventions: a count of 1 is left out, and an empty side names the line before it.
    private static func range(_ start: Int, _ count: Int) -> String {
        switch count {
        case 0: "\(start - 1),0"
        case 1: "\(start)"
        default: "\(start),\(count)"
        }
    }
}

/// One line and whether a newline ends it (only a file's last line can lack one).
struct Line: Equatable {
    let text: Substring
    let isTerminated: Bool

    static func split(_ contents: String) -> [Line] {
        var parts = contents.split(separator: "\n", omittingEmptySubsequences: false)
        let lastIsTerminated = parts.last == ""
        if lastIsTerminated { parts.removeLast() }
        return parts.enumerated().map { Line(text: $1, isTerminated: $0 < parts.count - 1 || lastIsTerminated) }
    }

    /// The line as it is in the file.
    var contents: String { "\(text)" + (isTerminated ? "\n" : "") }

    func rendered(_ prefix: Character) -> String {
        "\(prefix)\(text)\n" + (isTerminated ? "" : "\\ No newline at end of file\n")
    }
}

/// The shortest edit between two line lists, by longest common subsequence. Deletions come before insertions within a
/// change, as diff prints them.
enum LineDiff {
    struct Op {
        /// Set when the line is in the old file.
        let old: Line?
        /// Set when the line is in the new file.
        let new: Line?
        var isEqual: Bool { old != nil && new != nil }
    }

    static func ops(_ a: [Line], _ b: [Line]) -> [Op] {
        // Common ends need no table, which keeps it small for the usual few-line edit.
        let prefix = zip(a, b).prefix { $0 == $1 }.count
        let suffix = zip(a.dropFirst(prefix).reversed(), b.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
        let x = Array(a[prefix..<(a.count - suffix)]), y = Array(b[prefix..<(b.count - suffix)])

        // lcs[i][j]: the longest common subsequence of x[i...] and y[j...].
        var lcs = [[Int32]](repeating: [Int32](repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in stride(from: x.count - 1, through: 0, by: -1) {
            for j in stride(from: y.count - 1, through: 0, by: -1) {
                lcs[i][j] = x[i] == y[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var middle: [Op] = []
        var i = 0, j = 0
        while i < x.count || j < y.count {
            if i < x.count, j < y.count, x[i] == y[j] {
                middle.append(Op(old: x[i], new: y[j])); i += 1; j += 1
            } else if j == y.count || (i < x.count && lcs[i + 1][j] >= lcs[i][j + 1]) {
                middle.append(Op(old: x[i], new: nil)); i += 1
            } else {
                middle.append(Op(old: nil, new: y[j])); j += 1
            }
        }
        let same = { (line: Line) in Op(old: line, new: line) }
        return a.prefix(prefix).map(same) + middle + a.suffix(suffix).map(same)
    }
}
