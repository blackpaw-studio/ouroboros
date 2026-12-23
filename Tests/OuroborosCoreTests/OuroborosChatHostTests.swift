// SPDX-License-Identifier: Apache-2.0
import AgentKit
import AgentKitUI
import EditRunKit
import Foundation
import Testing
@testable import OuroborosCore

/// The editor's chat host, driven through AgentKitUI's view model the way the sheet drives it.
@MainActor
struct OuroborosChatHostTests {
    private static let chosen = ModelMetadataTable.resolve(provider: .openai, id: "gpt-chosen")

    /// What the host's closures saw.
    @MainActor
    final class Calls {
        var keyRequests: [ModelProvider] = []
        var finished = 0
        var settingsOpened = 0
    }

    private struct FixedBuild: AgentBuilding {
        let result: AgentBuildResult
        func build(projectID: UUID) async -> AgentBuildResult { result }
    }

    /// The host is made before its chat, as in the session.
    @MainActor
    private final class ChatBox { weak var model: AgentChatViewModel? }

    /// A chat on a fresh project with `backend`, its host and the view model the sheet would show.
    @MainActor
    private struct Fixture {
        let folder: TempDirectory
        let calls = Calls()
        let host: OuroborosChatHost
        let model: AgentChatViewModel

        init(hasKey: Bool, isScripted: Bool = false, backend: any AgentBackend = ScriptedBackend([]),
             build: AgentBuildResult = .succeeded) throws {
            folder = try TempDirectory()
            let store = ProjectStore(root: folder.url)
            let project = try store.create(name: "Demo")
            let chat = AgentChat(store: store, projectID: project.id, builder: FixedBuild(result: build), isKnownSymbol: { _ in true },
                                 backend: { _ in backend })
            let calls = calls, box = ChatBox()
            host = OuroborosChatHost(chosenModel: { OuroborosChatHostTests.chosen },
                                       resolveModel: { ModelMetadataTable.resolve(provider: $0.provider, id: $0.id) },
                                       hasKey: { _ in hasKey }, isScripted: isScripted,
                                       openSettings: { calls.settingsOpened += 1 },
                                       requestKey: { calls.keyRequests.append($0) },
                                       didFinish: { calls.finished += 1 }, chat: { box.model })
            model = AgentChatViewModel(chat: chat, host: host, store: store, projectID: project.id)
            box.model = model
        }
    }

    private static func answer(_ text: String) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: [.text(text)], stopReason: .endTurn, usage: TokenUsage(), servedModel: chosen.id))
    }

    @Test func aNewChatUsesTheChosenModel() throws {
        let fixture = try Fixture(hasKey: true)

        fixture.model.newChat()

        #expect(fixture.model.chat.thread?.model == Self.chosen.id)
        #expect(fixture.model.chat.thread?.provider == Self.chosen.provider)
    }

    @Test func aRequestWithoutAKeyAsksForOneAndDoesNotStart() throws {
        let fixture = try Fixture(hasKey: false)

        let started = fixture.model.send("make it red", staged: [])

        #expect(!started)
        #expect(fixture.model.needsKey)
        #expect(fixture.calls.keyRequests == [Self.chosen.provider])
        #expect(!fixture.model.isRunning)
    }

    @Test func aFinishedRequestCallsDidFinishOnce() async throws {
        let fixture = try Fixture(hasKey: true, backend: ScriptedBackend([Self.answer("Done.")]))

        #expect(fixture.model.send("make it red", staged: []))
        await fixture.model.waitForRequest()

        #expect(fixture.calls.finished == 1)
        #expect(!fixture.model.isRunning)
    }

    @Test func aScriptedBackendCountsAsKeyed() async throws {
        let fixture = try Fixture(hasKey: false, isScripted: true, backend: ScriptedBackend([Self.answer("Done.")]))

        #expect(fixture.host.hasKey(for: ModelRef(provider: .anthropic, id: "any")))
        #expect(fixture.model.send("make it red", staged: []))
        await fixture.model.waitForRequest()

        #expect(fixture.calls.keyRequests.isEmpty)
        #expect(fixture.calls.finished == 1)
    }

    // MARK: An edit that compiled but isn't on screen

    /// The agent writes a file and builds once, then says so.
    private static func edit() -> ScriptedBackend {
        let script = OuroborosE2EScript(requests: [.init(prompt: "make it red", turns: [
            .init(tools: [.init(name: "write_file", input: .object(["name": .string("ContentView.swift"),
                                                                   "contents": .string("struct ContentView {}\n")])),
                          .init(name: OuroborosE2EScript.buildToolName, input: .object([:]))],
                  build: .change),
            .init(text: "Done."),
        ])])
        return ScriptedBackend(script.turns(model: chosen.id).map { .turn($0) })
    }

    @Test(arguments: [(ReloadStep.load, "Couldn't load the edit"), (.sign, "Couldn't sign the edit")])
    func aBuildThatStopsAfterTheCompileSaysWhichStepFailedAndWhy(_ step: ReloadStep, _ title: String) async throws {
        let reason = "dlopen(/x/Edit6.dylib, 0x0006): code signature invalid"
        let fixture = try Fixture(hasKey: true, backend: Self.edit(), build: .unavailable(ReloadFailure.reason(step, reason)))

        #expect(fixture.model.send("make it red", staged: []))
        await fixture.model.waitForRequest()

        let notice = try #require(fixture.host.notices.first)
        #expect(notice.hasPrefix(title))
        #expect(notice.contains("compiled"))
        #expect(notice.hasSuffix(reason))
        #expect(fixture.host.notices.count == 1)

        let card = try #require(fixture.model.outcomeSummary)
        #expect(card.title == "Couldn't Load")
        #expect(card.message.contains("compiled"))
        #expect(card.detail == "\(step.rawValue): \(reason)")
    }

    @Test(arguments: [AgentBuildResult.succeeded, .unavailable(ReloadFailure.reason(.compile, "no SDK")),
                      .unavailable("A build is already running")])
    func anyOtherBuildAddsNoNotice(_ build: AgentBuildResult) async throws {
        let fixture = try Fixture(hasKey: true, backend: Self.edit(), build: build)

        #expect(fixture.model.send("make it red", staged: []))
        await fixture.model.waitForRequest()

        #expect(fixture.calls.finished == 1)
        #expect(fixture.host.notices.isEmpty)
    }

    @Test func aNewChatDoesNotInheritTheNotice() async throws {
        let fixture = try Fixture(hasKey: true, backend: Self.edit(), build: .unavailable(ReloadFailure.reason(.load, "refused")))
        #expect(fixture.model.send("make it red", staged: []))
        await fixture.model.waitForRequest()

        fixture.model.newChat()

        #expect(fixture.host.notices.isEmpty)
    }

    @Test func settingsOpenFromTheChat() throws {
        let fixture = try Fixture(hasKey: true)

        #expect(fixture.host.canOpenSettings)
        fixture.host.openSettings()

        #expect(fixture.calls.settingsOpened == 1)
    }
}
