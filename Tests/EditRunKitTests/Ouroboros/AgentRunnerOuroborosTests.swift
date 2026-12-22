// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

private final class StubBuilder: AgentBuilding, @unchecked Sendable {
    private(set) var builds = 0
    func build(projectID: UUID) async -> AgentBuildResult { builds += 1; return .succeeded }
}

private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func turn(_ stop: StopReason, _ content: [ContentBlock]) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: content, stopReason: stop, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}

@MainActor @Suite struct AgentRunnerOuroborosTests {
    private func make(_ steps: [ScriptedBackend.Step], prefix: AgentPrefix, builder: StubBuilder = StubBuilder(),
                      packages: (any AgentPackageManaging)? = nil)
        throws -> (AgentRunner, ScriptedBackend, ProjectStore, Project) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OuroborosRunner-\(UUID().uuidString)")
        let store = OuroborosAgentSetup.store(root: root)
        let project = try store.create(name: "Calc")
        let backend = ScriptedBackend(steps)
        let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: builder, isKnownSymbol: { _ in true }, packages: packages)
        let runner = AgentRunner(backend: backend, executor: executor, model: .opus, prefix: prefix)
        return (runner, backend, store, project)
    }

    @Test func theRequestListsOnlyTheFifteenTools() async throws {
        let (runner, backend, _, _) = try make([turn(.endTurn, [.text("hi")])], prefix: OuroborosAgentSetup.prefix())
        await runner.run(prompt: "p")
        #expect(backend.requests.first?.tools.count == 15)
        #expect(backend.requests.first?.system == OuroborosAgentSetup.prefix().system)
    }

    @Test func anImageAndABuildSettingAreWrittenNotRefused() async throws {
        let steps = [turn(.toolUse, [call("a1", "write_asset", #"{"name":"tips.json","contents":"[1]"}"#),
                                     call("a2", "set_build_setting", #"{"key":"custom_flags","value":"TIPS"}"#)]),
                     turn(.endTurn, [.text("ok")])]
        let (runner, _, store, project) = try make(steps, prefix: OuroborosAgentSetup.prefix())
        await runner.run(prompt: "p")
        #expect(store.assetStore(for: project.id).list().map(\.name) == ["tips.json"])
        #expect(try store.load(project.id).build.customFlags == ["TIPS"])
    }

    @Test func aDownloadIsRefusedWhileOutsideContentIsOff() async throws {
        let steps = [turn(.toolUse, [call("d1", "download_asset", #"{"url":"https://example.com/a.png","name":"a.png"}"#)]),
                     turn(.endTurn, [.text("ok")])]
        let (runner, backend, store, project) = try make(steps, prefix: OuroborosAgentSetup.prefix())
        await runner.run(prompt: "p")
        guard case .toolResult(_, let text, let isError, _, _)? = backend.requests[1].messages.last?.content.first else { Issue.record("no result"); return }
        #expect(isError && text.contains("Unknown tool \"download_asset\""))
        #expect(store.assetStore(for: project.id).list().isEmpty)
    }

    @Test func theSeedAsksForAChangeNotANewApp() async throws {
        let (runner, backend, _, _) = try make([turn(.endTurn, [.text("hi")])], prefix: OuroborosAgentSetup.prefix())
        await runner.run(prompt: "add a tip key")
        guard case .text(let seed) = backend.requests[0].messages[0].content[0] else { Issue.record("not text"); return }
        #expect(!seed.contains("Build this iOS app"))
        #expect(seed.hasPrefix("Change the existing calculator"))
        #expect(seed.contains("add a tip key") && seed.contains("ContentView.swift"))
    }
}
