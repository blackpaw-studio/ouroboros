// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// One Ouroboros edit at a time, as a pure reducer. The host feeds it events (the prompt, the agent's progress and
/// ending, the swap's steps, and what each disk step it was asked for did) and carries out the effects it returns.
/// Every ending has one tested answer: keep the edit only when the agent's run succeeded with a build of changed
/// source, and put the source back in every other case.
///
/// The session never touches disk or the agent, and never assumes a disk step worked: it moves on only when the host
/// reports the step's result. A failed restore is a state of its own that refuses new edits and offers a retry, so the
/// pill can't claim the source is back when it isn't.
///
/// Every edit has an `EditID`. Each event about a running edit carries the ID the host was given in the effect that
/// started that work, and an event whose ID isn't the current edit's is ignored. A late callback from an older run
/// therefore can't move a newer edit.
///
/// Effect contract for the host. `SwapDriver` carries out every effect but `.begin` and the agent's:
/// - `.begin`: `EditJournalStore.begin(prompt:)`, and only if that succeeds start the agent. If it throws, send
///   `.beginFailed`.
/// - `.beginReset`: `SwapDriver.beginReset`, then build and end it with `.agentEnded`. No agent is started.
/// - `.restoreSource`: make the source, the installed app and the last good version agree again, then send `.restored`,
///   or `.restoreFailed` if any step fails.
/// - `.markSwapping`: save the new version, then mark the journal, and only if both succeed start the swap. If either
///   throws, send `.markSwappingFailed`.
/// - `.bringBack`: put the last good version's app back and open it, with the source left as it is, then send `.broughtBack`
///   or `.notBroughtBack`.
/// - `.repair`: the owner's, like `.begin`, but with the journal already written. End it with `.agentEnded`.
/// - `.clearJournal`: make the new version the current one, then clear the journal. `.journalCleared`, or
///   `.journalClearFailed` if either throws.
public struct EditSession: Equatable, Sendable {
    /// Names one edit. Counts up from 1 for the life of the session, so an ID is never reused.
    public struct EditID: Hashable, Sendable, RawRepresentable, CustomStringConvertible {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public var description: String { "edit \(rawValue)" }
    }

    /// What the agent is doing, as the progress pill shows it. A failed build the agent is repairing is `fixing`.
    public enum Activity: Equatable, Sendable {
        case writing, building, fixing
        /// The run is waiting for the person's answer to the AI's question.
        case questioned
    }

    /// What to show once the source is restored.
    public enum AfterRestore: Equatable, Sendable {
        case idle
        case failed(Failure)
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case writing, building, fixing
        /// The AI asked a question and the run waits for the answer. Nothing is built meanwhile, and no swap can start.
        case questioned
        /// Cancel was tapped. A running compile can't be interrupted, so this lasts until the agent run ends.
        case cancelling
        /// The new version is built, and other people's code or the internet would be in the calculator for the first time.
        /// Nothing of it runs until the person says so. What it holds is what they haven't agreed to yet.
        case asking(OutsideContent)
        /// The agent succeeded and changed the source. Cancel still restores from here.
        case readyToSwap
        /// The swap has begun, so cancel no longer applies.
        case swapping
        /// The new version has drawn. It has to run for 10 s before it is kept, and going back undoes it until then.
        case proving
        /// The new version works. The journal is being cleared; with `error` it couldn't be, and a retry is offered.
        case finishing(error: String?)
        /// The source is being put back. With `error` the restore failed, new edits are refused, and a retry is offered.
        case restoring(after: AfterRestore, error: String?)
        /// Ended without a new version; the source is restored.
        case failed(Failure)

        /// No edit is going on, and nothing is waiting on the disk.
        public var isOver: Bool {
            switch self {
            case .idle, .failed: true
            default: false
            }
        }

        /// It ended before the request was dealt with, for a reason that may well last until the app has been closed. The
        /// request is offered again at the next launch.
        var keepsPromptOnDisk: Bool {
            switch self {
            case .failed(.interrupted), .failed(.couldNotStart): true
            default: false
            }
        }
    }

    /// Why an edit ended without a new version. By the time one is shown the source is restored.
    public enum Failure: Equatable, Sendable {
        /// The agent replied in words, or built without changing anything.
        case answered(reply: String?)
        case refused(category: String?)
        /// The build kept failing, the turn limit hit, or the agent stopped without a good build.
        case didNotBuild
        case apiError(String)
        /// The saved AI key was rejected, or none is saved.
        case needsKey
        case buildUnavailable(String)
        /// The agent stopped without the person asking, for example because the app was left.
        case interrupted
        case contextFull
        /// The edit couldn't start: the checkpoint or journal couldn't be written. Nothing was changed.
        case couldNotStart(String)
        /// The swap couldn't be recorded, or the new version never got to run. Nothing is known against the change itself.
        case couldNotSwap(String)
        /// The new version crashed, or never drew, so the previous one is back.
        case swapFailed
    }

    public enum Event: Equatable, Sendable {
        /// `attachments` are the person's files, already in the calculator's `Attachments/`. They travel with the text.
        case submit(String, attachments: [AttachmentRef] = [])
        /// Build the calculator the app ships with. The same course as an edit, with no AI in it.
        case reset
        case activity(EditID, Activity)
        /// The agent run ended. `reply` is its closing text. `sourceChanged` is whether the source now differs from the
        /// checkpoint (`EditJournalStore.sourceChanged()`); a build of unchanged source is an answer, not a swap.
        /// `outside` is all that the change brought in since the version it was made from.
        case agentEnded(EditID, AgentRunner.Outcome, reply: String? = nil, sourceChanged: Bool, outside: OutsideContent? = nil)
        /// The answers to `asking`.
        case open(EditID)
        case dontOpen(EditID)
        /// While it waited for that answer, the app found out that the calculator can't be opened now. Its code isn't to blame.
        case cannotOpen(EditID, reason: String)
        /// The checkpoint or journal couldn't be written, so no agent was started.
        case beginFailed(EditID, reason: String)
        case cancel
        case swapBegan(EditID)
        /// The journal couldn't be marked, so the swap didn't start.
        case markSwappingFailed(EditID, reason: String)
        /// The new version has drawn.
        case swapDrawn(EditID)
        /// It has run for long enough.
        case swapProved(EditID)
        /// The new version crashed or never drew: its code is to blame. The first time, the agent gets to repair it.
        case swapFailed(EditID)
        /// The new version ended without a crash report, as when iOS ends it for its memory. Not worth a repair.
        case swapKilled(EditID)
        /// The last good version is on screen again, with the failed version's source still in the project.
        case broughtBack(EditID)
        /// That couldn't be done, or (`wasLeft`) the app was left meanwhile, so there is no repair.
        case notBroughtBack(EditID, wasLeft: Bool)
        /// The new version couldn't be installed, signed or started, or iOS ended it while the app was left. Its code isn't
        /// to blame.
        case swapLost(EditID, reason: String)
        /// The person went back while the new version was still being checked.
        case swapUndone(EditID)
        /// The source is restored, and the previous build too if the swap had begun.
        case restored(EditID)
        case restoreFailed(EditID, reason: String)
        /// What couldn't be put back was given up: what is installed was opened anyway and is the current version now. `hasChange`:
        /// it is what this edit made.
        case keptInstead(EditID, hasChange: Bool)
        case journalCleared(EditID)
        case journalClearFailed(EditID, reason: String)
        case retry
        /// Try this edit's failed restore again. Unlike `retry` it never starts a new edit.
        case retryRestore(EditID)
        case dismiss
    }

    public enum Effect: Equatable, Sendable {
        /// Take the checkpoint, write the journal and, if both worked, start the agent with this prompt.
        case begin(EditID, prompt: String, attachments: [AttachmentRef] = [])
        /// Write the journal, put the original source in place and, if both worked, build it.
        case beginReset(EditID)
        case cancelAgent(EditID)
        /// Put the source back from the checkpoint (and the previous build, if the journal says the swap began).
        case restoreSource(EditID)
        /// Record that the swap is about to begin. Nothing may be installed until this has succeeded.
        case markSwapping(EditID)
        /// Put the last good version back on screen but leave the source of the one that failed, to repair it.
        case bringBack(EditID)
        /// Start the agent on what went wrong. Comes once for an edit at most.
        case repair(EditID)
        /// The new version is live: the journal is done.
        case clearJournal(EditID)
        /// A prompt arrived while an edit was running, or was empty. Nothing started.
        case rejectPrompt
    }

    public struct Step: Equatable, Sendable {
        public let session: EditSession
        public let effects: [Effect]
    }

    public let phase: Phase
    /// The text of the current or last edit, kept for Retry.
    public let prompt: String?
    /// The files that went with `prompt`, kept for Retry in the same way.
    public let attachments: [AttachmentRef]
    /// The current edit. Before the first, `EditID(rawValue: 0)`.
    public let editID: EditID
    private let repair: Repair
    /// The current or last change is a reset. Never true in `.idle`.
    public let isReset: Bool
    /// What a reset found, and what its end goes back to.
    private let waiting: Waiting?
    /// What the person has said may run, in this edit. Its repair doesn't ask about that again.
    private let agreed: OutsideContent?

    /// An edit that had failed, with its request still offered.
    private struct Waiting: Equatable { let prompt: String?, attachments: [AttachmentRef], failure: Failure }

    /// The one repair an edit may have. A new edit starts with its own.
    private enum Repair: Equatable { case unused, bringingBack, used }

    public init() { self.init(phase: .idle, prompt: nil, editID: EditID(rawValue: 0), repair: .unused) }
    private init(phase: Phase, prompt: String?, attachments: [AttachmentRef] = [], editID: EditID, repair: Repair, isReset: Bool = false,
                 waiting: Waiting? = nil, agreed: OutsideContent? = nil) {
        self.phase = phase; self.prompt = prompt; self.attachments = attachments; self.editID = editID; self.repair = repair
        self.isReset = isReset; self.waiting = waiting; self.agreed = agreed
    }

    /// The current or last edit's new version failed, and it was to be repaired.
    public var neededRepair: Bool { repair != .unused }

    /// The request that Retry is offered for and that is kept on disk meanwhile, also while a reset is in front of it.
    public var offeredPrompt: String? {
        guard phaseBesideReset.keepsPromptOnDisk else { return nil }
        return isReset ? waiting?.prompt : prompt
    }

    /// The files of the request `offeredPrompt` offers: none when nothing is offered.
    public var offeredAttachments: [AttachmentRef] {
        guard phaseBesideReset.keepsPromptOnDisk else { return [] }
        return isReset ? waiting?.attachments ?? [] : attachments
    }

    /// The phase without the reset: what it found, and will go back to.
    var phaseBesideReset: Phase {
        guard isReset else { return phase }
        return waiting.map { .failed($0.failure) } ?? .idle
    }

    /// A new prompt can start an edit: nothing is running and nothing is waiting on the disk.
    public var canSubmit: Bool { phase.isOver }
    /// An edit is in progress or a disk step is outstanding.
    public var isBusy: Bool { !canSubmit }
    public var canCancel: Bool {
        switch phase {
        case .writing, .building, .fixing, .questioned, .asking, .readyToSwap: true
        default: false
        }
    }
    /// Retry resends a failed edit, or repeats the restore or journal clear that failed.
    public var canRetry: Bool {
        switch phase {
        case .failed: return isReset || prompt != nil
        case .restoring(_, let error): return error != nil
        case .finishing(let error): return error != nil
        default: return false
        }
    }

    public func applying(_ event: Event) -> Step {
        switch event {
        case .submit(let text, let attachments): return submit(text, attachments: attachments)
        case .reset: return reset()
        case .cancel: return cancel()
        case .retry: return retry()
        case .retryRestore(let id): return current(id) { if case .restoring = phase { return retry() } else { return stay } }
        case .dismiss: if case .failed = phase { return Step(session: moved(to: .idle), effects: []) } else { return stay }
        case .activity(let id, let activity): return current(id) { activityStep(activity) }
        case .agentEnded(let id, let outcome, let reply, let changed, let outside): return current(id) { ended(outcome, reply: reply, changed: changed, outside: outside) }
        case .open(let id): return current(id) { open() }
        case .dontOpen(let id): return current(id) { dontOpen() }
        case .cannotOpen(let id, let reason): return current(id) { cannotOpen(reason) }
        case .beginFailed(let id, let reason): return current(id) { beginFailed(reason) }
        case .swapBegan(let id): return current(id) { swapBegan() }
        case .markSwappingFailed(let id, let reason): return current(id) { markFailed(reason) }
        case .swapDrawn(let id): return current(id) { swapDrawn() }
        case .swapProved(let id): return current(id) { swapProved() }
        case .swapFailed(let id): return current(id) { swapFailed() }
        case .swapKilled(let id): return current(id) { swapEnded(.failed(.swapFailed)) }
        case .broughtBack(let id): return current(id) { broughtBack() }
        case .notBroughtBack(let id, let wasLeft): return current(id) { notBroughtBack(wasLeft: wasLeft) }
        case .swapLost(let id, let reason): return current(id) { swapEnded(.failed(.couldNotSwap(reason))) }
        case .swapUndone(let id): return current(id) { swapEnded(.idle) }
        case .restored(let id): return current(id) { restored() }
        case .restoreFailed(let id, let reason): return current(id) { restoreFailed(reason) }
        case .keptInstead(let id, let hasChange): return current(id) { keptInstead(hasChange: hasChange) }
        case .journalCleared(let id): return current(id) { journalCleared() }
        case .journalClearFailed(let id, let reason): return current(id) { clearFailed(reason) }
        }
    }

    // MARK: Transitions

    private var stay: Step { Step(session: self, effects: []) }

    private func current(_ id: EditID, _ step: () -> Step) -> Step { id == editID ? step() : stay }

    private func moved(to phase: Phase, repair: Repair? = nil, agreed: OutsideContent? = nil) -> EditSession {
        // A reset that is over leaves nothing of itself.
        if isReset, phase == .idle {
            return EditSession(phase: phaseBesideReset, prompt: waiting?.prompt, attachments: waiting?.attachments ?? [], editID: editID, repair: .unused)
        }
        return EditSession(phase: phase, prompt: prompt, attachments: attachments, editID: editID, repair: repair ?? self.repair, isReset: isReset, waiting: waiting,
                           agreed: agreed ?? self.agreed)
    }

    private func step(to phase: Phase, _ effects: [Effect] = [], repair: Repair? = nil) -> Step {
        Step(session: moved(to: phase, repair: repair), effects: effects)
    }

    private func submit(_ text: String, attachments: [AttachmentRef]) -> Step {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return canSubmit && !trimmed.isEmpty ? start(trimmed, attachments: attachments) : Step(session: self, effects: [.rejectPrompt])
    }

    private var nextID: EditID { EditID(rawValue: editID.rawValue + 1) }

    private func start(_ prompt: String, attachments: [AttachmentRef]) -> Step {
        Step(session: EditSession(phase: .writing, prompt: prompt, attachments: attachments, editID: nextID, repair: .unused),
             effects: [.begin(nextID, prompt: prompt, attachments: attachments)])
    }

    private func reset() -> Step {
        guard canSubmit else { return stay }
        let found: Waiting? = if isReset { waiting } else if case .failed(let failure) = phase { Waiting(prompt: prompt, attachments: attachments, failure: failure) } else { nil }
        return Step(session: EditSession(phase: .building, prompt: nil, editID: nextID, repair: .unused, isReset: true, waiting: found),
                    effects: [.beginReset(nextID)])
    }

    private func retry() -> Step {
        switch phase {
        case .failed: return isReset ? reset() : prompt.map { start($0, attachments: attachments) } ?? stay
        case .restoring(let after, _?): return step(to: .restoring(after: after, error: nil), [.restoreSource(editID)])
        case .finishing(_?): return step(to: .finishing(error: nil), [.clearJournal(editID)])
        default: return stay
        }
    }

    private func cancel() -> Step {
        switch phase {
        // Nothing runs that could be stopped: the last good version comes back first.
        case .fixing where repair == .bringingBack: step(to: .cancelling)
        case .writing, .building, .fixing, .questioned: step(to: .cancelling, [.cancelAgent(editID)])
        case .asking, .readyToSwap: restore(then: .idle)
        default: stay
        }
    }

    private func activityStep(_ activity: Activity) -> Step {
        switch phase {
        case .fixing where neededRepair: stay
        case _ where isReset: stay
        case .writing, .building, .fixing, .questioned:
            switch activity {
            case .writing: step(to: .writing)
            case .building: step(to: .building)
            case .fixing: step(to: .fixing)
            // Only a run that is going on can be waiting for an answer.
            case .questioned: phase == .questioned ? stay : step(to: .questioned)
            }
        default: stay
        }
    }

    private func ended(_ outcome: AgentRunner.Outcome, reply: String?, changed: Bool, outside: OutsideContent?) -> Step {
        guard repair != .bringingBack else { return stay }   // the repair hasn't started, so this isn't about it
        switch phase {
        case .cancelling:
            return restore(then: .idle)
        case .writing, .building, .fixing, .questioned:
            // A reset was asked for as a new version, whatever the source was.
            if case .succeeded = outcome, changed || isReset { return built(with: outside) }
            let failure = if case .succeeded = outcome { Failure.answered(reply: reply) } else { Self.failure(of: outcome, reply: reply) }
            return restore(then: .failed(neededRepair ? Self.ofRepair(failure) : failure))
        default:
            return stay
        }
    }

    /// A reset is the calculator the app ships with, so there is nothing to ask about.
    private func built(with outside: OutsideContent?) -> Step {
        guard !isReset, let new = outside?.without(agreed), new.changesWhatRuns else { return step(to: .readyToSwap) }
        return step(to: .asking(new))
    }

    private func open() -> Step {
        guard case .asking(let new) = phase else { return stay }
        return Step(session: moved(to: .readyToSwap, agreed: new.adding(all: agreed)), effects: [])
    }

    private func dontOpen() -> Step {
        if case .asking = phase { restore(then: .idle) } else { stay }
    }

    private func cannotOpen(_ reason: String) -> Step {
        if case .asking = phase { restore(then: .failed(.couldNotSwap(reason))) } else { stay }
    }

    private func beginFailed(_ reason: String) -> Step {
        switch phase {
        case .writing, .building, .fixing, .questioned, .cancelling: step(to: .failed(.couldNotStart(reason)))
        default: stay
        }
    }

    private func swapBegan() -> Step {
        phase == .readyToSwap ? step(to: .swapping, [.markSwapping(editID)]) : stay
    }

    private func markFailed(_ reason: String) -> Step {
        phase == .swapping ? restore(then: .failed(.couldNotSwap(reason))) : stay
    }

    private func swapDrawn() -> Step {
        phase == .swapping ? step(to: .proving) : stay
    }

    private func swapProved() -> Step {
        phase == .proving ? step(to: .finishing(error: nil), [.clearJournal(editID)]) : stay
    }

    private func swapFailed() -> Step {
        guard phase == .swapping || phase == .proving, repair == .unused, !isReset else { return swapEnded(.failed(.swapFailed)) }
        return step(to: .fixing, [.bringBack(editID)], repair: .bringingBack)
    }

    private func broughtBack() -> Step {
        guard repair == .bringingBack else { return stay }
        return phase == .fixing ? step(to: .fixing, [.repair(editID)], repair: .used) : notBroughtBack(wasLeft: false)
    }

    private func notBroughtBack(wasLeft: Bool) -> Step {
        guard repair == .bringingBack else { return stay }
        let after: AfterRestore = phase == .cancelling ? .idle : .failed(wasLeft ? .interrupted : .swapFailed)
        return step(to: .restoring(after: after, error: nil), [.restoreSource(editID)], repair: .used)
    }

    private func swapEnded(_ after: AfterRestore) -> Step {
        phase == .swapping || phase == .proving ? restore(then: after) : stay
    }

    private func restored() -> Step {
        guard case .restoring(let after, nil) = phase else { return stay }
        switch after {
        case .idle: return step(to: .idle)
        case .failed(let failure): return step(to: .failed(failure))
        }
    }

    /// It is no longer due, so an earlier failure to restore doesn't matter. Without the change the request is still to be done.
    private func keptInstead(hasChange: Bool) -> Step {
        guard case .restoring(let after, _) = phase else { return stay }
        return step(to: hasChange || after == .idle ? .idle : .failed(.interrupted))
    }

    private func restoreFailed(_ reason: String) -> Step {
        guard case .restoring(let after, nil) = phase else { return stay }
        return step(to: .restoring(after: after, error: reason))
    }

    private func journalCleared() -> Step {
        guard case .finishing(nil) = phase else { return stay }
        return step(to: .idle)
    }

    private func clearFailed(_ reason: String) -> Step {
        guard case .finishing(nil) = phase else { return stay }
        return step(to: .finishing(error: reason))
    }

    private func restore(then after: AfterRestore) -> Step {
        step(to: .restoring(after: after, error: nil), [.restoreSource(editID)])
    }

    /// When a repair comes to nothing, what matters is that the change didn't work, not what the agent made of it. Unless it
    /// was stopped by something the person can do something about.
    private static func ofRepair(_ failure: Failure) -> Failure {
        switch failure {
        case .answered, .refused, .didNotBuild, .contextFull: .swapFailed
        default: failure
        }
    }

    private static func failure(of outcome: AgentRunner.Outcome, reply: String?) -> Failure {
        switch outcome {
        case .answered: .answered(reply: reply)
        case .refused(let category): .refused(category: category)
        case .failedBuilds, .turnLimit, .endedWithoutBuild, .succeeded: .didNotBuild
        case .apiError(let message): .apiError(message)
        case .needsKey, .missingKey: .needsKey
        case .buildUnavailable(let message): .buildUnavailable(message)
        case .cancelled: .interrupted
        case .contextFull, .newChatNeeded: .contextFull
        }
    }
}
