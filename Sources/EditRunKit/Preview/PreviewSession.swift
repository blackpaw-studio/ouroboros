// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// Pure reducer for the preview pane: when to build, when to launch what was built, and when to leave the running
/// preview alone.
///
/// The compiler can't be interrupted, so an unwanted build is marked discarded and waited for: its result launches
/// nothing, and the next build starts only then. There is never more than one build in flight, even when the pane
/// closes and reopens during it.
///
/// Every build has a ticket, which its launch and its guest keep. Events for any other ticket are dropped: a late
/// result, or the exit of a guest that was replaced. Tickets and revisions keep counting while the pane is closed, so
/// nothing left over from an earlier opening can match.
public enum PreviewSession {
    /// The `index`th `#Preview` of `file`, as in `BuildMode.preview`.
    public struct Target: Equatable, Sendable {
        public let file: String
        public let index: Int

        public init(file: String, index: Int) {
            self.file = file
            self.index = index
        }
    }

    public enum Pause: Equatable, Sendable {
        /// Edits don't rebuild. Picking, switching files and Retry still do.
        case user
        /// The last preview build took the host down, and any build compiles the same source: nothing builds until Resume.
        case afterCrash
    }

    public enum BuildResult: Equatable, Sendable {
        case succeeded
        /// `errors` are the compiler's, where there are any: a save that failed has only a summary.
        case failed(summary: String, errors: [Diagnostic] = [])
    }

    public enum Problem: Equatable, Sendable {
        /// The last good preview, if any, is still running.
        case buildFailed(summary: String, errors: [Diagnostic] = [])
        /// The preview ended without being asked to.
        case ended(GuestSession.ExitReason)
    }

    public struct Build: Equatable, Sendable {
        public let ticket: Int
        public let revision: Int
        /// Superseded, or no longer wanted: its result launches nothing.
        public var isDiscarded = false
    }

    public struct Guest: Equatable, Sendable {
        public let ticket: Int
        public let revision: Int
        /// False from launch until its first frame, while the old preview's picture still covers it.
        public var hasDrawn = false
    }

    public struct Pane: Equatable, Sendable {
        /// Nil when the open file has no previews.
        public var target: Target?
        public var pause: Pause?
        /// The preview itself was asked for (open, pick, Retry) and no build has answered yet. Outlasts a pause.
        public var isRequested: Bool
        public var isDebouncing = false
        /// Out of the way of another sheet. The preview keeps running, and nothing builds or launches until it returns:
        /// a guest starts only once its view is on screen.
        public var isHidden = false
        /// The revision the last accepted build answered, whether it succeeded or failed. Nil: a build is due.
        public var answeredRevision: Int?
        public var guest: Guest?
        public var problem: Problem?

        /// One line for the pane's header when a build failed while the last good preview still runs, so the failure
        /// isn't invisible. With no preview running the failure is the pane's body instead.
        public var failureNotice: String? {
            guard guest != nil, case .buildFailed(let summary, _)? = problem else { return nil }
            return "Build failed — \(summary)"
        }
    }

    public struct State: Equatable, Sendable {
        /// Nil while the pane is closed.
        public var pane: Pane?
        /// The build the compiler is busy with.
        public var build: Build?
        public var isAgentWorking = false
        /// Goes up with every edit.
        public var revision = 0
        public var lastTicket = 0

        public init() {}

        /// The source changed since the running preview (or, without one, the last build) was built.
        public var isOutOfDate: Bool {
            guard let built = pane?.guest?.revision ?? pane?.answeredRevision else { return false }
            return built != revision
        }
    }

    public enum Event: Equatable, Sendable {
        case opened(Target?, afterCrash: Bool)
        case closed
        /// Any project file changed. Carries the chosen preview as found in the new source, since an edit can move,
        /// add or remove it.
        case edited(Target?)
        case debounceElapsed(revision: Int)
        /// Another preview from the menu, or another file. Nil when that file has none.
        case picked(Target?)
        case pauseTapped
        case resumeTapped
        case retryTapped
        case agentStarted
        case agentEnded
        case buildFinished(ticket: Int, BuildResult)
        /// The guest's first frame is on screen.
        case drawn(ticket: Int)
        case guestEnded(ticket: Int, GuestSession.ExitReason)
        /// The pane made way for another sheet (an iPhone shows one at a time), and came back after it.
        case hidden
        case returned
        /// A full-screen launch (Run, tests, a link) needs the one guest: the preview closes.
        case appTookOver
    }

    public enum Effect: Equatable, Sendable {
        /// Send `debounceElapsed(revision)` after the typing delay. Replaces any timer already running.
        case startDebounce(revision: Int)
        case cancelDebounce
        case build(ticket: Int, Target)
        /// Launch that ticket's build in place of whatever guest is running.
        case launch(ticket: Int)
        /// Stop the running guest: the app when the pane opens, the preview after that.
        case stopGuest
    }

    public static func reduce(_ state: State, _ event: Event) -> (State, [Effect]) {
        let (next, effects) = apply(state, event)
        let (settled, more) = buildIfDue(next)
        return (settled, effects + more)
    }

    /// What the event changes. Whether a build follows is `buildIfDue`'s decision alone.
    private static func apply(_ state: State, _ event: Event) -> (State, [Effect]) {
        switch event {
        case .opened(let target, let afterCrash): return opened(state, target, afterCrash)
        case .closed, .appTookOver: return closed(state)
        case .agentStarted: return agentStarted(state)
        case .agentEnded: return agentEnded(state)
        case .buildFinished(let ticket, let result): return buildFinished(state, ticket, result)
        case .edited, .debounceElapsed, .picked, .pauseTapped, .resumeTapped, .retryTapped, .drawn, .guestEnded, .hidden, .returned:
            guard let pane = state.pane else { return (state, []) }
            return applyToPane(state, pane, event)
        }
    }

    private static func applyToPane(_ state: State, _ pane: Pane, _ event: Event) -> (State, [Effect]) {
        var pane = pane
        switch event {
        case .edited(let target):
            return edited(state, pane, target)
        case .debounceElapsed(state.revision):
            pane.isDebouncing = false
        case .picked(let target) where target != pane.target:
            pane.target = target
            pane.isRequested = true
            pane.problem = nil
            return endingDebounce(discardingBuild(state), pane)
        case .pauseTapped where pane.pause == nil:
            pane.pause = .user
            return endingDebounce(pane.isRequested ? state : discardingBuild(state), pane)
        case .resumeTapped where pane.pause != nil:
            pane.pause = nil
            // Edits while paused left the build alone; now it would only be replaced at once.
            return (with(state.build?.revision == state.revision ? state : discardingBuild(state), pane), [])
        case .retryTapped:
            pane.isRequested = true
            return endingDebounce(state, pane)
        case .hidden where !pane.isHidden:
            pane.isHidden = true
            return endingDebounce(discardingBuild(state), pane)
        case .returned where pane.isHidden:
            pane.isHidden = false
            // It died where nobody saw it: start it again. One the agent's check replaced has the turn's own refresh.
            if case .ended(let reason)? = pane.problem, reason != .replaced { pane.isRequested = true }
        case .drawn(let ticket) where pane.guest?.ticket == ticket:
            pane.guest?.hasDrawn = true
        case .guestEnded(let ticket, let reason) where pane.guest?.ticket == ticket:
            pane.guest = nil
            pane.problem = .ended(reason)
        default:
            return (state, [])
        }
        return (with(state, pane), [])
    }

    private static func opened(_ state: State, _ target: Target?, _ afterCrash: Bool) -> (State, [Effect]) {
        guard state.pane == nil else { return (state, []) }
        return (with(state, Pane(target: target, pause: afterCrash ? .afterCrash : nil, isRequested: true)), [.stopGuest])
    }

    private static func closed(_ state: State) -> (State, [Effect]) {
        guard let pane = state.pane else { return (state, []) }
        return (with(discardingBuild(state), nil),
                (pane.isDebouncing ? [.cancelDebounce] : []) + (pane.guest == nil ? [] : [.stopGuest]))
    }

    private static func edited(_ state: State, _ pane: Pane, _ target: Target?) -> (State, [Effect]) {
        var (next, pane) = (state, pane)
        next.revision += 1
        pane.target = target
        // While paused, only an asked-for build can be under way, and it still launches.
        guard pane.pause == nil, !state.isAgentWorking, !pane.isHidden else { return (with(next, pane), []) }
        pane.isDebouncing = true
        return (with(discardingBuild(next), pane), [.startDebounce(revision: next.revision)])
    }

    private static func agentStarted(_ state: State) -> (State, [Effect]) {
        var next = discardingBuild(state)
        next.isAgentWorking = true
        guard let pane = state.pane else { return (next, []) }
        return endingDebounce(next, pane)
    }

    /// The turn ends in one refresh, whether or not it changed anything, unless the preview is paused.
    private static func agentEnded(_ state: State) -> (State, [Effect]) {
        guard state.isAgentWorking else { return (state, []) }
        var next = state
        next.isAgentWorking = false
        if next.pane?.pause == nil { next.pane?.answeredRevision = nil }
        return (next, [])
    }

    private static func buildFinished(_ state: State, _ ticket: Int, _ result: BuildResult) -> (State, [Effect]) {
        guard let build = state.build, build.ticket == ticket else { return (state, []) }
        var next = state
        next.build = nil
        guard !build.isDiscarded, var pane = state.pane else { return (next, []) }
        pane.isRequested = false
        pane.answeredRevision = build.revision
        switch result {
        case .succeeded:
            pane.guest = Guest(ticket: ticket, revision: build.revision)
            pane.problem = nil
            return (with(next, pane), [.launch(ticket: ticket)])
        case .failed(let summary, let errors):
            pane.problem = .buildFailed(summary: summary, errors: errors)
            return (with(next, pane), [])
        }
    }

    /// Starts the build that is due, once the typing, the agent and the compiler allow it. With no preview to build,
    /// the old one stops instead.
    private static func buildIfDue(_ state: State) -> (State, [Effect]) {
        guard var pane = state.pane, !pane.isDebouncing, !pane.isHidden, !state.isAgentWorking, isDue(pane, state.revision) else {
            return (state, [])
        }
        guard let target = pane.target else {
            let effects: [Effect] = pane.guest == nil ? [] : [.stopGuest]
            pane.guest = nil
            pane.problem = nil
            pane.isRequested = false
            pane.answeredRevision = state.revision
            return (with(state, pane), effects)
        }
        guard state.build == nil else { return (state, []) }
        var next = state
        next.lastTicket += 1
        next.build = Build(ticket: next.lastTicket, revision: state.revision)
        return (next, [.build(ticket: next.lastTicket, target)])
    }

    private static func isDue(_ pane: Pane, _ revision: Int) -> Bool {
        switch pane.pause {
        case nil: pane.isRequested || pane.answeredRevision != revision
        case .user: pane.isRequested
        case .afterCrash: false
        }
    }

    private static func with(_ state: State, _ pane: Pane?) -> State {
        var next = state
        next.pane = pane
        return next
    }

    private static func discardingBuild(_ state: State) -> State {
        var next = state
        next.build?.isDiscarded = true
        return next
    }

    private static func endingDebounce(_ state: State, _ pane: Pane) -> (State, [Effect]) {
        var next = pane
        next.isDebouncing = false
        return (with(state, next), pane.isDebouncing ? [.cancelDebounce] : [])
    }
}
