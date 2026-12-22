// SPDX-License-Identifier: Apache-2.0
import Foundation

/// How one launch the driver asked for is going. The launcher sends these for that launch alone.
public enum SwapLaunchEvent: Equatable, Sendable {
    /// Installed and signed; the runtime is starting the guest.
    case started
    /// The guest says it is on screen.
    case drawn
    /// It failed, was replaced or exited. `reason` is for the log.
    ///
    /// `hasCrashReport`: the guest wrote one as it died, so its own code failed. Without one iOS may have ended it for memory.
    /// `wasActive`: the app was in front when it ended. iOS ends a suspended guest silently, and the app hears of it once it is
    /// back, so this isn't the same as being in front now.
    case ended(reason: String?, hasCrashReport: Bool = false, wasActive: Bool = true)
}

/// Which app a launch runs.
public enum SwapLaunchTarget<Build: Sendable>: Sendable {
    /// Once no guest is running, call `beforeInstall`, install this build over the current one and launch it. If
    /// `beforeInstall` throws, install nothing: the launch has failed.
    case build(Build, beforeInstall: @Sendable () throws -> Void)
    /// What is installed now.
    case installed
}

/// What the driver needs from the host. Except `waitUntilActive` and `rebuildFromSource`, every call must end on its
/// own within a few seconds: the cover is up while the driver waits. `rebuildFromSource` has `rebuildLimit`.
@MainActor
public struct SwapDependencies<Build: Sendable> {
    /// Returns once the app is in the foreground and active.
    public var waitUntilActive: () async -> Void
    /// Deadlines only count down while this is true, so leaving the app mid-swap doesn't fail a good version.
    public var isActive: () -> Bool
    /// How many times the app has stopped being active. iOS may refuse or kill a guest whenever that happens.
    public var timesLeft: () -> Int
    /// The last process ended while the app was away: somebody quit it, or iOS did. A version that was being checked then
    /// isn't to blame.
    public var endedAway = false
    /// Whether a compile that no edit asked for is running. It takes so much memory that iOS may end the guest.
    public var isCompiling: () -> Bool = { false }
    /// Whether a cover put up now would hide the whole window, with no sheet or other screen presented over it.
    public var canCover: () -> Bool
    /// Whether an edit is going on, from Send until the new version has been kept or everything is back. Going back waits.
    public var isEditing: () -> Bool
    /// A swap is starting now, with nothing in its way. Called again if it was blocked and starts over.
    public var swapStarting: () -> Void
    /// One try at the running guest's picture; nil when there is none or it is blank.
    public var capture: () async -> Data?
    /// Shows the guest, the touch shield or the host screen at once. An opaque screen is `commitCover`'s.
    public var show: (SwapCover.Screen) -> Void
    /// Puts an opaque cover up and returns true only once it has been on screen for two frames.
    public var commitCover: (SwapCover.Picture) async -> Bool
    /// The build's untouched, unsigned app.
    public var app: (Build) -> URL
    /// Builds the project's source as it is now, for when no stored build of it is left. Must not install it: the driver
    /// may have given up on it by then.
    public var rebuildFromSource: () async throws -> Build
    /// Keeps what an edit that died was asked for, to offer it again. Called before the record of that edit goes, so
    /// keep it on disk before returning.
    public var offerPrompt: (String) -> Void
    /// What was asked for last is in the version that was kept after all: forget the request, also on disk.
    public var changeKept: () -> Void = {}
    /// How long `rebuildFromSource` may take, not counting time the app isn't active.
    public var rebuildLimit: Duration
    /// Starts a launch and returns. It stops the running guest before it installs or starts anything.
    public var launch: (SwapLaunchTarget<Build>, _ attempt: Int, @escaping @MainActor (SwapLaunchEvent) -> Void) -> Void
    /// Stops that launch's guest. True only once no guest is running and nothing is touching the installed files. True
    /// at once for a launch that has already ended.
    public var stop: (_ attempt: Int) async -> Bool
    /// For telling how close together two crashes are.
    public var now: () -> Date
    public var sleep: @Sendable (Duration) async throws -> Void

    public init(waitUntilActive: @escaping () async -> Void, isActive: @escaping () -> Bool, timesLeft: @escaping () -> Int,
                canCover: @escaping () -> Bool, isEditing: @escaping () -> Bool, swapStarting: @escaping () -> Void = {}, capture: @escaping () async -> Data?,
                show: @escaping (SwapCover.Screen) -> Void, commitCover: @escaping (SwapCover.Picture) async -> Bool,
                app: @escaping (Build) -> URL, rebuildFromSource: @escaping () async throws -> Build,
                offerPrompt: @escaping (String) -> Void = { _ in },
                rebuildLimit: Duration = .seconds(300),
                launch: @escaping (SwapLaunchTarget<Build>, Int, @escaping @MainActor (SwapLaunchEvent) -> Void) -> Void,
                stop: @escaping (Int) async -> Bool, now: @escaping () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.waitUntilActive = waitUntilActive; self.isActive = isActive; self.timesLeft = timesLeft; self.canCover = canCover
        self.isEditing = isEditing
        self.swapStarting = swapStarting; self.capture = capture; self.show = show
        self.commitCover = commitCover; self.app = app
        self.rebuildFromSource = rebuildFromSource; self.offerPrompt = offerPrompt; self.rebuildLimit = rebuildLimit
        self.launch = launch; self.stop = stop; self.now = now; self.sleep = sleep
    }
}

/// How `swap` or `go` ended. The pill reads `EditSession`, not this; it is for the log and the gate record.
public enum SwapResult: Equatable, Sendable {
    /// The version asked for is on screen, and works.
    case swapped
    /// The edit was cancelled before the swap began. The old version never stopped.
    case cancelled
    /// The cover, saving the new version or the journal failed. The old version never stopped.
    case notStarted(reason: String)
    /// The person went back while the new version was being checked.
    case undone
    /// The version didn't start, or ended during the check. `driver.state.screen` says whether the previous one is back.
    case failed(reason: String?)
    /// It failed by its own fault, for the first time in this edit. The previous version is on screen again, and the failed
    /// one's source is still in the project: start the agent on it, and end that with `agentEnded`.
    case needsRepair(SwapCover.Loss)
}

/// What `recoverAtBoot` found.
public enum SwapBootRecovery: Equatable, Sendable {
    /// Safe to open or build. `interruptedPrompt` is what an edit that died was asked for, to offer again.
    case ready(interruptedPrompt: String?)
    /// Nothing may be launched, built or edited until a retry succeeds (`recoverAtBoot` or `open` again).
    case failed(reason: String)
}
