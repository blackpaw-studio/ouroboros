// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation
import Observation

/// The AI's question while it waits for the person. The run is suspended on it, and it resumes the run exactly once:
/// with the answers, or with `CancellationError` when the person cancels, the run is stopped, or the app is left. After
/// that, a late answer or a second cancel does nothing, so a stale sheet can't resume a run that has moved on.
@MainActor @Observable
public final class PendingQuestion {
    public let batch: AgentQuestionBatch
    @ObservationIgnored private var continuation: CheckedContinuation<[AgentAnswer], any Error>?
    @ObservationIgnored private var isDone = false

    /// What the person has picked or typed so far. It lives here and not in the sheet, so a sheet that is swiped away and
    /// opened again from the pill shows it. Emptied when the question ends.
    public var draft: AgentAnswerDraft

    init(_ batch: AgentQuestionBatch) {
        self.batch = batch
        draft = AgentAnswerDraft(questions: batch.questions)
    }

    /// Suspends until the person answers, or the task is cancelled. `publish` hands the question to the host as the run
    /// starts to wait; it isn't called for a task that is cancelled already.
    public static func ask(_ batch: AgentQuestionBatch, publish: @MainActor (PendingQuestion) -> Void) async throws -> [AgentAnswer] {
        try Task.checkCancellation()
        let pending = PendingQuestion(batch)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.continuation = continuation
                publish(pending)
            }
        } onCancel: {
            Task { @MainActor in pending.cancel() }
        }
    }

    /// Resumes the run with the answers. False when the question was over already.
    @discardableResult
    public func answer(_ answers: [AgentAnswer]) -> Bool {
        finish { $0.resume(returning: answers) }
    }

    /// Ends the wait: the run stops as cancelled. Safe to call at any time, any number of times.
    public func cancel() {
        finish { $0.resume(throwing: CancellationError()) }
    }

    @discardableResult
    private func finish(_ resume: (CheckedContinuation<[AgentAnswer], any Error>) -> Void) -> Bool {
        guard !isDone, let continuation else { return false }
        isDone = true
        self.continuation = nil
        draft = AgentAnswerDraft(questions: batch.questions)
        resume(continuation)
        return true
    }
}
