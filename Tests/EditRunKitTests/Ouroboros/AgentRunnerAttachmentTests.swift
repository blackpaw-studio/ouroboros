// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import Testing
@testable import EditRunKit

/// An edit's attachments, from the first message to the model and through `add_to_app`.
@MainActor @Suite struct AgentRunnerAttachmentTests {
    private final class Builder: AgentBuilding, @unchecked Sendable {
        func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
    }

    /// A one-pixel PNG.
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
        .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
    }
    private func turn(_ stop: StopReason, _ content: [ContentBlock]) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: content, stopReason: stop, usage: TokenUsage(), servedModel: "scripted"))
    }

    /// A project whose `Attachments/` holds `files`, and a runner that expands them as the host's does (with a fake encoder).
    private func make(_ steps: [ScriptedBackend.Step], attaching files: [String: Data], model: AgentModel = .opus)
        throws -> (runner: AgentRunner, backend: ScriptedBackend, store: ProjectStore, project: Project, refs: [AttachmentRef]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AttachRunner-\(UUID().uuidString)")
        let store = OuroborosAgentSetup.store(root: root)
        let project = try store.create(name: "Calc")
        let folder = store.attachmentStore(for: project.id)
        try FileManager.default.createDirectory(at: folder.directory, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: folder.directory.appendingPathComponent(name)) }
        let backend = ScriptedBackend(steps)
        let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: Builder(), isKnownSymbol: { _ in true })
        let runner = AgentRunner(backend: backend, executor: executor, model: model, prefix: OuroborosAgentSetup.prefix(),
                                 attachments: AttachmentExpander(store: folder, reencoder: FakeImageReencoder()))
        return (runner, backend, store, project, folder.list())
    }

    private func start(_ runner: AgentRunner, attaching refs: [AttachmentRef]) async {
        await runner.run(messages: OuroborosRequest.firstMessages(prompt: "use this", files: runner.projectFileNames(), attachments: refs,
                                                                  seedLead: OuroborosPrompt.seedLead), prompt: "use this")
    }

    private func isImage(_ block: ContentBlock) -> Bool {
        if case .opaque(let json) = block { Self.holdsImage(json) } else { false }
    }

    /// A picture is an image block itself, or inside a tool result's content.
    private static func holdsImage(_ json: JSONValue) -> Bool {
        if json["type"]?.stringValue == "image" { return true }
        if case .array(let parts)? = json["content"] { return parts.contains(where: holdsImage) }
        return false
    }

    @Test func anAttachedImageReachesTheModelAsAnImage() async throws {
        let (runner, backend, _, _, refs) = try make([turn(.endTurn, [.text("ok")])], attaching: ["bg.png": Self.png])
        await start(runner, attaching: refs)
        let content = try #require(backend.requests.first?.messages.first?.content)
        #expect(content.contains(where: isImage))
        #expect(!content.contains { if case .attachment = $0 { true } else { false } }, "the reference was expanded")
    }

    @Test func aModelWithoutImagesGetsTheNotShownNote() async throws {
        var blind = AgentModel.opus
        blind.supportsImages = false
        let (runner, backend, _, _, refs) = try make([turn(.endTurn, [.text("ok")])], attaching: ["bg.png": Self.png], model: blind)
        await start(runner, attaching: refs)
        let content = try #require(backend.requests.first?.messages.first?.content)
        #expect(!content.contains(where: isImage))
        #expect(content.contains { if case .text(let text) = $0 { text.contains(AttachmentExpander.noImageNote) } else { false } })
    }

    @Test func aTextAttachmentArrivesAsText() async throws {
        let (runner, backend, _, _, refs) = try make([turn(.endTurn, [.text("ok")])], attaching: ["notes.txt": Data("tip is 18%".utf8)])
        await start(runner, attaching: refs)
        let content = try #require(backend.requests.first?.messages.first?.content)
        #expect(content.contains { if case .text(let text) = $0 { text.contains("notes.txt") && text.contains("tip is 18%") } else { false } })
    }

    @Test func theModelCanSeeAnAttachmentAgainWithViewAttachment() async throws {
        let steps = [turn(.toolUse, [call("v1", "view_attachment", #"{"name":"bg.png"}"#)]), turn(.endTurn, [.text("ok")])]
        let (runner, backend, _, _, refs) = try make(steps, attaching: ["bg.png": Self.png])
        await start(runner, attaching: refs)
        let result = try #require(backend.requests.dropFirst().first?.messages.last?.content.first)
        #expect(isImage(result), "the tool result carries the picture")
    }

    /// The image is the person's own: copying it into the calculator brings nothing in from outside.
    @Test func copyingAnAttachmentIntoTheAppIsNotOutsideContent() async throws {
        let steps = [turn(.toolUse, [call("a1", "add_to_app", #"{"attachment":"bg.png","as":"Background.png"}"#)]), turn(.endTurn, [.text("ok")])]
        let (runner, _, store, project, refs) = try make(steps, attaching: ["bg.png": Self.png])
        await start(runner, attaching: refs)
        #expect(store.assetStore(for: project.id).list().map(\.name) == ["Background.png"])
        #expect(runner.log.contains { if case .addedToApp = $0.kind { true } else { false } })
        #expect(OutsideContent(log: runner.log).isEmpty)
    }
}
