// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import Testing
@testable import EditRunKit

/// Where the compiler's errors land once a preview has been rewritten.
@Suite struct PreviewDiagnosticsTests {
    private func rewrite(_ source: String) -> PreviewRewrite { PreviewRewriter.rewrite(source, blocks: PreviewScanner.scan(source)) }

    private func error(_ line: Int, _ column: Int, _ message: String = "no", file: String? = "App.swift") -> Diagnostic {
        Diagnostic(file: file, line: line, column: column, severity: .error, message: message)
    }

    /// 1-based line and UTF-8 column of `needle`, as the compiler counts them.
    private func position(of needle: String, in text: String) throws -> (line: Int, column: Int) {
        let before = Array(text[..<(try #require(text.range(of: needle))).lowerBound].utf8)
        return (before.count { $0 == Ascii.newline } + 1, before.count - (before.lastIndex(of: Ascii.newline) ?? -1))
    }

    @Test("an error lands on the code that caused it", arguments: [
        "#Preview(\"Card\") { Text(\"a\").nope() }",
        "import SwiftUI\n#Preview(\"Card\") {\n    Text(\"a\").nope()\n}",
        "#Preview(\"é\") { Text(\"é\").nope() }",
        "#Preview { @Previewable @State var n = 0; Text(\"a\").nope() }",
        "#Preview { @Previewable @State var n = nope }",
        "#Preview { @Previewable @State var n = 0\n Text(\"a\").nope() }",
        "#Preview(\n  \"A\") { Text(\"a\").nope() }",
        "#Preview(\r\n  \"A\") { Text(\"a\").nope() }\r\n",
        "#Preview { A() }; let x = nope",
        "#Preview { A() }; #Preview { B().nope() }",
        "#Preview { A() }\nlet x = nope",
        "let x = nope",
    ])
    func mapsBack(source: String) throws {
        let result = rewrite(source)
        let reported = try position(of: "nope", in: result.text), wanted = try position(of: "nope", in: source)
        #expect(result.mapDiagnostics([error(reported.line, reported.column)], file: "App.swift") == [error(wanted.line, wanted.column)])
    }

    @Test func theReportedCardCaseIsColumn30() throws {
        let result = rewrite("#Preview(\"Card\") { Text(\"a\").nope() }")
        let reported = try position(of: "nope", in: result.text)
        #expect(result.mapDiagnostics([error(reported.line, reported.column)], file: "App.swift").map(\.column) == [30])
    }

    @Test func anErrorInGeneratedCodeLandsOnThePreview() throws {
        let result = rewrite("import SwiftUI\n  #Preview { A() }")
        let reported = try position(of: GuestPreviewMain.makeRoot, in: result.text)
        #expect(result.mapDiagnostics([error(reported.line, reported.column)], file: "App.swift") == [error(2, 3)])
    }

    @Test("a body that isn't a view is named as that, not by our function", arguments: [
        "ambiguous use of '__appwrightPreview'", "no exact matches in call to global function '__appwrightPreview'",
        "global function '__appwrightPreview' requires that 'Int' conform to 'View'",
    ])
    func namesNonViews(message: String) throws {
        let result = rewrite("#Preview { let x = 1; x }")
        let reported = try position(of: GuestPreviewMain.makeRoot, in: result.text)
        let internals = Diagnostic(file: "App.swift", line: 1, column: reported.column, severity: .error, message: message, notes: ["found this candidate"])
        // Said twice by the compiler, once to the user.
        #expect(result.mapDiagnostics([internals, internals], file: "App.swift") == [error(1, 1, "This preview doesn't return a view.")])
    }

    @Test func otherErrorsKeepTheirMessageAndNotes() {
        let own = Diagnostic(file: "App.swift", line: 2, column: 1, severity: .error, message: "cannot find 'Tex' in scope", notes: ["a note"])
        #expect(rewrite("#Preview {\nTex }").mapDiagnostics([own, own], file: "App.swift") == [own, own])
    }

    @Test func otherFilesAndPositionsOutsideTheFileAreLeftAlone() {
        let others = [error(1, 90, file: "Other.swift"), error(0, 0, file: nil), error(9, 4), error(1, 0)]
        #expect(rewrite("#Preview { A() }").mapDiagnostics(others, file: "App.swift") == others)
    }

    private static let noDiagnostic = "failed to produce diagnostic for expression; please submit a bug report (https://swift.org/contributing/#reporting-bugs)"

    @Test("a body the compiler can't even diagnose is named as not a view", arguments: ["{ 1 }", "{ return }"])
    func namesUndiagnosableBodies(body: String) throws {
        let result = rewrite("#Preview \(body)")
        let reported = try position(of: body == "{ 1 }" ? "1" : "return", in: result.text)
        let mapped = result.mapDiagnostics([error(reported.line, reported.column, Self.noDiagnostic)], file: "App.swift")
        #expect(mapped.map(\.message) == ["This preview doesn't return a view."])
    }

    @Test func theSameTextOutsideAPreviewStaysAsIs() throws {
        let result = rewrite("#Preview { A() }\nlet x = nope")
        let reported = try position(of: "nope", in: result.text)
        let own = error(reported.line, reported.column, Self.noDiagnostic)
        #expect(result.mapDiagnostics([own], file: "App.swift").map(\.message) == [Self.noDiagnostic])
    }
}
