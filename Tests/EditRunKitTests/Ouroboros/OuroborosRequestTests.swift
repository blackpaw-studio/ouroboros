// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import Testing
@testable import EditRunKit

@MainActor @Suite struct OuroborosRequestTests {
    private final class Builder: AgentBuilding, @unchecked Sendable {
        func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
    }

    private static let stop = ScriptedBackend.Step.turn(
        AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "scripted"))

    /// What the runner itself sends first for `prompt`, for a project holding one file.
    private func runnersFirstMessage(_ prompt: String, prefix: AgentPrefix) async throws -> ([AgentMessage], [String]) {
        let store = OuroborosAgentSetup.store(root: FileManager.default.temporaryDirectory.appendingPathComponent("Req-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.root) }
        let project = try store.create(name: "Calc", template: .supplied, files: [("Keys.swift", "x")])
        let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: Builder(), isKnownSymbol: { _ in true })
        let runner = AgentRunner(backend: ScriptedBackend([Self.stop]), executor: executor, model: .opus, prefix: prefix)
        await runner.run(prompt: prompt)
        return (Array(runner.messages.prefix(1)), executor.fileNames())
    }

    /// Catches drift if AgentKit changes how it seeds a request.
    @Test func withoutAttachmentsTheFirstMessageIsWhatTheRunnerWouldSend() async throws {
        let prefix = OuroborosAgentSetup.prefix()
        let (sent, files) = try await runnersFirstMessage("add a tip key", prefix: prefix)
        #expect(OuroborosRequest.firstMessages(prompt: "add a tip key", files: files, attachments: [], seedLead: prefix.prompt.seedLead) == sent)
    }

    @Test func attachmentsComeBeforeTheText() {
        let ref = AttachmentRef(name: "logo.png", kind: .image, bytes: 10)
        let messages = OuroborosRequest.firstMessages(prompt: "use this", files: ["Keys.swift"], attachments: [ref],
                                                      seedLead: OuroborosPrompt.seedLead)
        #expect(messages.count == 1 && messages[0].role == .user)
        #expect(messages[0].content.count == 2)
        #expect(messages[0].content.first == .attachment(ref))
        guard case .text(let text)? = messages[0].content.last else { Issue.record("no text"); return }
        #expect(text.contains("use this") && text.contains("- Keys.swift"))
    }
}
