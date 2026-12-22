// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import Testing
@testable import EditRunKit

private final class Builder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

private func ask(_ id: String) -> ScriptedBackend.Step {
    let json = #"{"questions":[{"id":"q1","question":"Which colour?","options":["Red","Blue"],"allow_text":true}]}"#
    return .turn(AgentTurn(content: [.toolUse(id: id, name: "ask_user", input: try? JSONValue.parse(json), rawInput: json)],
                           stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))

/// What the host keeps while a question waits.
@MainActor private final class Shelf {
    private(set) var pending: PendingQuestion?
    private(set) var asked = 0
    func put(_ question: PendingQuestion) { pending = question; asked += 1 }
    func clear() { pending = nil }

    /// Waits, by yielding, until the run has put its question up. Fails if it never does, so a broken run can't hang the suite.
    func next(after count: Int = 0) async throws -> PendingQuestion {
        for _ in 0..<5_000 where asked <= count || pending == nil { await Task.yield() }
        return try #require(pending, "no question was put up")
    }
    var handler: AgentQuestionHandler {
        { [self] batch in
            defer { clear() }
            return try await PendingQuestion.ask(batch) { put($0) }
        }
    }
}

@MainActor @Suite struct PendingQuestionTests {
    private func make(_ steps: [ScriptedBackend.Step], shelf: Shelf) throws -> (AgentRunner, ScriptedBackend) {
        let store = OuroborosAgentSetup.store(root: FileManager.default.temporaryDirectory.appendingPathComponent("PendingQuestion-\(UUID().uuidString)"))
        let project = try store.create(name: "Calc")
        let backend = ScriptedBackend(steps)
        let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: Builder(), isKnownSymbol: { _ in true })
        return (AgentRunner(backend: backend, executor: executor, model: .opus, askUser: shelf.handler, prefix: OuroborosAgentSetup.prefix()), backend)
    }

    private func isCancelled(_ outcome: AgentRunner.Outcome?) -> Bool { if case .cancelled? = outcome { true } else { false } }

    @Test func answeredQuestionContinuesTheRun() async throws {
        let shelf = Shelf()
        let (runner, backend) = try make([ask("a1"), done], shelf: shelf)
        let run = Task { await runner.run(prompt: "p") }
        let pending = try await shelf.next()
        #expect(pending.batch.questions.map(\.question) == ["Which colour?"])
        #expect(pending.answer([AgentAnswer(questionID: "q1", choice: "Blue")]))
        await run.value
        #expect(backend.requests.count == 2)
        guard case .toolResult(_, let text, false, _, _)? = backend.requests[1].messages.last?.content.first else { Issue.record("no answer reached the AI"); return }
        #expect(text.contains("Blue"))
        #expect(!isCancelled(runner.outcome))
    }

    @Test func cancelWhileWaitingEndsCancelled() async throws {
        let shelf = Shelf()
        let (runner, backend) = try make([ask("a1"), done], shelf: shelf)
        let run = Task { await runner.run(prompt: "p") }
        let pending = try await shelf.next()
        pending.cancel()
        await run.value
        #expect(isCancelled(runner.outcome) && backend.requests.count == 1)
    }

    @Test func stoppingTheRunnerWhileWaitingEndsItWithoutAnyAnswer() async throws {
        let shelf = Shelf()
        let (runner, backend) = try make([ask("a1"), done], shelf: shelf)
        let run = Task { await runner.run(prompt: "p") }
        _ = try await shelf.next()
        runner.cancel()
        await run.value
        #expect(isCancelled(runner.outcome) && backend.requests.count == 1)
    }

    @Test func leavingWhileWaitingEndsInterruptedWithTheRequestOffered() async throws {
        let shelf = Shelf()
        let (runner, _) = try make([ask("a1"), done], shelf: shelf)
        let id = EditSession.EditID(rawValue: 1)
        var session = EditSession().applying(.submit("make it blue")).session.applying(.activity(id, .questioned)).session
        #expect(session.phase == .questioned)
        let run = Task { await runner.run(prompt: "p") }
        _ = try await shelf.next()
        runner.cancel()   // what the host does on leaving the app, without telling the session to cancel
        await run.value
        let outcome = EditLifecycle.outcome(try #require(runner.outcome), isStopped: true)
        session = session.applying(.agentEnded(id, outcome, sourceChanged: false)).session.applying(.restored(id)).session
        #expect(session.phase == .failed(.interrupted) && session.offeredPrompt == "make it blue")
    }

    @Test func aLateAnswerAfterCancelIsIgnored() async throws {
        let shelf = Shelf()
        let (runner, backend) = try make([ask("a1"), done], shelf: shelf)
        let run = Task { await runner.run(prompt: "p") }
        let pending = try await shelf.next()
        pending.cancel()
        await run.value
        #expect(!pending.answer([AgentAnswer(questionID: "q1", choice: "Red")]))
        pending.cancel()
        #expect(isCancelled(runner.outcome) && backend.requests.count == 1)
    }

    @Test func aSecondAnswerIsIgnored() async throws {
        let shelf = Shelf()
        let (runner, backend) = try make([ask("a1"), done], shelf: shelf)
        let run = Task { await runner.run(prompt: "p") }
        let pending = try await shelf.next()
        #expect(pending.answer([AgentAnswer(questionID: "q1", choice: "Red")]))
        #expect(!pending.answer([AgentAnswer(questionID: "q1", choice: "Blue")]))
        pending.cancel()
        await run.value
        #expect(!isCancelled(runner.outcome) && backend.requests.count == 2)
    }

    @Test func aTaskCancelledBeforeAskingNeverShowsAQuestion() async throws {
        let shelf = Shelf()
        let batch = AgentQuestionBatch(toolUseID: "a1", questions: [AgentQuestion(id: "q1", question: "Q?", options: [], allowText: true)])
        let task = Task { @MainActor in
            while !Task.isCancelled { await Task.yield() }
            return try await PendingQuestion.ask(batch) { shelf.put($0) }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(shelf.asked == 0)
    }

    @Test func aDraftSurvivesTheSheetClosingAndReopening() async throws {
        let shelf = Shelf()
        let (runner, _) = try make([ask("a1"), done], shelf: shelf)
        let run = Task { await runner.run(prompt: "p") }
        let pending = try await shelf.next()
        #expect(pending.draft.answers.isEmpty)
        var edited = pending.draft
        edited.select(option: "Blue", for: "q1")
        edited.setText("navy", for: "q1")
        pending.draft = edited   // the sheet is swiped away here, and a new one reads the draft back
        #expect(pending.draft.choice(for: "q1") == "Blue" && pending.draft.text(for: "q1") == "navy")
        pending.cancel()
        await run.value
    }

    @Test func theDraftIsClearedWhenTheQuestionEnds() async throws {
        for ending in [{ (pending: PendingQuestion) in pending.answer([AgentAnswer(questionID: "q1", choice: "Red")]) }, { $0.cancel(); return true }] {
            let shelf = Shelf()
            let (runner, _) = try make([ask("a1"), done], shelf: shelf)
            let run = Task { await runner.run(prompt: "p") }
            let pending = try await shelf.next()
            var edited = pending.draft
            edited.setText("private words", for: "q1")
            pending.draft = edited
            _ = ending(pending)
            await run.value
            #expect(pending.draft.text(for: "q1").isEmpty)
        }
    }

    @Test func aFourthRoundIsRefused() async throws {
        let shelf = Shelf()
        let (runner, backend) = try make([ask("a1"), ask("a2"), ask("a3"), ask("a4"), done], shelf: shelf)
        let run = Task { await runner.run(prompt: "p") }
        for round in 0..<3 {
            #expect(try await shelf.next(after: round).answer([AgentAnswer(questionID: "q1", choice: "Red")]))
        }
        await run.value
        #expect(shelf.asked == 3)
        guard case .toolResult(_, let text, true, _, _)? = backend.requests[4].messages.last?.content.first else { Issue.record("round 4 wasn't refused"); return }
        #expect(text == AgentRunner.askRoundsExhausted(3))
    }
}
