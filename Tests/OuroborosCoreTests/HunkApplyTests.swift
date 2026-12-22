// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

struct HunkApplyTests {
    private func lines(_ range: ClosedRange<Int>, _ change: [Int: String] = [:]) -> String {
        range.map { change[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
    }

    private func modified(_ bundled: String, _ edited: String) -> FileChange {
        .modified(path: "App/A.swift", bundled: bundled, edited: edited)
    }

    // MARK: Modified

    @Test func aBaseThatStillMatchesTheBundledFileTakesTheEditAsIs() {
        let bundled = lines(1...10), edited = lines(1...10, [5: "five"])

        #expect(HunkApply.apply(modified(bundled, edited), base: bundled) == .write(edited))
    }

    @Test func aMovedBaseTakesCleanHunksAtTheirNewOffset() {
        let bundled = lines(1...30)
        let edited = lines(1...30, [5: "five", 25: "twenty-five"])
        // The base branch added two lines at the top and changed line 15, far from both hunks.
        let base = "// header\n// more\n" + lines(1...30, [15: "fifteen on develop"])

        let outcome = HunkApply.apply(modified(bundled, edited), base: base)

        #expect(outcome == .write("// header\n// more\n" + lines(1...30, [5: "five", 15: "fifteen on develop", 25: "twenty-five"])))
    }

    @Test func aBaseThatAlreadyHasTheEditedFileIsUnchanged() {
        let bundled = lines(1...10), edited = lines(1...10, [5: "five"])

        #expect(HunkApply.apply(modified(bundled, edited), base: edited) == .unchanged)
        #expect(HunkApply.apply(modified("a\nb\n", "a\nb\nX\n"), base: "a\nb\nX\n") == .unchanged)
        #expect(HunkApply.apply(modified("import A\n", "import B\nimport A\n"), base: "import B\nimport A\n") == .unchanged)
    }

    @Test func aBaseThatChangedAHunksContextIsAConflict() {
        let bundled = lines(1...10), edited = lines(1...10, [5: "five"])
        let base = lines(1...10, [6: "six on develop"])

        #expect(HunkApply.apply(modified(bundled, edited), base: base) == .conflict)
    }

    @Test func aHunkThatMatchesTwiceIsAConflict() {
        let block = "a\nb\nc\nd\ne\nf\ng\n"
        let bundled = "top\n" + block + "bottom\n"
        let edited = bundled.replacingOccurrences(of: "d\n", with: "D\n")
        let base = "top\n" + block + "// separator\n" + block + "bottom\n"

        #expect(HunkApply.apply(modified(bundled, edited), base: base) == .conflict)
    }

    @Test func aFileDeletedOnTheBaseIsAConflict() {
        #expect(HunkApply.apply(modified("a\n", "b\n"), base: nil) == .conflict)
    }

    @Test func aMissingFinalNewlineOnlyMatchesTheEndOfTheBase() {
        let bundled = "1\n2\n3\n4\na\nb\nc\nd", edited = "1\n2\n3\n4\na\nb\nc\nD"

        #expect(HunkApply.apply(modified(bundled, edited), base: "top\n" + bundled) == .write("top\n" + edited))
        #expect(HunkApply.apply(modified(bundled, edited), base: bundled + "\n") == .conflict)
    }

    @Test func droppingTheFinalNewlineNeverLandsMidFile() {
        let bundled = "1\n2\n3\n4\na\nb\n", edited = "1\n2\n3\n4\na\nb"

        #expect(HunkApply.apply(modified(bundled, edited), base: bundled + "c\n") == .conflict)
        #expect(HunkApply.apply(modified(bundled, edited), base: "top\n" + bundled) == .write("top\n" + edited))
    }

    @Test func hunksSpliceInOrderWhenTheyChangeLineCounts() {
        let bundled = lines(1...40)
        let edited = lines(1...40, [3: "three\nthree and a half", 20: "twenty", 37: "x"])
            .replacingOccurrences(of: "line 30\n", with: "")
        // The base branch added a line between the hunks, which moves the later ones.
        let onDevelop = { (text: String) in text.replacingOccurrences(of: "line 12\n", with: "line 12\nnew on develop\n") }

        #expect(HunkApply.apply(modified(bundled, edited), base: onDevelop(bundled)) == .write(onDevelop(edited)))
    }

    // MARK: Anchors at the ends of the file

    @Test func anAppendTheBaseAlreadyHasIsNotAddedTwice() {
        let bundled = "a\nb\n", edited = "a\nb\nX\n"

        #expect(HunkApply.apply(modified(bundled, edited), base: "a\nb\nX\n") != .write("a\nb\nX\nX\n"))
        #expect(HunkApply.apply(modified(bundled, edited), base: "a\nb\nX\nY\n") == .conflict)
    }

    @Test func aHunkThatEndsTheFileEndsTheBase() {
        let bundled = lines(1...10), edited = lines(1...10) + "X\n"

        #expect(HunkApply.apply(modified(bundled, edited), base: "top\n" + bundled) == .write("top\n" + edited))
        #expect(HunkApply.apply(modified(bundled, edited), base: bundled + "tail\n") == .conflict)
    }

    @Test func anImportTheBaseAlreadyHasAtTheTopIsNotAddedTwice() {
        let bundled = "import A\n" + lines(1...10), edited = "import B\n" + bundled
        // The base branch changed a line far from the top, so it isn't simply the edited file.
        let develop = "import A\n" + lines(1...10, [9: "nine on develop"])

        #expect(HunkApply.apply(modified(bundled, edited), base: "import B\n" + develop) == .conflict)
        #expect(HunkApply.apply(modified(bundled, edited), base: develop) == .write("import B\n" + develop))
    }

    @Test func aHunkThatStartsTheFileStartsTheBase() {
        let bundled = lines(1...10), edited = lines(1...10, [1: "one"])

        #expect(HunkApply.apply(modified(bundled, edited), base: "// header\n" + bundled) == .conflict)
        #expect(HunkApply.apply(modified(bundled, edited), base: bundled + "tail\n") == .write(edited + "tail\n"))
    }

    // MARK: Added and deleted

    @Test func anAddedFileIsWrittenWhenAbsentAndLeftWhenIdentical() {
        let added = FileChange.added(path: "App/New.swift", contents: "new\n")

        #expect(HunkApply.apply(added, base: nil) == .write("new\n"))
        #expect(HunkApply.apply(added, base: "new\n") == .unchanged)
        #expect(HunkApply.apply(added, base: "other\n") == .conflict)
    }

    @Test func aDeletedFileIsRemovedOnlyWhenTheBaseStillMatches() {
        let deleted = FileChange.deleted(path: "App/Old.swift", bundled: "old\n")

        #expect(HunkApply.apply(deleted, base: "old\n") == .delete)
        #expect(HunkApply.apply(deleted, base: nil) == .unchanged)
        #expect(HunkApply.apply(deleted, base: "changed\n") == .conflict)
    }
}
