// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation
import Testing
@testable import OuroborosCore

struct OuroborosE2EScriptTests {
    /// An unmodified build, then an edit_file that breaks and a fix, then a reply: the shape an app's script takes.
    private static let json = """
    {"requests": [
      {"prompt": "Build the app as it is.", "turns": [
        {"build": "change", "tools": [{"name": "build", "input": {}}]},
        {"text": "Built."}]},
      {"prompt": "Make the badges bigger.", "turns": [
        {"build": "broken", "tools": [
          {"name": "edit_file", "input": {"name": "Row.swift", "edits": [{"old_text": "a", "new_text": "b", "replace_all": false}]}},
          {"name": "build", "input": {}}]},
        {"build": "fix", "tools": [{"name": "write_file", "input": {"name": "Row.swift", "contents": "x"}}, {"name": "build", "input": {}}]},
        {"text": "Done."}]}
    ]}
    """

    @Test func aScriptNamesItsBuildsInOrder() throws {
        let script = try OuroborosE2EScript.decode(Data(Self.json.utf8))

        #expect(script.buildKinds == [.change, .broken, .fix])
        #expect(script.requiredEditsOnScreen == 2)
    }

    @Test func eachTurnBecomesOneBackendTurnWithItsToolCalls() throws {
        let script = try OuroborosE2EScript.decode(Data(Self.json.utf8))

        let turns = script.requests[1].turns.map { $0.agentTurn(id: "r2", model: "m") }

        guard case .toolUse(let id, let name, let input, let raw) = turns[0].content.first else {
            Issue.record("the first block isn't a tool call: \(turns[0].content)")
            return
        }
        #expect(name == "edit_file")
        #expect(id == "r2-1")
        #expect(input?["name"] == .string("Row.swift"))
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)) == input)
        #expect(turns[0].stopReason == .toolUse)
        #expect(turns[2].content == [.text("Done.")])
        #expect(turns[2].stopReason == .endTurn)
    }

    @Test func toolCallIDsAreUniqueAcrossTheWholeScript() throws {
        let script = try OuroborosE2EScript.decode(Data(Self.json.utf8))

        let ids = script.turns(model: "m").flatMap(\.content).compactMap { block -> String? in
            if case .toolUse(let id, _, _, _) = block { return id }
            return nil
        }

        #expect(ids.count == 5)
        #expect(Set(ids).count == ids.count)
    }

    @Test func aTurnThatSaysItBuildsButCallsNoBuildIsRefused() {
        let json = #"{"requests": [{"prompt": "p", "turns": [{"build": "change", "tools": [{"name": "read_file", "input": {"name": "A.swift"}}]}]}]}"#

        #expect(throws: OuroborosE2EScript.Invalid.self) { try OuroborosE2EScript.decode(Data(json.utf8)) }
    }

    @Test func aBuildCallWithoutAKindIsRefused() {
        let json = #"{"requests": [{"prompt": "p", "turns": [{"tools": [{"name": "build", "input": {}}]}]}]}"#

        #expect(throws: OuroborosE2EScript.Invalid.self) { try OuroborosE2EScript.decode(Data(json.utf8)) }
    }

    @Test func aTurnWithBothTextAndToolsIsRefused() {
        let json = #"{"requests": [{"prompt": "p", "turns": [{"text": "t", "tools": [{"name": "list_files", "input": {}}]}]}]}"#

        #expect(throws: OuroborosE2EScript.Invalid.self) { try OuroborosE2EScript.decode(Data(json.utf8)) }
    }
}
