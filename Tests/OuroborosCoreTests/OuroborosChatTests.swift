// SPDX-License-Identifier: Apache-2.0
import AgentKit
import AgentKitUI
import Foundation
import Testing
@testable import OuroborosCore

/// The editor's chat as the session builds it (the self-editing policy and prompt, its host, AgentKitUI's view model),
/// sent a request the way the sheet's composer sends one.
@MainActor
struct OuroborosChatTests {
    private struct Builds: AgentBuilding {
        func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
    }

    private static let model = ModelMetadataTable.resolve(provider: .anthropic, id: ModelMetadataTable.newestOpusID)

    /// A red-title edit: write ContentView.swift and build, then say so.
    private static let script = OuroborosE2EScript(requests: [
        .init(prompt: "make it red", turns: [
            .init(tools: [.init(name: "write_file", input: .object(["name": .string("ContentView.swift"),
                                                                   "contents": .string("struct ContentView {}\n")])),
                          .init(name: OuroborosE2EScript.buildToolName, input: .object([:]))],
                  build: .change),
            .init(text: "The title is red."),
        ]),
    ])

    @Test func aSentRequestFinishesAndItsTurnShowsOnlyWhatWasTyped() async throws {
        let folder = try TempDirectory()
        let store = ProjectStore(root: folder.url)
        let project = try store.create(name: "Demo")
        let backend = ScriptedBackend(Self.script.turns(model: Self.model.id).map { .turn($0) })
        let host = OuroborosChatHost(chosenModel: { Self.model }, resolveModel: { _ in Self.model }, hasKey: { _ in true },
                                       openSettings: {}, requestKey: { _ in }, didFinish: {}, chat: { nil })
        let model = OuroborosChat.makeModel(store: store, projectID: project.id, builder: Builds(),
                                              isKnownSymbol: { _ in true }, backend: { _ in backend },
                                              resolveModel: { _, _ in Self.model }, identity: AgentIdentity(),
                                              systemPrompt: OuroborosAgentPrompt.system(rootName: "ContentView", appName: "Demo"),
                                              host: host)

        #expect(model.send("make it red", staged: []))
        await model.waitForRequest()

        #expect(model.chat.thread?.requests.map(\.outcome) == ["succeeded"])
        #expect(model.userTurns.map(\.prompt) == ["make it red"])
        // The model was sent more than the bubble shows: AgentKit's file list rides along with the prompt.
        let sent = model.chat.thread?.messages.first?.content.compactMap { block -> String? in
            if case .text(let text) = block { text } else { nil }
        }.joined() ?? ""
        #expect(sent.contains("make it red") && sent != "make it red")
    }

    /// Streams a line of text, then waits for `release()` before it ends the turn.
    private final class PausingBackend: AgentBackend, @unchecked Sendable {
        private let gate = AsyncStream<Void>.makeStream()
        let text: String

        init(text: String) { self.text = text }

        func release() { gate.continuation.yield() }

        func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
                  onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
            onDelta(.text(text))
            for await _ in gate.stream { break }
            return AgentTurn(content: [.text(text)], stopReason: .endTurn, usage: TokenUsage(), servedModel: "m")
        }
    }

    @Test func streamedTextReachesTheTranscriptWhileARequestRuns() async throws {
        let folder = try TempDirectory()
        let store = ProjectStore(root: folder.url)
        let project = try store.create(name: "Demo")
        let backend = PausingBackend(text: "Thinking it over.")
        let host = OuroborosChatHost(chosenModel: { Self.model }, resolveModel: { _ in Self.model }, hasKey: { _ in true },
                                       openSettings: {}, requestKey: { _ in }, didFinish: {}, chat: { nil })
        let model = OuroborosChat.makeModel(store: store, projectID: project.id, builder: Builds(),
                                              isKnownSymbol: { _ in true }, backend: { _ in backend },
                                              resolveModel: { _, _ in Self.model }, identity: AgentIdentity(),
                                              systemPrompt: "", host: host)

        #expect(model.send("hello", staged: []))
        // The delta hops to the main actor; give it a bounded number of turns to land.
        for _ in 0..<1_000 where model.stream.text.isEmpty { await Task.yield() }

        #expect(model.stream.text.contains("Thinking it over."))
        backend.release()
        await model.waitForRequest()
    }
}
