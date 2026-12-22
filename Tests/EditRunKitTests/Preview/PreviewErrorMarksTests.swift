// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
@testable import EditRunKit

/// Which of the lines a failed preview marked in the editor lose their mark, as the pane goes on.
@Suite struct PreviewErrorMarksTests {
    private let here = Diagnostic(file: "A.swift", line: 3, column: 5, severity: .error, message: "cannot find 'x' in scope")
    private let there = Diagnostic(file: "B.swift", line: 9, column: 1, severity: .error, message: "expected '}'")

    private func failed(_ errors: [Diagnostic]) -> PreviewPaneDisplay {
        .init(status: .buildFailed(summary: "", errors: errors), showsGuest: true, isBusy: false)
    }
    private func shown(_ status: PreviewPaneDisplay.Status) -> PreviewPaneDisplay { .init(status: status, showsGuest: true, isBusy: false) }
    private func gone(_ displays: [PreviewPaneDisplay?]) -> [Diagnostic] {
        displays.reduce((marks: PreviewErrorMarks(), gone: [Diagnostic]())) { $0.marks.after($1) }.gone
    }

    /// Tapping an error in another file opens that file, and the pane follows with no errors to list yet.
    @Test("opening another file, pausing or closing the pane keeps them",
          arguments: [.noPreviews, .building, .live, .paused(isOutOfDate: true), .agentWorking] as [PreviewPaneDisplay.Status])
    func kept(status: PreviewPaneDisplay.Status) {
        #expect(gone([failed([here, there]), shown(status)]).isEmpty)
        #expect(gone([failed([here, there]), nil]).isEmpty)
    }

    @Test func aBuildThatWorksTakesThemAllAway() {
        #expect(gone([failed([here, there]), shown(.building), shown(.starting)]) == [here, there])
    }

    @Test func aFailedBuildTakesAwayTheOnesItNoLongerReports() {
        #expect(gone([failed([here, there]), shown(.building), failed([there])]) == [here])
    }
}
