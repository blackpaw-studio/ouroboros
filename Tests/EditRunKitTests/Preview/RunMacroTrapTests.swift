// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import Testing
@testable import EditRunKit

/// App and tests builds refuse half-typed code that would crash the compiler or a macro plugin in this process.
@Suite struct RunMacroTrapTests {
    private static let untyped = "import SwiftUI\nstruct V: View {\n  @State var name\n  var body: some View { Text(\"\") }\n}\n"
    private static let unclosed = "import SwiftUI\n#Preview {\n  Text(\"\")\n"

    private func snapshot(app: String, test: String? = nil, mode: BuildMode) throws -> [URL] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RunMacroTrapTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let project = try store.create(name: "Tips")
        try store.replaceSources(of: project.id, with: [(name: "App.swift", contents: app)])
        if let test {
            let dir = store.directory(project.id).appendingPathComponent(BuildMode.testsFolder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(test.utf8).write(to: dir.appendingPathComponent("TipTests.swift"))
        }
        return try store.snapshotSources(of: project.id, to: root.appendingPathComponent("snap"), mode: mode)
    }

    private func error(_ message: String, file: String, line: Int, column: Int = 1) -> PreviewSnapshotError {
        .halfTyped([Diagnostic(file: file, line: line, column: column, severity: .error, message: message)])
    }

    @Test(arguments: [BuildMode.app, .tests])
    func anUntypedStateIsACompileErrorInAppSources(mode: BuildMode) {
        let found = #expect(throws: PreviewSnapshotError.self) { try snapshot(app: Self.untyped, mode: mode) }
        guard case .halfTyped(let errors) = found else { Issue.record("not halfTyped"); return }
        #expect(errors.map(\.file) == ["App.swift"])
        #expect(errors.map(\.line) == [3])
        #expect(errors.map(\.message) == [MacroTraps.untypedMessage])
    }

    @Test(arguments: [BuildMode.app, .tests])
    func anUnclosedPreviewIsACompileErrorInAppSources(mode: BuildMode) {
        #expect(throws: error(MacroTraps.unclosedMessage, file: "App.swift", line: 2)) { try snapshot(app: Self.unclosed, mode: mode) }
    }

    @Test func aTestFileIsGuardedInATestsBuild() {
        let found = #expect(throws: PreviewSnapshotError.self) {
            try snapshot(app: "import SwiftUI\n", test: Self.unclosed, mode: .tests)
        }
        guard case .halfTyped(let errors) = found else { Issue.record("not halfTyped"); return }
        #expect(errors.map(\.file) == ["\(BuildMode.testsFolder)/TipTests.swift"])
        #expect(errors.map(\.line) == [2])
    }

    @Test func aTestFileIsNotScannedInAnAppBuild() throws {
        #expect(try snapshot(app: "import SwiftUI\n", test: Self.unclosed, mode: .app).count == 1)
    }

    @Test func validCodeStillBuilds() throws {
        let valid = "import SwiftUI\nstruct V: View {\n  @State var name = \"\"\n  var body: some View { Text(name) }\n}\n#Preview { V() }\n"
        #expect(try snapshot(app: valid, mode: .app).count == 1)
    }
}
