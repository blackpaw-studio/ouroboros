// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Putting things back, and the one queue all disk work goes through.
extension SwapDriver {
    static var rebuildTimedOut: String { "Building it again took too long." }

    // MARK: Restoring (rule 6)

    /// Undoes an edit.
    func restoreEdit(_ id: EditSession.EditID) async -> RecoveryRun.Outcome {
        let outcome = await restore(isUndoing: true, offering: { _ in })
        if let reason = outcome.failure {
            pendingRecovery = .edit(id)
            _ = session(.restoreFailed(id, reason: reason))
        } else {
            pendingRecovery = nil
            _ = session(.restored(id))
        }
        return outcome
    }

    /// Finishes or undoes whatever the journal says was in flight.
    func restoreAtBoot() async -> SwapBootRecovery {
        switch await restoreWithoutSession(isUndoing: false, offering: dependencies.offerPrompt) {
        case .ready(let ready): return .ready(interruptedPrompt: ready.prompt)
        case .failed(let reason), .damaged(let reason): return .failed(reason: reason)
        }
    }

    /// Undoes a change that no edit in the session belongs to: one from before the app died, or going back.
    func restoreChangeAtBoot(offering offer: @escaping @MainActor (String) -> Void) async -> RecoveryRun.Outcome {
        await restoreWithoutSession(isUndoing: true, offering: offer)
    }

    private func restoreWithoutSession(isUndoing: Bool, offering offer: @escaping @MainActor (String) -> Void) async -> RecoveryRun.Outcome {
        let outcome = await restore(isUndoing: isUndoing, offering: offer)
        pendingRecovery = outcome.failure == nil ? nil : .boot
        if let reason = outcome.failure { send(.recoveryFailed(reason)) }
        return outcome
    }

    /// Makes the source, the installed app and the last good version agree. Can be repeated from any point.
    private func restore(isUndoing: Bool, offering offer: @escaping @MainActor (String) -> Void) async -> RecoveryRun.Outcome {
        let outcome = await recover(isUndoing: isUndoing, offering: offer)
        canOpenAnyway = false
        if case .damaged = outcome { canOpenAnyway = (try? await onDisk { $0.hasInstalledApp() }.get()) ?? false }
        // The last good version never stopped, so it needs nothing from the one that failed.
        if case .ready(let ready) = outcome, !ready.didInstall, isLastGoodLive { await onDisk { $0.dropFailedVersion() } }
        return outcome
    }

    private func recover(isUndoing: Bool, offering offer: @escaping @MainActor (String) -> Void) async -> RecoveryRun.Outcome {
        // From here on it has failed, also if the app dies before everything is back.
        if isUndoing, case .failure(let error) = await onDisk({ try $0.journal.markFailed() }) { return .failed(PlainReason.text(of: error)) }
        return await serially { [self] in
            let recovery = RecoveryRun(
                disk: disk, hasDrawn: hasDrawn, endedAway: endedAway,
                stopGuest: { [self] in await stopGuest() },
                rebuild: { [self] in
                    isRebuilding = true
                    defer { isRebuilding = false }
                    return dependencies.app(try await rebuild())
                },
                offer: offer)
            let outcome = await recovery.run(isLive: isLastGoodLive)
            if case .ready(let ready) = outcome {
                isUnproven = ready.isUnproven
                isRecheck = ready.isUnproven
                recoveryNotice = ready.notice ?? recoveryNotice
            }
            return outcome
        }
    }

    /// The build, or an error once `rebuildLimit` has passed. A compile can't be interrupted, so one that is late runs on
    /// and what it returns is dropped.
    private func rebuild() async throws -> Build {
        let dependencies = dependencies
        let build = Task { try await dependencies.rebuildFromSource() }
        let limit = Task { await Self.countDown(dependencies.rebuildLimit, sleep: dependencies.sleep, isActive: dependencies.isActive) }
        defer { build.cancel(); limit.cancel() }
        let answers = AsyncStream<Result<Build, any Error>> { answers in
            Task { answers.yield(await build.result) }
            Task { if await limit.value { answers.yield(.failure(RebuildTimedOut(errorDescription: Self.rebuildTimedOut))) } }
        }
        for await first in answers { return try first.get() }
        throw CancellationError()
    }

    // MARK: Disk work

    /// One piece of disk work at a time, in the order asked.
    private func serially<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let earlier = diskWork
        let mine = Task { @MainActor in
            await earlier?.value
            return await work()
        }
        diskWork = Task { _ = await mine.value }
        return await mine.value
    }

    @discardableResult
    func onDisk<T: Sendable>(_ work: @escaping @Sendable (CalculatorDisk) throws -> T) async -> Result<T, any Error> {
        let disk = disk
        return await serially { await Task.detached(priority: .userInitiated) { Result { try work(disk) } }.value }
    }
}

private struct RebuildTimedOut: LocalizedError {
    let errorDescription: String?
}

extension RecoveryRun.Outcome {
    /// Why it didn't work; nil when it did.
    var failure: String? {
        switch self {
        case .ready: nil
        case .failed(let reason), .damaged(let reason): reason
        }
    }
}
