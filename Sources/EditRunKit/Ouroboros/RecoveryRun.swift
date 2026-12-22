// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// One recovery, from looking at the disk to every step of the plan being done. It can be run again from any point.
struct RecoveryRun {
    enum Outcome: Equatable, Sendable {
        case ready(Ready)
        /// The journal stays, so running it again starts over.
        case failed(String)
        /// The same, and trying again may not help: no saved copy could be used, and it couldn't be built again.
        case damaged(String)
    }

    struct Ready: Equatable, Sendable {
        /// What an undone edit was asked for.
        var prompt: String?
        var notice: RecoveryNotice?
        /// Another build was installed, so no guest is running.
        var didInstall = false
        /// What is installed is the version in flight, which still has to show that it works.
        var isUnproven = false
    }

    let disk: CalculatorDisk
    /// The version in flight has drawn, which the journal may not know.
    var hasDrawn = false
    /// The last process ended while the app was away.
    var endedAway = false
    /// Ends the guest before its files or data are replaced. False when it won't.
    let stopGuest: @MainActor () async -> Bool
    /// Builds the project's source as it is now.
    let rebuild: @MainActor () async throws -> URL
    /// Keeps the prompt to offer it again. Called before the journal that holds it goes.
    let offer: @MainActor (String) -> Void

    static let didNotExit = "The calculator didn't close in time. Try again."

    private struct Stopped: Error { let outcome: Outcome }

    @MainActor
    func run(isLive: Bool) async -> Outcome {
        var damage = CalculatorDisk.Damage()
        let hasDrawn = hasDrawn, endedAway = endedAway
        while true {
            let known = damage
            var last: BootStep?
            do {
                var ready = Ready()
                for step in BootPlan.make(try await offMain { try $0.facts(isLive: isLive, damage: known, hasDrawn: hasDrawn, endedAway: endedAway) }) {
                    last = step
                    try await carryOut(step, &ready)
                }
                return .ready(ready)
            } catch let stopped as Stopped {
                return stopped.outcome
            } catch {
                // A source that turns out to be damaged is ruled out, and the rest planned again without it. Any other
                // error may pass.
                damage = Self.adding(error, at: last, to: damage)
                guard damage == known else { continue }
                let reason = "The previous version couldn't be put back: \(PlainReason.text(of: error))"
                if case .save(.rebuilt, _, _)? = last { return .damaged(reason) }
                return .failed(reason)
            }
        }
    }

    @MainActor
    private func carryOut(_ step: BootStep, _ ready: inout Ready) async throws {
        var rebuilt: URL?
        switch step {
        case .offer(let prompt): ready.prompt = prompt; offer(prompt)
        case .prove: ready.isUnproven = true
        case .fail(let reason): throw Stopped(outcome: .damaged(reason))
        case .save(.rebuilt, _, _): rebuilt = try await rebuild()
        case .install, .putBackData:
            guard await stopGuest() else { throw Stopped(outcome: .failed(Self.didNotExit)) }
            if case .install = step { ready.didInstall = true }
        default: break
        }
        let app = rebuilt
        let notice = try await offMain { try $0.perform(step, rebuilt: app) }
        ready.notice = ready.notice ?? notice
    }

    private static func adding(_ error: any Error, at step: BootStep?, to damage: CalculatorDisk.Damage) -> CalculatorDisk.Damage {
        guard error is AgentSnapshotError || error is VersionStoreError else { return damage }
        var damage = damage
        switch step {
        case .restoreSource(let place)? where !damage.sources.contains(place): damage.sources.append(place)
        case .restoreCheckpoint?: damage.isCheckpointLost = true
        default: break
        }
        return damage
    }

    private func offMain<T: Sendable>(_ work: @escaping @Sendable (CalculatorDisk) throws -> T) async throws -> T {
        let disk = disk
        return try await Task.detached(priority: .userInitiated) { try work(disk) }.value
    }
}
