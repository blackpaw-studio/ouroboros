// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What each step of a change does: an edit's swap, going back, and a good version that stopped working.
extension SwapDriver {
    static var saveFailed: String { "The new version couldn't be saved first." }
    static var coverFailed: String { "The screen wasn't ready for the switch. Try again." }
    static var keepFailed: String { "It couldn't be saved as a version." }
    static var journalFailed: String { "The record of the last change couldn't be kept." }
    static var editRunning: String { "A change is running." }
    static var recoveryDue: String { "The last change still has to be undone." }
    static var notCurrent: String { "That change is already over." }

    /// What didn't work, and the error's own text for the log. `PlainReason` shows the person the first, or what to do about
    /// the second when there is something.
    static func because(_ what: String, _ error: any Error) -> String { "\(what.dropLast()): \(PlainReason.text(of: error))" }

    // MARK: Before anything is launched

    func beginChange() async {
        switch job?.change {
        case .edit(let build, let edit, let summary, let isOriginal, let outside)?: await recordSwap(to: build, edit, summary, isOriginal, outside)
        case .goBack(let number)?: await goBack(to: number)
        case nil: send(.swapAborted)
        }
    }

    /// The old guest is still running through all of this, and stays if any of it fails.
    private func recordSwap(to build: Build, _ edit: EditSession.EditID, _ summary: String, _ isOriginal: Bool, _ outside: OutsideContent?) async {
        guard session(.swapBegan(edit)).contains(.markSwapping(edit)) else {
            job?.result = .cancelled
            return send(.swapAborted)
        }
        let app = dependencies.app(build)
        if case .failure(let error) = await onDisk({ try $0.recordSwap(to: app, summary: summary, isOriginal: isOriginal, outside: outside) }) {
            return await abandonSwap(edit, reason: Self.because(Self.saveFailed, error))
        }
        beginUnproven()
        send(.swapRecorded)
    }

    /// A change is in flight, and its version hasn't run yet.
    func beginUnproven() { isUnproven = true; hasDrawn = false; isExcused = false }

    /// What happens from here on isn't the job's any more, though its caller still waits for things to settle.
    private func endJob(_ result: SwapResult) {
        job?.result = result
        job = nil
    }

    /// The cover never got on screen.
    func abandonChange() async {
        guard let job else { return send(.swapAborted) }
        guard dependencies.canCover() else {
            job.isBlocked = true
            return send(.swapAborted)
        }
        guard let edit = job.edit else {
            job.result = .notStarted(reason: Self.coverFailed)
            return send(.swapAborted)
        }
        guard session(.swapBegan(edit)).contains(.markSwapping(edit)) else {
            job.result = .cancelled
            return send(.swapAborted)
        }
        await abandonSwap(edit, reason: Self.coverFailed)
    }

    private func abandonSwap(_ edit: EditSession.EditID, reason: String) async {
        endJob(.notStarted(reason: reason))
        guard session(.markSwappingFailed(edit, reason: reason)).contains(.restoreSource(edit)),
              case .ready(let ready) = await restoreEdit(edit), ready.didInstall else { return send(.swapAborted) }
        send(.previousReady)
    }

    // MARK: Going back

    /// The running version stops only once the journal says where this is going. From then on every failure is undone from
    /// the journal.
    private func goBack(to number: Int) async {
        if case .failure(let error) = await onDisk({ try $0.journal.beginGoingBack(to: number) }) {
            return couldNotGoBack(Self.because(Self.keptOutReason(number), error))
        }
        guard await stopGuest() else {
            await onDisk { try $0.journal.clear() }
            return couldNotGoBack(RecoveryRun.didNotExit)
        }
        beginUnproven()
        switch await onDisk({ try $0.goBack() }) {
        case .success: send(.unprovenReady)
        case .failure(let error):
            job?.failure = PlainReason.text(of: error)
            await changeFailed(.notStarted)
        }
    }

    private static func keptOutReason(_ number: Int) -> String { "Version \(number) couldn't be opened." }

    /// Nothing has changed yet.
    private func couldNotGoBack(_ reason: String) {
        job?.result = .notStarted(reason: reason)
        let next = takeAfterUndo()
        send(.swapAborted)   // the guest that is still running, or the host screen
        guard !state.isSettled else { return }
        if case .hostScreen = next { send(.gaveUp(.stopped)) } else { send(.previousReady) }
    }

    private func takeAfterUndo() -> AfterUndo {
        defer { afterUndo = .open }
        return afterUndo
    }

    // MARK: How an unproven version ends

    func changeProved() async {
        let undone = takeAfterUndo(), edit = job?.edit
        endJob(.swapped)
        guard let edit else {
            await keepOrWait()
            if case .hostScreen(let left) = undone { leftVersion = left }   // with what keeping it found about the data
            return
        }
        guard session(.swapProved(edit)).contains(.clearJournal(edit)) else { return }
        await clearJournal(edit)
    }

    /// If it can't be saved, the prompt stays closed and Retry comes back here through `open`.
    func keepOrWait() async {
        if await keepVersionInFlight() != nil, pendingRecovery == nil { pendingRecovery = .boot }
    }

    /// Why it couldn't be kept; nil when it was.
    func keepVersionInFlight() async -> String? {
        let kept = await onDisk { disk in
            let hasChange = disk.isNewVersionInstalled(), notice = try disk.keepVersionInFlight()
            disk.dropFailedVersion()   // one that was kept for its data isn't needed now that this one works
            return (notice, hasChange)
        }
        let notice: RecoveryNotice?, hasChange: Bool
        switch kept {
        case .success(let found): (notice, hasChange) = found
        case .failure(let error): return Self.because(Self.keepFailed, error)
        }
        recoveryNotice = notice ?? recoveryNotice
        if notice == .changeKept { dependencies.changeKept() }
        isUnproven = false
        if case .edit(let id)? = pendingRecovery { _ = session(.keptInstead(id, hasChange: hasChange)) }
        pendingRecovery = nil   // nothing is in flight any more
        return nil
    }

    /// Other data may help only if the version itself is to blame and has never drawn. Otherwise, or after that, everything
    /// goes back.
    func changeFailed(_ loss: SwapCover.Loss) async {
        if loss.isItsOwnFault, !hasDrawn, job?.edit == nil, await stopGuest(), await succeeds({ try $0.giveVersionItsData() }) {
            return send(.unprovenReady)
        }
        let outcome = await undo(loss), next = takeAfterUndo()
        endJob(loss == .undone ? .undone : .failed(reason: job?.failure))
        if let reason = outcome.failure { return await giveUp(reason) }
        if loss == .undone, let going = following {
            following = nil
            if case .goBack(let number) = going.change, await currentVersion() != number {
                job = going
                return await goBack(to: number)
            }
        }
        switch next {
        case .goBackOne where loss.isItsOwnFault: await goBackOne(hadDrawn: false)
        case .hostScreen: send(.gaveUp(.stopped))
        case .open, .goBackOne: send(.previousReady)
        }
    }

    private func undo(_ loss: SwapCover.Loss) async -> RecoveryRun.Outcome {
        if job == nil, case .edit(let id)? = pendingRecovery {
            _ = session(.retryRestore(id))   // it was opened anyway, and the edit is still to be undone
            return await restoreEdit(id)
        }
        guard let edit = job?.edit else {
            let offer = dependencies.offerPrompt, wasEdit = await changeInFlight()?.kind == .edit
            let outcome = await restoreChangeAtBoot(offering: loss == .undone ? { _ in } : offer)
            if wasEdit, loss != .undone, case .ready(let ready) = outcome, ready.notice == nil { recoveryNotice = .stoppedInCheck }
            return outcome
        }
        let ended: EditSession.Event = switch loss {
        case .crashed, .hung: .swapFailed(edit)
        case .killed: .swapKilled(edit)
        case .undone: .swapUndone(edit)
        case .away: .swapLost(edit, reason: Self.endedWhileAway)
        case .notStarted: .swapLost(edit, reason: job?.failure ?? Self.couldNotStart)
        }
        let effects = session(ended)
        if effects.contains(.bringBack(edit)) { return await bringBack(for: edit, loss) }
        return effects.contains(.restoreSource(edit)) ? await restoreEdit(edit) : .failed(Self.notCurrent)
    }

    static var endedWhileAway: String { "The app was left while the new version was starting." }
    static var couldNotStart: String { "The new version couldn't be started." }

    private func giveUp(_ reason: String) async {
        following?.result = .notStarted(reason: reason)
        following = nil
        send(.recoveryFailed(reason))
        await stopGuest()   // it would otherwise run on, unseen
    }

    // MARK: A repair

    /// The last good version comes back, and `swap` asks for the repair once it has drawn.
    private func bringBack(for edit: EditSession.EditID, _ loss: SwapCover.Loss) async -> RecoveryRun.Outcome {
        bringingBack = (edit, loss, dependencies.timesLeft())
        guard await stopGuest(), case .success = await onDisk({ try $0.bringBackForRepair() }) else { return await dropRepair() }
        isUnproven = false
        return .ready(.init(didInstall: true))
    }

    /// What went wrong, if the agent is to start now. The person has to be able to use the calculator meanwhile, and a repair
    /// spends their key, so it needs the last good version on screen and nobody to have left.
    func needsRepair() async -> SwapCover.Loss? {
        guard let back = bringingBack else { return nil }
        guard state.screen == .guest, dependencies.isActive(), dependencies.timesLeft() == back.timesLeft else {
            if let reason = await dropRepair().failure { send(.recoveryFailed(reason)) }
            return nil
        }
        bringingBack = nil
        let effects = session(.broughtBack(back.edit))
        if effects.contains(.repair(back.edit)) { return back.loss }
        if effects.contains(.restoreSource(back.edit)) { _ = await restoreEdit(back.edit) }   // cancelled meanwhile
        return nil
    }

    /// There will be no repair, so the edit is undone.
    private func dropRepair() async -> RecoveryRun.Outcome {
        guard let back = bringingBack else { return .failed(Self.notCurrent) }
        bringingBack = nil
        let wasLeft = !dependencies.isActive() || dependencies.timesLeft() != back.timesLeft
        guard session(.notBroughtBack(back.edit, wasLeft: wasLeft)).contains(.restoreSource(back.edit)) else { return .failed(Self.notCurrent) }
        return await restoreEdit(back.edit)
    }

    // MARK: A good version that stopped working

    /// A cover is up. Opens it again, gives it other data, goes back one version, or leaves it at the host screen.
    func goodVersionEnded(_ loss: SwapCover.Loss, hadDrawn: Bool) async {
        // It has been checked, but couldn't be saved. If it still can't be, it has to be checked again.
        if isUnproven, await keepVersionInFlight() != nil { return send(.unprovenReady) }
        switch loss {
        case .away, .undone: return send(.previousReady)
        case .crashed, .hung, .killed, .notStarted: break
        }
        await stopGuest()
        // First, so that it may have other data: what the failed version left may be why it doesn't start.
        if bringingBack != nil, let reason = await dropRepair().failure { return await giveUp(reason) }
        let isBusy = dependencies.isEditing() || dependencies.isCompiling()
        if loss.isItsOwnFault, !hadDrawn, !isBusy, await succeeds({ try $0.giveCurrentItsData() }) {
            afterUndo = .goBackOne
            beginUnproven()
            return send(.unprovenReady)
        }
        guard loss == .crashed || loss == .killed else { return send(.gaveUp(.didNotStart)) }
        let current = await currentVersion(), previous = await previousVersion()
        switch crashRules.ended(at: dependencies.now(), wasActive: true, isToBlame: loss == .crashed && !isBusy, hasPrevious: previous != nil, version: current ?? 0) {
        case .relaunch: send(.previousReady)
        case .goBack: await goBackOne(hadDrawn: true)
        case .hostScreen: send(.gaveUp(hadDrawn ? .stopped : .didNotStart))
        }
    }

    /// Once. If that version fails too, the current one is put back, but not opened.
    private func goBackOne(hadDrawn: Bool) async {
        guard let current = await currentVersion(), let previous = await previousVersion() else { return send(.gaveUp(.stopped)) }
        afterUndo = .hostScreen(LeftVersion(number: current, backTo: previous, hadDrawn: hadDrawn))
        await goBack(to: previous)
    }

    // MARK: Asking the disk

    func currentVersion() async -> Int? {
        (try? await onDisk { $0.versions.current(installedBuild: nil) }.get()) ?? nil
    }

    func versionInFlight() async -> Int? { await changeInFlight()?.target }

    private func changeInFlight() async -> EditJournal? {
        (try? await onDisk { $0.journal.read() }.get()) ?? nil
    }

    func currentPicture() async -> Data? {
        (try? await onDisk { disk in
            disk.versions.current(installedBuild: nil).flatMap { disk.versions.picture(.full, for: .version($0)) }.flatMap { try? Data(contentsOf: $0) }
        }.get()) ?? nil
    }

    private func previousVersion() async -> Int? {
        (try? await onDisk { disk in disk.versions.current(installedBuild: nil).flatMap(disk.versions.previous) }.get()) ?? nil
    }

    private func succeeds(_ work: @escaping @Sendable (CalculatorDisk) throws -> Bool) async -> Bool {
        (try? await onDisk(work).get()) ?? false
    }
}
