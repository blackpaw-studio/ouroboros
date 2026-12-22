// SPDX-License-Identifier: Apache-2.0
import Foundation
import os

/// What the host calls while an edit runs. Every method returns at once and never throws: calls go onto a queue that one
/// task drains in order, so an edit never waits on the disk and a failed write only reaches `report`. The prompt and
/// pictures are never sent to `report`, only the error.
public final class ChangeLogRecorder: Sendable {
    private enum Operation: Sendable {
        case began(ChangeLogEntry)
        case neededRepair(String)
        case asked(String, [ChangeLogQuestion])
        case picture(String, ChangeLogPicture, Data)
        case ended(String, ChangeLogOutcome, summary: String?, outside: OutsideContent?, at: Date)
        case closeInterrupted(compile: String?, at: Date)
        case flush(CheckedContinuation<Void, Never>)
    }

    private let continuation: AsyncStream<Operation>.Continuation
    private let clock: @Sendable () -> Date
    private struct IDState: Sendable { var lastMillis: Int64 = 0; var sequence = 0 }
    private let ids: OSAllocatedUnfairLock<IDState>

    /// Writes the error text, never the prompt or pictures, to the system log.
    public static let systemLogReport: @Sendable (String) -> Void = { message in
        Logger(subsystem: "studio.blackpaw.ouroboros", category: "changelog").error("change log: \(message, privacy: .public)")
    }

    public init(store: ChangeLogStore,
                clock: @escaping @Sendable () -> Date = { Date() },
                report: @escaping @Sendable (String) -> Void = ChangeLogRecorder.systemLogReport) {
        let (stream, continuation) = AsyncStream<Operation>.makeStream()
        self.continuation = continuation
        self.clock = clock
        self.ids = OSAllocatedUnfairLock(initialState: IDState())
        Task.detached(priority: .utility) {
            for await operation in stream {
                Self.apply(operation, to: store, report: report)
            }
        }
    }

    deinit { continuation.finish() }

    /// Opens an entry and returns its id. The id sorts after every earlier one from this recorder.
    @discardableResult
    public func began(prompt: String, attachments: [String] = []) -> String {
        let now = clock()
        let nowMillis = Int64(now.timeIntervalSince1970 * 1000)
        // A clock that steps back reuses the latest time so the new id still sorts last.
        let (millis, sequence) = ids.withLock { state -> (Int64, Int) in
            state.lastMillis = max(state.lastMillis, nowMillis)
            state.sequence += 1
            return (state.lastMillis, state.sequence)
        }
        let id = String(format: "%016lld-%06d", millis, sequence)
        continuation.yield(.began(ChangeLogEntry(id: id, prompt: prompt, startedAt: now,
                                                  attachments: attachments.isEmpty ? nil : attachments)))
        return id
    }

    /// What the AI asked and the person answered. Written at once, so it is there also if the app dies in the edit.
    public func asked(_ id: String, _ questions: [ChangeLogQuestion]) { continuation.yield(.asked(id, questions)) }

    public func picture(_ id: String, _ kind: ChangeLogPicture, _ data: Data) {
        continuation.yield(.picture(id, kind, data))
    }

    /// The attempt goes on, with a repair. Written at once, so it is there also if the app dies in it.
    public func neededRepair(_ id: String) { continuation.yield(.neededRepair(id)) }

    /// Closes the entry. `summary` is the agent's closing message; it is cleaned and cut here.
    public func ended(_ id: String, _ outcome: ChangeLogOutcome, summary: String? = nil, outside: OutsideContent? = nil) {
        continuation.yield(.ended(id, outcome, summary: summary.map(ChangeLogSummary.clean), outside: outside, at: clock()))
    }

    /// Boot: closes any entry still open as interrupted.
    public func closeInterrupted(compile: String? = nil) {
        continuation.yield(.closeInterrupted(compile: compile, at: clock()))
    }

    /// Returns once every call made before it has been handled. For tests and orderly shutdown; edits never call it.
    public func flush() async {
        await withCheckedContinuation { continuation.yield(.flush($0)) }
    }

    private static func apply(_ operation: Operation, to store: ChangeLogStore, report: @Sendable (String) -> Void) {
        do {
            switch operation {
            case .began(let entry): try store.append(entry)
            case .neededRepair(let id): try store.update(id) { $0.neededRepair = true }
            case .asked(let id, let questions): try store.update(id) { $0.questions = ($0.questions ?? []) + questions }
            case .picture(let id, let kind, let data): try store.savePicture(id, kind, data)
            case .ended(let id, let outcome, let summary, let outside, let date):
                try store.update(id) {
                    guard $0.outcome.isOpen else { return }   // the first final outcome stands
                    $0.outcome = outcome; $0.summary = summary; $0.outside = outside; $0.endedAt = date }
            case .closeInterrupted(let compile, let date):
                try store.closeOpenAsInterrupted(compile: compile, at: date)
            case .flush(let done): done.resume()
            }
        } catch {
            report(String(describing: type(of: error)) + ": " + error.localizedDescription)
        }
    }
}
