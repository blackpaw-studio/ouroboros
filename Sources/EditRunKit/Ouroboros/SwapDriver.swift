// SPDX-License-Identifier: Apache-2.0
import Foundation
import Observation

/// Runs a swap, goes back to a saved version, opens the installed one, and puts things back after a failure, following
/// "Edit session call order" in the core-loop plan. `SwapCover` decides what may happen; this does it, one step at a time.
/// What each kind of change does is in `SwapDriver+Changes.swift`, and recovery is in `SwapDriver+Recovery.swift`.
///
/// `session` applies an event to the one `EditSession` and returns its effects. The driver carries out the effects of
/// the events it sends. The owner carries out the rest, with `restoreSource(_:)` and `clearJournal(_:)` for the two that
/// touch the journal.
@MainActor @Observable
public final class SwapDriver<Build: Sendable> {
    public private(set) var state = SwapCover()
    /// Not everything could be put back exactly, but enough to go on. Show it, then set it to nil.
    public var recoveryNotice: RecoveryNotice?
    /// A version that kept stopping was left for the one before it. Shown until `noticeSeen`.
    public internal(set) var leftVersion: LeftVersion?
    /// Both notices have been read, or what they are about is over.
    public func noticeSeen() { recoveryNotice = nil; leftVersion = nil }
    /// A restore has failed and is still due. Keep the prompt closed while this is true.
    public var isRecoveryPending: Bool { pendingRecovery != nil }
    /// All that is due is to save the version on screen, which has passed its check.
    public var isUnsaved: Bool { pendingRecovery != nil && isUnproven && state.screen == .guest && state.activity == nil }
    /// No saved copy is left to put back, but something is installed: offer `openAnyway` beside Relaunch.
    public internal(set) var canOpenAnyway = false
    /// The calculator is gone, and can't be opened again until the sheet over it is closed. Under a small sheet it usually can.
    public private(set) var isHeldByASheet = false
    /// The source is being built again because no stored build of it is left. It can take minutes: show progress.
    public internal(set) var isRebuilding = false

    enum PendingRecovery { case boot, edit(EditSession.EditID) }

    /// One change somebody asked for and waits for.
    final class Job {
        enum Change { case edit(Build, EditSession.EditID, summary: String, isOriginal: Bool, outside: OutsideContent?), goBack(Int) }

        let change: Change
        var result: SwapResult?
        var failure: String?
        /// The cover couldn't go up because another screen opened over the calculator: wait for it and start again.
        var isBlocked = false

        init(_ change: Change) { self.change = change }

        var edit: EditSession.EditID? { if case .edit(_, let id, _, _, _) = change { id } else { nil } }
    }

    /// What follows once the change in flight has been undone.
    enum AfterUndo {
        case open
        /// The current version won't start on its own data either.
        case goBackOne
        /// The current version can't go on and is being left, so opening it again wouldn't help.
        case hostScreen(LeftVersion)
    }

    /// How often a deadline looks at the app's state. Counting short waits instead of one long one also means time spent
    /// suspended doesn't count.
    static var deadlineTick: Duration { .milliseconds(250) }
    /// How often a waiting swap looks whether it can start.
    static var coverPoll: Duration { .milliseconds(100) }
    /// How often a cover that has to go up is tried while nothing is in its way.
    static var coverTries: Int { 3 }

    var pendingRecovery: PendingRecovery?
    @ObservationIgnored let dependencies: SwapDependencies<Build>
    @ObservationIgnored let disk: CalculatorDisk
    @ObservationIgnored let session: (EditSession.Event) -> [EditSession.Effect]
    @ObservationIgnored var job: Job?
    /// Where to go once the version being checked is undone.
    @ObservationIgnored var following: Job?
    @ObservationIgnored var afterUndo = AfterUndo.open
    @ObservationIgnored var crashRules = CrashRules()
    /// What is installed, or about to be, is a version that hasn't been kept.
    @ObservationIgnored var isUnproven = false
    /// The change in flight has drawn at some point. The journal says so too, unless that couldn't be written.
    @ObservationIgnored var hasDrawn = false
    /// The version in flight was lost beside a running compile, and has had another launch for that.
    @ObservationIgnored var isExcused = false
    /// The last good version is coming back so that this edit can be repaired. `timesLeft` is from when that began.
    @ObservationIgnored var bringingBack: (edit: EditSession.EditID, loss: SwapCover.Loss, timesLeft: Int)?
    /// What is about to be launched was being checked when the app died.
    @ObservationIgnored public internal(set) var isRecheck = false
    /// The latest launch, until a stop confirms it is gone.
    @ObservationIgnored private var launched: Int?
    /// `timesLeft` when `launched` was launched.
    @ObservationIgnored private var timesLeftBefore = 0
    /// The latest edit the owner asked to restore. A swap still waiting for it, or for an earlier one, is over.
    @ObservationIgnored private var withdrawn = 0
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var stepsRunning = 0
    @ObservationIgnored private var settleWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var diskWork: Task<Void, Never>?

    public init(dependencies: SwapDependencies<Build>, disk: CalculatorDisk,
                session: @escaping (EditSession.Event) -> [EditSession.Effect]) {
        self.dependencies = dependencies; self.disk = disk; self.session = session
    }

    // MARK: What the owner calls

    /// Before anything is launched or built: finishes what an edit that died left behind, and saves what is installed as a
    /// version if none was ever saved. Sends no session events. Once something has been opened it does nothing, since the
    /// journal may then belong to an edit in progress.
    public func recoverAtBoot() async -> SwapBootRecovery {
        guard state.attempt == 0 else { return .ready(interruptedPrompt: nil) }
        await onDisk { $0.sweep() }
        return await restoreAtBoot()
    }

    /// Opens the installed version: at boot after `recoverAtBoot`, for Relaunch, and for the Retry of a recovery that is
    /// still due. That recovery runs first, also while the calculator is showing. Returns whether it is on screen, once a
    /// version that still had to show that it works has been checked.
    @discardableResult
    public func open() async -> Bool {
        await settled()
        guard case .host = state.screen else {
            await recoverBesideGuest()
            return state.screen == .guest
        }
        switch pendingRecovery {
        case .boot: if case .failed = await restoreAtBoot() { return false }
        case .edit(let id):
            // A session still waiting for its restore would ignore `restored` without this; one that has moved on ignores
            // this. The restore is due either way.
            _ = session(.retryRestore(id))
            if let reason = await restoreEdit(id).failure { send(.recoveryFailed(reason)); return false }
        case nil: break
        }
        return await openInstalled()
    }

    private func openInstalled() async -> Bool {
        let previous = isUnproven ? await currentPicture() : nil
        send(isUnproven ? .proveRequested(previous) : .openRequested)
        await settled()
        return state.screen == .guest
    }

    /// Opens what is installed although no saved version could be put back. Edits stay closed until it has run for long
    /// enough and is saved as a version. The journal is kept beside the new one.
    @discardableResult
    public func openAnyway() async -> Bool {
        await settled()
        guard canOpenAnyway, case .host = state.screen else { return false }
        // First, because the journal may be the only place it is in. A session that is still there has the request itself.
        if case .boot = pendingRecovery, let prompt = await promptInFlight() { dependencies.offerPrompt(prompt) }
        if case .failure(let error) = await onDisk({ try $0.journal.beginOpeningAnyway() }) {
            send(.recoveryFailed(Self.because(Self.journalFailed, error)))
            return false
        }
        canOpenAnyway = false
        beginUnproven()
        return await openInstalled()
    }

    private func promptInFlight() async -> String? {
        let journal = (try? await onDisk { $0.journal.read() }.get()) ?? nil
        return journal.flatMap { $0.kind == .edit && !$0.prompt.isEmpty ? $0.prompt : nil }
    }

    /// A recovery that is still due while the calculator is on screen: the new version that couldn't be saved, or a repair
    /// of the saved copy. Neither stops the guest, so there is nothing to launch.
    private func recoverBesideGuest() async {
        switch pendingRecovery {
        case nil: break
        case _? where isUnproven: await keepOrWait()
        case .boot: _ = await restoreAtBoot()
        case .edit(let id):
            _ = session(.retryRestore(id))
            _ = await restoreEdit(id)
        }
    }

    /// Swaps the running version for `build`. Call it when the session is `readyToSwap`. Returns once the new version has
    /// run for long enough to be saved as the current one, or once everything is back as it was. `summary` is what the
    /// agent said it did, and `outside` what it brought in; both go into the version's record. `isOriginal` is for the build
    /// of a reset.
    ///
    /// While the app isn't active or another screen is over the calculator it waits, for as long as that takes, with the
    /// old version running and Cancel still working (`restoreSource` ends the wait).
    public func swap(to build: Build, edit: EditSession.EditID, summary: String = "", isOriginal: Bool = false,
                     outside: OutsideContent? = nil) async -> SwapResult {
        let result = await run({ Job(.edit(build, edit, summary: summary, isOriginal: isOriginal, outside: outside)) }, .swapRequested) { [self] in
            edit.rawValue > withdrawn
        }
        return await needsRepair().map(SwapResult.needsRepair) ?? result
    }

    /// Goes to a saved version, earlier or later, behind its own picture. The data stays as it is; if the version fails on
    /// it, it gets one try on its own. Returns once it has run for long enough, or once everything is back as it was.
    ///
    /// Refused while an edit is going on. While a new version is being checked, this undoes that one first.
    public func go(to number: Int, picture: Data? = nil) async -> SwapResult {
        if state.isChecking { return await leaveUnproven(for: number, picture) }
        guard !dependencies.isEditing() else { return .notStarted(reason: Self.editRunning) }
        guard pendingRecovery == nil else { return .notStarted(reason: Self.recoveryDue) }
        leftVersion = nil
        if await currentVersion() == number {
            return await open() ? .swapped : .failed(reason: nil)
        }
        return await run({ Job(.goBack(number)) }, .goRequested(picture)) { [self] in !dependencies.isEditing() }
    }

    private func run(_ makeJob: () -> Job, _ request: SwapCover.Event, while isWanted: () -> Bool) async -> SwapResult {
        while await canStart(isWanted) {
            let job = makeJob()
            self.job = job
            if job.edit != nil { dependencies.swapStarting() }
            send(request)
            await settled()
            if self.job === job { self.job = nil }
            if !job.isBlocked { return job.result ?? .failed(reason: job.failure) }
        }
        return .cancelled
    }

    /// Returns true once a cover can go up, or false if it isn't wanted any more.
    private func canStart(_ isWanted: () -> Bool) async -> Bool {
        while isWanted(), !Task.isCancelled {
            if !isSettled { await settled(); continue }
            if canCoverNow { return true }
            try? await dependencies.sleep(Self.coverPoll)
        }
        return false
    }

    private var canCoverNow: Bool { dependencies.isActive() && dependencies.canCover() }

    /// Undoes the version being checked, and goes on to `number` if that isn't the one from before it.
    private func leaveUnproven(for number: Int, _ picture: Data?) async -> SwapResult {
        let checked = await versionInFlight()
        while state.isChecking, !canCoverNow {
            guard !Task.isCancelled else { return .cancelled }
            try? await dependencies.sleep(Self.coverPoll)
        }
        guard state.isChecking else { return await go(to: number, picture: picture) }   // it ended, one way or the other
        guard number != checked else { return .swapped }
        let job = Job(.goBack(number))
        following = job
        send(.undoRequested(picture))
        await settled()
        if self.job === job { self.job = nil }
        if let result = job.result { return result }
        return await currentVersion() == number && state.screen == .guest ? .swapped : .failed(reason: job.failure)
    }

    /// Carries out `EditSession.Effect.restoreSource` for an event the owner sent (the agent's end, Cancel, Retry).
    public func restoreSource(_ id: EditSession.EditID) async {
        withdrawn = max(withdrawn, id.rawValue)
        // Nothing but that edit may be undone.
        while job?.edit == nil, state.activity != nil { await settled() }
        let outcome = await restoreEdit(id)
        if let reason = outcome.failure { send(.recoveryFailed(reason)) }   // shown only if the host screen is up
        if case .ready(let ready) = outcome, ready.didInstall, case .host = state.screen { await open() }
    }

    /// Carries out `EditSession.Effect.clearJournal` for an event the owner sent (Retry): the new version becomes the
    /// current one, then the journal goes.
    public func clearJournal(_ id: EditSession.EditID) async {
        let failure = await keepVersionInFlight()
        _ = session(failure.map { .journalClearFailed(id, reason: $0) } ?? .journalCleared(id))
    }

    // MARK: The reducer loop

    func send(_ event: SwapCover.Event) {
        let before = state.screen
        let step = state.applying(event)
        if step.state != state { state = step.state }
        if state.screen != before {
            if case .opaque = state.screen {} else { dependencies.show(state.screen) }
        }
        step.effects.forEach(perform)
        if isSettled { finishWaiting() }
    }

    private func perform(_ effect: SwapCover.Effect) {
        switch effect {
        case .capture: runStep { [self] in await capture() }
        case .commitCover(let picture): runStep { [self] in await commitCover(picture) }
        case .recordSwap: runStep { [self] in await beginChange() }
        case .abandonSwap: runStep { [self] in await abandonChange() }
        case .launch(let target, let attempt): runStep { [self] in await launch(target, attempt: attempt) }
        case .startDeadline(let kind, let attempt): startDeadline(kind, attempt: attempt)
        case .cancelDeadline: deadline?.cancel(); deadline = nil
        case .recordDrawn:
            hasDrawn = true
            if let edit = job?.edit { _ = session(.swapDrawn(edit)) }
            // If this fails, a death of the app undoes the version: the check hasn't passed, so nothing is lost.
            runStep { [self] in await onDisk { try $0.journal.markProving() } }
        case .finishSwap: runStep { [self] in await changeProved() }
        case .restorePrevious(let loss): runStep { [self] in await changeFailed(loss) }
        case .recoverGood(let loss, let hadDrawn): runStep { [self] in await goodVersionEnded(loss, hadDrawn: hadDrawn) }
        }
    }

    /// Unlike `state.isSettled`, this also waits for the disk: a version that passed its check is saved a step later.
    public var isSettled: Bool { state.isSettled && stepsRunning == 0 }

    /// Runs one effect. `swap`, `go` and `open` return only when none is left.
    private func runStep(_ work: @escaping @MainActor () async -> Void) {
        stepsRunning += 1
        Task { [self] in
            await work()
            stepsRunning -= 1
            if isSettled { finishWaiting() }
        }
    }

    public func settled() async {
        guard !isSettled else { return }
        await withCheckedContinuation { settleWaiters.append($0) }
    }

    private func finishWaiting() {
        let waiters = settleWaiters
        settleWaiters = []
        waiters.forEach { $0.resume() }
    }

    // MARK: The cover

    private func capture() async {
        if let picture = await dependencies.capture() { send(.captured(picture)); return }
        send(.captured(await dependencies.capture()))
    }

    /// When the guest is gone there is nothing to stay on, so the cover is tried again once nothing is in its way. It is
    /// on screen from the first try; what is waited for is to be sure that it hides everything.
    private func commitCover(_ picture: SwapCover.Picture) async {
        var isCovered = await dependencies.commitCover(picture), tries = 1
        while !isCovered, state.isReplacingALostGuest, tries < Self.coverTries {
            while !canCoverNow {
                isHeldByASheet = !dependencies.canCover()
                try? await dependencies.sleep(Self.coverPoll)
            }
            isHeldByASheet = false
            isCovered = await dependencies.commitCover(picture)
            tries += 1
        }
        if !isCovered, let going = following {
            going.result = .notStarted(reason: Self.coverFailed)
            following = nil
        }
        send(isCovered ? .coverCommitted : .coverFailed)
    }

    // MARK: Launching

    /// That the last process was quit, or ended by iOS while the app was away, is about what that one ran.
    var endedAway: Bool { dependencies.endedAway && state.attempt == 0 }

    private func launch(_ target: SwapCover.Target, attempt: Int) async {
        if isRecheck {
            isRecheck = false
            if attempt > 1 || !dependencies.endedAway { await onDisk { try $0.journal.countRecheck() } }
        }
        await dependencies.waitUntilActive()
        guard state.attempt == attempt, !state.isSettled else { return }
        let what: SwapLaunchTarget<Build>
        switch (target, job?.change) {
        case (.newBuild, .edit(let build, _, _, _, _)?):
            let disk = disk
            what = .build(build) { try disk.saveDataBeforeFirstLaunch() }
        case (.newBuild, _): return send(.ended(attempt, nil))
        case (.installed, _), (.unproven, _): what = .installed
        }
        if state.isSecondLaunch { job?.failure = nil }   // a second try has its own reason
        launched = attempt
        timesLeftBefore = dependencies.timesLeft()
        dependencies.launch(what, attempt) { [weak self] event in self?.launchEvent(event, attempt: attempt) }
    }

    private func launchEvent(_ event: SwapLaunchEvent, attempt: Int) {
        switch event {
        case .started: send(.launchStarted(attempt))
        case .drawn:
            send(.drawn(attempt))
            if state.live == attempt, isLastGoodLive { runStep { [self] in await onDisk { $0.dropFailedVersion() } } }
        case .ended(let reason, let hasCrashReport, let wasActive):
            if attempt == state.attempt, job?.failure == nil { job?.failure = reason }
            let isCompiling = dependencies.isCompiling()
            if attempt == launched, isUnproven, isCompiling, !isExcused {
                isExcused = true
                send(.leftApp(attempt))   // as if iOS had ended it while the app was away: it gets another launch
            } else {
                noteIfLeft(attempt, wasActive: wasActive)
            }
            send(.ended(attempt, reason, hasReport: hasCrashReport && !isCompiling))
        }
    }

    /// iOS may refuse or end a guest that is starting whenever the app is left, and one that has drawn only while it is away.
    private func noteIfLeft(_ attempt: Int, wasActive: Bool = true) {
        let leftSince = state.live != attempt && dependencies.timesLeft() != timesLeftBefore
        guard attempt == launched, !wasActive || !dependencies.isActive() || leftSince else { return }
        send(.leftApp(attempt))
    }

    private func startDeadline(_ kind: SwapCover.Deadline, attempt: Int) {
        deadline?.cancel()
        let sleep = dependencies.sleep, isActive = dependencies.isActive
        deadline = Task { [weak self] in
            guard await Self.countDown(kind.duration, sleep: sleep, isActive: isActive) else { return }
            self?.noteIfLeft(attempt)
            self?.send(.timedOut(attempt))
        }
    }

    /// True once `duration` has passed with the app active, false if the task was cancelled first.
    static func countDown(_ duration: Duration, sleep: @Sendable (Duration) async throws -> Void, isActive: () -> Bool) async -> Bool {
        var left = Int(duration / deadlineTick)
        while left > 0 {
            try? await sleep(deadlineTick)
            guard !Task.isCancelled else { return false }
            if isActive() { left -= 1 }
        }
        return true
    }

    /// Ends whatever guest is left. False when it won't end.
    @discardableResult
    func stopGuest() async -> Bool {
        guard let attempt = launched else { return true }
        guard await dependencies.stop(attempt) else { return false }
        if launched == attempt { launched = nil }
        send(.ended(attempt, nil))
        return true
    }

    var isLastGoodLive: Bool { state.live != nil && !isUnproven }
}
