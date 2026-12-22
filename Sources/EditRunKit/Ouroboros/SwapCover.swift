// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What is on screen over the calculator, and what may happen next, as a pure reducer. `SwapDriver` feeds it events and
/// carries out the effects it returns.
///
/// The guest is composited out of process: from its launch until its first frame it shows black. So:
/// - A launch, which stops the running guest first, is only ever asked for after `coverCommitted`.
/// - Only `drawn` from the current launch uncovers. A timeout, an exit or a failure keeps the cover up.
/// - Every launch has an attempt number. An event about an earlier one is ignored.
/// - A version that isn't known to work yet is checked for `Deadline.check` once it has drawn. If it ends in that time the
///   cover goes back up first, with the picture of the version that was there before.
/// - One that is lost while the app was left gets another launch, still behind the cover.
/// - Every path ends on the guest or on a host screen that offers Relaunch, never on the cover.
public struct SwapCover: Hashable, Sendable {
    public enum Picture: Hashable, Sendable {
        /// A version's screen.
        case still(Data)
        /// No usable picture: an opaque plain screen.
        case placeholder

        init(_ data: Data?) { self = data.map(Picture.still) ?? .placeholder }
    }

    /// Why the host's own screen is up instead of the calculator.
    public enum Notice: Hashable, Sendable {
        case notOpened
        /// A version that had drawn ended, and opening it again wouldn't help.
        case stopped
        case didNotStart
        /// The source or the previous build couldn't be put back. The journal stays; Relaunch tries again.
        case recoveryFailed(String)
    }

    public enum Screen: Hashable, Sendable {
        /// Nothing over the guest.
        case guest
        /// Clear, but takes every touch: a key press after the picture would be lost with the old version.
        case shield
        case opaque(Picture)
        case host(Notice)
    }

    public enum Target: Hashable, Sendable {
        case newBuild
        /// What is installed, the last good version.
        case installed
        /// What is installed, which still has to show that it works: a version the app died before keeping, one gone back
        /// to, or the last good one with other data.
        case unproven
    }

    public enum Deadline: Hashable, Sendable {
        /// Stopping the old guest, installing and signing.
        case start
        /// 15 s, from when the runtime starts the guest.
        case draw
        /// How long a new version must run, from when it has drawn, before it counts as good.
        case check

        public var duration: Duration {
            switch self {
            case .start: .seconds(30)
            case .draw: .seconds(15)
            case .check: .seconds(10)
            }
        }
    }

    /// Why a version that was launched isn't running any more, or has to stop.
    public enum Loss: Hashable, Sendable {
        /// The app was left, so iOS may have ended it.
        case away
        /// It never got as far as running: it couldn't be installed, signed or started.
        case notStarted
        case crashed
        /// It ended with no crash report, or while a compile took the memory, so iOS may have ended it.
        case killed
        /// It ran, but never drew.
        case hung
        /// The person went back during the check.
        case undone

        /// Its code or its data is to blame, so other data or a repair may help. Nothing else says anything about them.
        public var isItsOwnFault: Bool { self == .crashed || self == .hung }
    }

    /// What is going on that a new edit has to wait for.
    public enum Activity: Hashable, Sendable { case switching, checking }

    public enum Event: Hashable, Sendable {
        /// Show the installed version (boot, or Relaunch).
        case openRequested
        /// Show the installed version, which hasn't been kept yet. With the picture of the one before it, if there is one.
        case proveRequested(Data?)
        case swapRequested
        /// Go back to a saved version, behind its own picture.
        case goRequested(Data?)
        /// Stop checking the new version and go back, behind the picture of where that leads if there is one.
        case undoRequested(Data?)
        /// The running version's picture, nil when none could be taken.
        case captured(Data?)
        case coverCommitted
        /// The cover couldn't be confirmed on screen.
        case coverFailed
        /// The new version is saved and the journal says the swap has begun.
        case swapRecorded
        /// The swap stopped before anything was launched or installed.
        case swapAborted
        case launchStarted(Int)
        case drawn(Int)
        case ended(Int, String?, hasReport: Bool = true)
        case timedOut(Int)
        /// The app wasn't in front during this launch, or when its guest ended after it had drawn. Sent just before its `ended`
        /// or `timedOut`.
        case leftApp(Int)
        /// A version that still has to show that it works is installed, with the data it is to run on.
        case unprovenReady
        /// The last good version is installed, or still is.
        case previousReady
        /// Nothing is left to try.
        case gaveUp(Notice)
        /// The source or the previous build couldn't be put back, here or before anything was opened.
        case recoveryFailed(String)
    }

    public enum Effect: Hashable, Sendable {
        case capture
        /// Put this on screen and answer once it is there.
        case commitCover(Picture)
        /// Write down what is about to happen and make it ready. For a swap: tell the session, save the new version, mark the
        /// journal, with the old guest still running. For going back: the journal, then that version in place of this one.
        case recordSwap
        /// The cover never got on screen: end it without a swap.
        case abandonSwap
        case launch(Target, attempt: Int)
        /// Replaces any earlier deadline.
        case startDeadline(Deadline, attempt: Int)
        case cancelDeadline
        /// An unproven version has drawn: from here on a death of the app opens it again instead of undoing it.
        case recordDrawn
        /// An unproven version has passed the check: keep it.
        case finishSwap
        /// An unproven version failed: try it with other data, or stop it and put back what was there before.
        case restorePrevious(Loss)
        /// The last good version ended by itself, or didn't start.
        case recoverGood(Loss, hadDrawn: Bool)
    }

    public struct Step: Equatable, Sendable {
        public let state: SwapCover
        public let effects: [Effect]
    }

    private enum Phase: Hashable, Sendable {
        case host(Notice)
        case showing
        /// On screen, and not known to work yet.
        case checking
        case capturing(Job)
        case covering(Job)
        case recording
        case abandoning
        case launching(Target)
        /// The driver is putting things back or deciding what to open.
        case restoring
    }

    private enum Job: Hashable, Sendable {
        case open, prove, swap
        case go(Picture)
        /// The version being checked has ended, or has to.
        case replace(Loss)
        /// The last good version has ended.
        case recover(Loss)
    }

    private var phase = Phase.host(.notOpened)
    private var picture = Picture.placeholder
    /// The version to go back to if the one being launched or checked fails.
    private var previousPicture = Picture.placeholder
    /// The attempt whose guest has drawn and is still running.
    public private(set) var live: Int?
    /// The latest launch asked for; 0 before the first.
    public private(set) var attempt = 0
    /// The runtime has started the current launch's guest.
    private var hasStarted = false
    /// The app was left during the current launch, so if it fails, iOS may be why.
    private var wasLeft = false
    /// The current launch is an unproven version's second and last try without having drawn.
    private var isSecondTry = false

    public init() {}

    public var screen: Screen {
        switch phase {
        case .host(let notice): .host(notice)
        case .showing, .checking: .guest
        case .capturing: .shield
        case .covering, .recording, .abandoning, .launching, .restoring: .opaque(picture)
        }
    }

    /// The guest is showing and known to work, or the host screen is up: nothing is in progress.
    public var isSettled: Bool {
        switch phase {
        case .host, .showing: true
        default: false
        }
    }

    public var isChecking: Bool { phase == .checking }

    /// A cover is going up over a guest that has ended.
    var isReplacingALostGuest: Bool {
        switch phase {
        case .covering(.replace), .covering(.recover): live == nil
        default: false
        }
    }

    /// The current launch is the second try of the same version.
    var isSecondLaunch: Bool { isSecondTry }

    public var activity: Activity? {
        switch phase {
        case .checking: .checking
        case .host, .showing, .covering(.open), .covering(.recover), .launching(.installed): nil
        case .capturing, .covering, .recording, .abandoning, .launching, .restoring: .switching
        }
    }

    public func applying(_ event: Event) -> Step {
        switch event {
        case .openRequested: openRequested(.open)
        case .proveRequested(let previous): openRequested(.prove, previous: Picture(previous))
        case .swapRequested: changeRequested(.swap)
        case .goRequested(let chosen): changeRequested(.go(Picture(chosen)))
        case .undoRequested(let chosen): undoRequested(chosen)
        case .captured(let data): captured(data)
        case .coverCommitted: coverCommitted()
        case .coverFailed: coverFailed()
        case .swapRecorded: phase == .recording ? launch(.newBuild) : stay
        case .swapAborted: phase == .recording || phase == .abandoning ? step(to: afterAbort) : stay
        case .launchStarted(let id): launchStarted(id)
        case .drawn(let id): drawn(id)
        case .ended(let id, _, let hasReport): ended(id, hasReport: hasReport)
        case .timedOut(let id): timedOut(id)
        case .leftApp(let id): leftApp(id)
        case .unprovenReady: phase == .recording || phase == .restoring ? launch(.unproven) : stay
        case .previousReady: previousReady()
        case .gaveUp(let notice): phase == .restoring ? step(to: .host(notice)) : stay
        case .recoveryFailed(let reason): recoveryFailed(reason)
        }
    }

    // MARK: Transitions

    private var stay: Step { Step(state: self, effects: []) }

    private func step(to phase: Phase, _ effects: [Effect] = [], _ change: (inout SwapCover) -> Void = { _ in }) -> Step {
        var next = self
        next.phase = phase
        change(&next)
        return Step(state: next, effects: effects)
    }

    private func isLaunching(_ id: Int) -> Bool {
        if case .launching = phase { return id == attempt }
        return false
    }

    /// The old guest again if it is still running; an empty screen is never uncovered.
    private var afterAbort: Phase { live == nil ? .host(.stopped) : .showing }

    private func openRequested(_ job: Job, previous: Picture = .placeholder) -> Step {
        guard case .host = phase else { return stay }
        return cover(.placeholder, for: job) { $0.previousPicture = previous }
    }

    private func changeRequested(_ job: Job) -> Step {
        switch phase {
        case .showing: step(to: .capturing(job), [.capture])
        case .host: covering(job, over: nil)
        default: stay
        }
    }

    private func undoRequested(_ chosen: Data?) -> Step {
        guard phase == .checking else { return stay }
        return cover(chosen.map(Picture.still) ?? previousPicture, for: .replace(.undone), [.cancelDeadline])
    }

    private func captured(_ data: Data?) -> Step {
        guard case .capturing(let job) = phase else { return stay }
        return covering(job, over: data)
    }

    private func covering(_ job: Job, over running: Data?) -> Step {
        let previous = Picture(running)
        let chosen = if case .go(let chosen) = job, chosen != .placeholder { chosen } else { previous }
        return cover(chosen, for: job) { $0.previousPicture = previous }
    }

    private func cover(_ picture: Picture, for job: Job, _ first: [Effect] = [], _ change: (inout SwapCover) -> Void = { _ in }) -> Step {
        step(to: .covering(job), first + [.commitCover(picture)]) { $0.picture = picture; change(&$0) }
    }

    private func coverCommitted() -> Step {
        guard case .covering(let job) = phase else { return stay }
        return switch job {
        case .swap, .go: step(to: .recording, [.recordSwap])
        case .open: launch(.installed)
        case .prove, .replace(.away): launch(.unproven)
        case .replace(let loss): step(to: .restoring, [.restorePrevious(loss)])
        case .recover(let loss): step(to: .restoring, [.recoverGood(loss, hadDrawn: true)])
        }
    }

    private func coverFailed() -> Step {
        guard case .covering(let job) = phase else { return stay }
        return switch (job, live) {
        case (.swap, _), (.go, _): step(to: .abandoning, [.abandonSwap])
        case (.open, _), (.prove, _): step(to: .host(.didNotStart))
        // Still running, so it goes on being checked, from the start.
        case (.replace, let live?): step(to: .checking, [.startDeadline(.check, attempt: live)])
        case (.replace, nil), (.recover, _): step(to: .host(.stopped))
        }
    }

    /// Reached only with the cover committed. The launcher stops the running guest first, so it is no longer one to go
    /// back to.
    private func launch(_ target: Target, isSecondTry: Bool = false) -> Step {
        let next = attempt + 1
        return step(to: .launching(target), [.launch(target, attempt: next), .startDeadline(.start, attempt: next)]) {
            $0.attempt = next
            $0.live = nil
            $0.hasStarted = false
            $0.wasLeft = false
            $0.isSecondTry = isSecondTry
        }
    }

    private func launchStarted(_ id: Int) -> Step {
        guard isLaunching(id) else { return stay }
        return step(to: phase, [.startDeadline(.draw, attempt: id)]) { $0.hasStarted = true }
    }

    private func drawn(_ id: Int) -> Step {
        guard case .launching(let target) = phase, id == attempt else { return stay }
        // Whether the app was left before this says nothing about what happens next.
        let live: (inout SwapCover) -> Void = { $0.live = id; $0.wasLeft = false }
        return target == .installed ? step(to: .showing, [.cancelDeadline], live)
            : step(to: .checking, [.startDeadline(.check, attempt: id), .recordDrawn], live)
    }

    private func leftApp(_ id: Int) -> Step {
        switch phase {
        case .launching, .checking, .showing: id == attempt ? step(to: phase) { $0.wasLeft = true } : stay
        default: stay
        }
    }

    private func ended(_ id: Int, hasReport: Bool) -> Step {
        if isLaunching(id) { return launchFailed(hasReport ? .crashed : .killed) }
        guard id == live else { return stay }
        let gone: (inout SwapCover) -> Void = { $0.live = nil }, loss: Loss = wasLeft ? .away : hasReport ? .crashed : .killed
        return switch phase {
        case .checking: cover(previousPicture, for: .replace(loss), [.cancelDeadline], gone)
        // There is no picture from just before it ended.
        case .showing: cover(.placeholder, for: .recover(loss)) { gone(&$0); $0.previousPicture = .placeholder }
        default: step(to: phase, [], gone)
        }
    }

    private func timedOut(_ id: Int) -> Step {
        if isLaunching(id) { return launchFailed(.hung) }
        return phase == .checking && id == live ? step(to: .showing, [.finishSwap]) { $0.wasLeft = false } : stay
    }

    /// `cause` is what it was if it had started, and the app was never left.
    private func launchFailed(_ cause: Loss) -> Step {
        guard case .launching(let target) = phase else { return stay }
        let loss: Loss = wasLeft ? .away : !hasStarted ? .notStarted : cause
        if target == .installed { return step(to: .restoring, [.cancelDeadline, .recoverGood(loss, hadDrawn: false)]) }
        // The launcher stops whatever is left of the first try before it starts the second.
        return loss == .away && !isSecondTry ? launch(target, isSecondTry: true)
            : step(to: .restoring, [.cancelDeadline, .restorePrevious(loss)])
    }

    private func recoveryFailed(_ reason: String) -> Step {
        switch phase {
        case .restoring, .host: step(to: .host(.recoveryFailed(reason)))
        // Going back had already stopped the running version.
        case .recording where live == nil: step(to: .host(.recoveryFailed(reason)))
        default: stay
        }
    }

    private func previousReady() -> Step {
        switch phase {
        case .recording, .restoring: launch(.installed)
        // This cover never got on screen, so try another before launching.
        case .abandoning: cover(.placeholder, for: .open)
        default: stay
        }
    }
}
