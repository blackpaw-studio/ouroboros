// SPDX-License-Identifier: Apache-2.0
/// The one place in the process where a build may run, since the compiler runs in-process and can't be cancelled.
/// Foreground builds (Run, tests, the agent) outrank live previews: one waits for a running preview build to finish,
/// and nothing can take the slot ahead of it. Everything else that finds the slot taken is told `.busy` at once.
public actor BuildSlot {
    public enum Kind: Sendable {
        /// A build someone asked for: Run, tests or the agent.
        case foreground
        /// A live preview refresh.
        case preview
    }

    /// Proof of holding the slot. Hand it back with `release(_:)` when the build ends.
    public struct Lease: Sendable, Equatable {
        fileprivate let id: UInt64
    }

    public enum Acquisition: Sendable, Equatable {
        /// The slot is the caller's until it releases the lease, even if its task has been cancelled since.
        case acquired(Lease)
        /// Another build has the slot, or is already waiting for it.
        case busy
        /// The calling task was cancelled while it waited.
        case cancelled

        public var lease: Lease? {
            guard case .acquired(let lease) = self else { return nil }
            return lease
        }
    }

    private struct Holder {
        let kind: Kind
        let lease: Lease
    }

    private struct Waiter {
        /// Becomes the waiter's lease when the slot is handed over.
        let lease: Lease
        let continuation: CheckedContinuation<Acquisition, Never>
    }

    private var holder: Holder?
    /// The foreground build waiting for a preview build. A second one is `.busy`, as it would be against a running one.
    private var waiter: Waiter?
    private var lastID: UInt64 = 0
    private let onForegroundWait: @Sendable () -> Void

    public init() { self.init(onForegroundWait: {}) }

    /// `onForegroundWait` is called each time a foreground build starts waiting, so tests can order events.
    init(onForegroundWait: @escaping @Sendable () -> Void) {
        self.onForegroundWait = onForegroundWait
    }

    /// Takes the slot if it's free. Only a foreground build that finds a preview build running waits; cancelling its
    /// task ends the wait and frees its place. A free slot is granted whether or not the task is cancelled.
    public func acquire(_ kind: Kind) async -> Acquisition {
        guard let holder else {
            let lease = makeLease()
            self.holder = Holder(kind: kind, lease: lease)
            return .acquired(lease)
        }
        guard kind == .foreground, holder.kind == .preview, waiter == nil else { return .busy }
        return await waitForPreview()
    }

    /// Frees the slot, or hands it straight to the waiting foreground build so no other build can get in between.
    /// A lease that no longer holds the slot is ignored, so releasing twice can't free someone else's build.
    public func release(_ lease: Lease) {
        guard holder?.lease == lease else { return }
        guard let next = waiter else {
            holder = nil
            return
        }
        waiter = nil
        holder = Holder(kind: .foreground, lease: next.lease)
        next.continuation.resume(returning: .acquired(next.lease))
    }

    /// How a build that asked for the slot with `withSlot` went.
    public enum Turn<Value: Sendable>: Sendable {
        /// The slot was ours; the build ran and the slot is free again.
        case ran(Value)
        /// Another build has the slot, or is already waiting for it. `body` did not run.
        case busy
        /// The task was cancelled while it waited. `body` did not run.
        case cancelled
    }

    /// Runs `body` holding the slot and gives it back when `body` returns, however the task was cancelled meanwhile:
    /// a build that got the slot runs, since its compiler can't be interrupted, and a lease no one releases would
    /// leave every later build `.busy` for good. Prefer this to calling `acquire` and `release` by hand.
    public func withSlot<Value: Sendable>(_ kind: Kind, _ body: @Sendable () async -> Value) async -> Turn<Value> {
        switch await acquire(kind) {
        case .busy: return .busy
        case .cancelled: return .cancelled
        case .acquired(let lease):
            let value = await body()
            release(lease)
            return .ran(value)
        }
    }

    private func waitForPreview() async -> Acquisition {
        let lease = makeLease()
        return await withTaskCancellationHandler {
            // Runs on this actor with no suspension since `acquire` checked the slot. A cancel that lands before the
            // check below is seen there; a later one reaches `cancelWait` after the waiter is stored.
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .cancelled)
                    return
                }
                waiter = Waiter(lease: lease, continuation: continuation)
                onForegroundWait()
            }
        } onCancel: {
            Task { await self.cancelWait(lease) }
        }
    }

    /// Does nothing if the slot was handed over first: the waiter then holds it and must release it.
    private func cancelWait(_ lease: Lease) {
        guard let cancelled = waiter, cancelled.lease == lease else { return }
        waiter = nil
        cancelled.continuation.resume(returning: .cancelled)
    }

    private func makeLease() -> Lease {
        lastID += 1
        return Lease(id: lastID)
    }
}

extension BuildSlot.Turn: Equatable where Value: Equatable {}
