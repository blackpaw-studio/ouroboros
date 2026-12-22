// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation
import Observation

public enum PreviewTiming {
    /// From the last edit to the rebuild.
    public static let typingDelay: Duration = .milliseconds(1500)
    /// Between tries while another build has the compiler.
    public static let busyRetryDelay: Duration = .milliseconds(500)
}

public enum PreviewDriverText {
    public static let saveFailed = "Your changes couldn't be saved, so the preview wasn't built."
    public static let markerFailed = "The preview build couldn't start."
}

/// Runs the preview pane of one open project: turns what the editor, the pane and the agent do into `PreviewSession`
/// events, and carries out its effects. `PreviewSession` makes every decision; this holds only the timer, the tasks
/// and the finished build on its way to the launcher.
///
/// `Product` is what a build hands to the launcher. Call `close()` when the project's screen goes away.
@MainActor @Observable
public final class PreviewDriver<Product: Sendable> {
    public private(set) var state = PreviewSession.State()
    /// The open file as of the last call, for the preview menu. Nil when no Swift file is open.
    public private(set) var file: PreviewFile?

    @ObservationIgnored private var choice = PreviewChoice()
    /// What `follow` was last told.
    @ObservationIgnored private var followed: PreviewEditorState?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    /// The last successful build, until its launch takes it.
    @ObservationIgnored private var built: (ticket: Int, product: Product)?

    private let clock: any Clock<Duration>
    private let builder: any PreviewBuilding<Product>
    private let launcher: any PreviewLaunching<Product>
    private let crashMarker: PreviewCrashMarker
    private let save: @MainActor () -> Bool

    /// `save` writes the editor's text to disk and returns false if it couldn't.
    public init(clock: any Clock<Duration> = ContinuousClock(), builder: any PreviewBuilding<Product>,
                launcher: any PreviewLaunching<Product>, crashMarker: PreviewCrashMarker,
                save: @escaping @MainActor () -> Bool) {
        self.clock = clock
        self.builder = builder
        self.launcher = launcher
        self.crashMarker = crashMarker
        self.save = save
    }

    // MARK: Pane

    public var isOpen: Bool { state.pane != nil }

    public func open(_ file: PreviewFile?) {
        self.file = file
        send(.opened(target, afterCrash: crashMarker.needsResume))
    }

    public func close() { send(.closed) }

    public func pick(_ preview: PreviewBlock) {
        guard let file else { return }
        choice = choice.picking(preview, in: file.path)
        send(.picked(target))
    }

    public func pause() { send(.pauseTapped) }

    public func resume() {
        if state.pane?.pause == .afterCrash { crashMarker.resumed() }
        send(.resumeTapped)
    }

    public func retry() { send(.retryTapped) }

    /// The pane made way for another sheet; `returned` when it is back on screen.
    public func hidden() { send(.hidden) }
    public func returned() { send(.returned) }

    // MARK: Editor

    /// The project screen as it is now. Call it when the driver is made and after every change: what happened is worked
    /// out from the last call, so changes may arrive merged or late, and a driver made in the middle of an agent's turn
    /// knows of it. `file` is the open one, read only if the pane needs it.
    ///
    /// A turn's start goes first and its end last: the turn's own last write must not start a build of its own.
    public func follow(_ now: PreviewEditorState, file: () -> PreviewFile?) {
        let before = followed
        followed = now
        if now.isAgentWorking, before?.isAgentWorking != true { agentStarted() }
        if isOpen, let before {
            if now.path != before.path {
                show(file())
            } else if now.revision != before.revision {
                edited(file())
            }
        }
        if !now.isAgentWorking, before?.isAgentWorking == true { agentEnded() }
    }

    /// Any file of the project changed. `file` is the open one as it is now.
    public func edited(_ file: PreviewFile?) {
        self.file = file
        send(.edited(targetAfterEdit))
    }

    /// The editor switched to `file`.
    public func show(_ file: PreviewFile?) {
        self.file = file
        send(.picked(target))
    }

    // MARK: Others that need the compiler or the guest

    public func agentStarted() { send(.agentStarted) }
    public func agentEnded() { send(.agentEnded) }
    /// Call before a full-screen launch, or the build for one.
    public func appTookOver() { send(.appTookOver) }

    // MARK: Effects

    private var target: PreviewSession.Target? {
        guard let file else { return nil }
        if let found = choice.target(in: file.path, of: file.previews) { return found }
        // Half-typed isn't "no previews": the build fails and says what's missing, whatever the index.
        return file.hasUnclosedPreview ? PreviewSession.Target(file: file.path, index: 0) : nil
    }

    /// While a preview is half-typed the scan can't tell where the shown one is, or that it's still there, so it stays
    /// chosen. Nothing wrong gets built: every build fails until the brackets are closed.
    private var targetAfterEdit: PreviewSession.Target? {
        guard let file, file.hasUnclosedPreview, let shown = state.pane?.target, shown.file == file.path else { return target }
        return shown
    }

    private func send(_ event: PreviewSession.Event) {
        let (next, effects) = PreviewSession.reduce(state, event)
        state = next
        effects.forEach(run)
    }

    private func run(_ effect: PreviewSession.Effect) {
        switch effect {
        case .startDebounce(let revision): startDebounce(revision)
        case .cancelDebounce: debounce?.cancel()
        case .build(let ticket, let target): Task { await build(ticket, target) }
        case .launch(let ticket): launch(ticket)
        case .stopGuest: launcher.stopGuest()
        }
    }

    private func startDebounce(_ revision: Int) {
        debounce?.cancel()
        debounce = Task { [weak self, clock] in
            try? await clock.sleep(for: PreviewTiming.typingDelay)
            guard !Task.isCancelled else { return }
            self?.send(.debounceElapsed(revision: revision))
        }
    }

    /// Always ends in `buildFinished`, even for a build given up before it compiled: the session starts no other until
    /// then.
    private func build(_ ticket: Int, _ target: PreviewSession.Target) async {
        while isWanted(ticket) {
            // An edit while paused leaves the build wanted but can move its preview, and saving writes that edit too.
            switch await attempt(state.pane?.target ?? target) {
            case .built(let product):
                built = (ticket, product)
                send(.buildFinished(ticket: ticket, .succeeded))
                built = nil
                return
            case .failed(let summary, let errors):
                send(.buildFinished(ticket: ticket, .failed(summary: summary, errors: errors)))
                return
            case .busy:
                try? await clock.sleep(for: PreviewTiming.busyRetryDelay)
            }
        }
        // Discarded, so the session ignores the result.
        send(.buildFinished(ticket: ticket, .failed(summary: "Superseded")))
    }

    private func attempt(_ target: PreviewSession.Target) async -> PreviewBuildAttempt<Product> {
        guard save() else { return .failed(summary: PreviewDriverText.saveFailed) }
        do {
            try crashMarker.buildStarted()
        } catch {
            return .failed(summary: "\(PreviewDriverText.markerFailed) \(error.localizedDescription)")
        }
        defer { crashMarker.buildEnded() }
        return await builder.build(target)
    }

    private func isWanted(_ ticket: Int) -> Bool {
        state.build?.ticket == ticket && state.build?.isDiscarded == false
    }

    private func launch(_ ticket: Int) {
        guard let built, built.ticket == ticket else { return }
        Task {
            // The pane can close, or the guest be replaced, before this task first runs. The stop has then come and gone.
            guard state.pane?.guest?.ticket == ticket else { return }
            let reason = await launcher.launch(built.product) { [weak self] in self?.send(.drawn(ticket: ticket)) }
            send(.guestEnded(ticket: ticket, reason))
        }
    }
}
